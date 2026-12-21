"""Milestone 3 — dispatch: independent starts for assigned jobs (any distance;
the customer sees the rider only from then on), the server-decided arrival rule (accuracy-adjusted radius + dwell,
jitter-proof, leaving returns to EN_ROUTE), location validation (accuracy cap, impossible speed, order) and the
ETA cadence (≤ one route call per 20 s, `job.route` on a new polyline)."""
from __future__ import annotations

import math
from datetime import timedelta

import pytest
from django.utils import timezone

from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import admin_client, rider_client, user_client
from core import settings_service
from core.integrations import maps
from delivery.models import DeliveryJob, Rider
from delivery.services import dispatch

pytestmark = pytest.mark.django_db

NEAR_STORE = (-6.7490, 39.2780)


def north_of(p: tuple[float, float], meters: float) -> tuple[float, float]:
    return (p[0] + meters / 111_320, p[1])


@pytest.fixture
def events(monkeypatch):
    got: list[tuple[str, dict]] = []
    monkeypatch.setattr(dispatch, "broadcast", lambda group, ev: got.append((group, ev)))
    return got


def _order(world):  # noqa: F811
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    o = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard"}, format="json").json()
    return c, o, DeliveryJob.objects.get(order_id=o["id"])


def _assigned(world, admin_user, *, online_at=NEAR_STORE):  # noqa: F811
    rc = rider_client(world["riderUser"])
    assert rc.post("/v1/rider/presence", {"online": True, "lat": online_at[0], "lng": online_at[1]}, format="json").status_code == 200
    c, o, job = _order(world)
    r = admin_client(admin_user).post(f"/v1/admin/orders/{o['id']}/actions", {"action": "assign", "riderId": str(world["rider"].id)}, format="json")
    assert r.status_code == 200, r.json()
    return c, rc, o, str(job.id)


def _en_route(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, jid = _assigned(world, admin_user)
    with django_capture_on_commit_callbacks(execute=True):
        assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json").status_code == 200
        assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "AT_STORE"}, format="json").status_code == 200
        assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "PICKED_UP", "scan": f"SWPICK:{o['id']}"}, format="json").json()["status"] == "EN_ROUTE"
    return c, rc, o, jid


class Clock:
    """Fix timestamps under the test's control (the arrival dwell and the speed filter use the fixes' own times)."""

    def __init__(self) -> None:
        self.t = timezone.now() + timedelta(minutes=10)  # the ride from the store took ~10 min

    def fix(self, rider_id, point, *, acc=8.0, after=3.0, speed=6.0):
        self.t += timedelta(seconds=after)
        rider = Rider.objects.get(id=rider_id)
        with_cb = dispatch.update_location(rider, lat=point[0], lng=point[1], heading=90, speed=speed, accuracy=acc, recorded_at=self.t)
        return with_cb


# ------------------------------------------------------------------ manual default + Start
def test_explicit_manual_mode_waits_for_assignment(world, admin_user):  # noqa: F811
    settings_service.update("delivery.dispatch", {"mode": "manual"})
    rc = rider_client(world["riderUser"])
    rc.post("/v1/rider/presence", {"online": True, "lat": NEAR_STORE[0], "lng": NEAR_STORE[1]}, format="json")
    _, o, job = _order(world)
    assert dispatch.run_round(str(job.id)) == {"skipped": True, "reason": "manual"}
    assert rc.get("/v1/rider/me").json()["pendingOffer"] is None
    job.refresh_from_db()
    assert job.status == "SEARCHING"  # shown in "To assign"


def test_auto_assign_without_gps_allows_starting_in_any_order(world):  # noqa: F811
    assert settings_service.get("delivery.dispatch").mode == "auto"
    rc = rider_client(world["riderUser"])
    first, second = (_order(world)[2] for _ in range(2))
    for job in (first, second):
        assert dispatch.run_round(str(job.pk))["riderId"] == str(world["rider"].pk)
    assert dispatch.run_round(str(second.pk))["skipped"]
    me = rc.get("/v1/rider/me").json()
    assert [j["id"] for j in me["jobs"]] == [str(first.pk), str(second.pk)]
    assert me["activeJob"]["id"] == str(first.pk)
    result = rc.post(f"/v1/rider/jobs/{second.pk}", {"step": "STARTED"}, format="json")
    assert me["sequentialQueue"] is False
    assert result.status_code == 200
    assert rc.post(f"/v1/rider/jobs/{first.pk}", {"step": "STARTED"}, format="json").status_code == 200
    assert DeliveryJob.objects.filter(rider=world["rider"], status="STARTED").count() == 2


def test_auto_assign_prefers_free_then_closest_and_retries_old_orders(world, admin_user):  # noqa: F811
    from django.contrib.gis.geos import Point

    from accounts.models import User

    nearest = world["rider"]
    Rider.objects.filter(pk=nearest.pk).update(status="SUSPENDED")
    _, _, first = _order(world)
    assert dispatch.run_round(str(first.pk))["noRider"]
    DeliveryJob.objects.filter(pk=first.pk).update(created_at=timezone.now() - timedelta(days=1))
    Rider.objects.filter(pk=nearest.pk).update(status="ACTIVE", presence="IDLE", last_location=first.pickup)
    far = Rider.objects.create(user=User.objects.create(name="Far rider"), status="ACTIVE", presence="IDLE",
                               last_location=Point(first.pickup.x + 1, first.pickup.y, srid=4326))
    assert dispatch.revive_no_rider_jobs() == 1
    first.refresh_from_db()
    assert first.rider_id == nearest.pk
    _, _, second = _order(world)
    res = admin_client(admin_user).post(f"/v1/admin/dispatch/jobs/{second.pk}/auto")
    assert res.json()["riderId"] == str(far.pk)


def test_start_far_from_store(world, admin_user, django_capture_on_commit_callbacks, events):  # noqa: F811
    c, rc, o, jid = _assigned(world, admin_user, online_at=north_of(NEAR_STORE, 2000))
    with django_capture_on_commit_callbacks(execute=True):
        ok = rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED", "lat": 0, "lng": 0}, format="json")
    assert ok.status_code == 200 and ok.json()["status"] == "STARTED" and ok.json()["nextStep"] == "AT_STORE"
    started = [(g, e) for g, e in events if e["type"] == "job.started"]
    assert {g for g, _ in started} == {"dispatch", f"order.{o['id']}", f"rider.{world['rider'].id}"}
    assert c.get(f"/v1/me/orders/{o['id']}").json()["delivery"]["timeline"]["started"]


def test_start_anywhere_when_the_store_rule_is_off(world, admin_user):  # noqa: F811
    settings_service.update("delivery.dispatch", {"startRequiresNearStore": False})
    _, rc, _, jid = _assigned(world, admin_user, online_at=north_of(NEAR_STORE, 5000))
    assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json").status_code == 200


def test_customer_sees_the_rider_only_from_start(world, admin_user, django_capture_on_commit_callbacks, events):  # noqa: F811
    c, rc, o, jid = _assigned(world, admin_user)
    clock = Clock()
    clock.fix(world["rider"].id, NEAR_STORE)
    assert not [g for g, e in events if g == f"order.{o['id']}" and e["type"] == "rider.location"]
    assert [g for g, e in events if g == "dispatch" and e["type"] == "rider.location"], "dispatch always sees riders"
    assert c.get(f"/v1/me/orders/{o['id']}").json()["delivery"]["riderLocation"] is None
    with django_capture_on_commit_callbacks(execute=True):
        rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json")
    clock.fix(world["rider"].id, north_of(NEAR_STORE, 20))
    live = [e for g, e in events if g == f"order.{o['id']}" and e["type"] == "rider.location"]
    assert live and live[-1]["orderId"] == o["id"] and live[-1]["routeLeg"] == "to_store" and live[-1]["etaSeconds"]


# ------------------------------------------------------------------ arrival rule
def test_jitter_across_the_edge_never_arrives(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, _, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    rid = world["rider"].id
    with django_capture_on_commit_callbacks(execute=True):
        for i in range(12):  # 36 s of fixes bouncing 40 m ↔ 120 m from the door
            clock.fix(rid, north_of(MIKOCHENI, 40 if i % 2 == 0 else 120), acc=10)
    assert DeliveryJob.objects.get(id=jid).status == "EN_ROUTE"


def test_inside_the_radius_for_the_dwell_arrives_accuracy_adjusted(world, admin_user, django_capture_on_commit_callbacks, events):  # noqa: F811
    _, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    rid = world["rider"].id
    with django_capture_on_commit_callbacks(execute=True):
        clock.fix(rid, north_of(MIKOCHENI, 400))
        # 85 m away with ±30 m accuracy counts as 55 m (≤ 60): inside. ±5 m would be 80 m: outside.
        clock.fix(rid, north_of(MIKOCHENI, 85), acc=5)
        assert DeliveryJob.objects.get(id=jid).inside_since is None
        clock.fix(rid, north_of(MIKOCHENI, 85), acc=30)
        clock.fix(rid, north_of(MIKOCHENI, 80), acc=30, after=4)
        assert DeliveryJob.objects.get(id=jid).status == "EN_ROUTE"  # 4 s < 8 s dwell
        clock.fix(rid, north_of(MIKOCHENI, 70), acc=30, after=4.5)
    job = DeliveryJob.objects.get(id=jid)
    assert job.status == "ARRIVED" and job.arrived_at
    arrived = [(g, e) for g, e in events if e["type"] == "job.arrived"]
    assert {g for g, _ in arrived} == {"dispatch", f"order.{o['id']}", f"rider.{world['rider'].id}"} and arrived[0][1]["by"] == "system"
    assert rc.get(f"/v1/rider/jobs/{jid}").json()["nextStep"] == "COMPLETED"


def test_rough_fixes_never_decide_and_leaving_returns_to_en_route(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, _, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    rid = world["rider"].id
    with django_capture_on_commit_callbacks(execute=True):
        for _ in range(6):
            assert clock.fix(rid, MIKOCHENI, acc=400)["ignored"] == "inaccurate"
        assert DeliveryJob.objects.get(id=jid).status == "EN_ROUTE"
        for _ in range(5):
            clock.fix(rid, north_of(MIKOCHENI, 10))
        assert DeliveryJob.objects.get(id=jid).status == "ARRIVED"
        clock.fix(rid, north_of(MIKOCHENI, 150))  # within radius + 150 m: stays
        assert DeliveryJob.objects.get(id=jid).status == "ARRIVED"
        clock.fix(rid, north_of(MIKOCHENI, 260))
    job = DeliveryJob.objects.get(id=jid)
    assert job.status == "EN_ROUTE" and job.inside_since is None


def test_manual_confirmation_after_gps_arrival_is_idempotent(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    for _ in range(5):
        clock.fix(world["rider"].id, north_of(MIKOCHENI, 10))
    arrived = DeliveryJob.objects.get(pk=jid)
    assert arrived.status == "ARRIVED" and arrived.inside_since
    for _ in range(2):
        response = rc.post(f"/v1/rider/jobs/{jid}", {"step": "ARRIVED"}, format="json")
        assert response.json()["status"] == "ARRIVED"
    dispatch._arrival_rule(arrived, *north_of(MIKOCHENI, 260), 8, clock.t)  # stale ping
    confirmed = DeliveryJob.objects.get(pk=jid)
    assert confirmed.status == "ARRIVED"
    assert confirmed.arrived_at == arrived.arrived_at and confirmed.inside_since is None


def test_manual_arrival_without_gps(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "ARRIVED", "lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").json()["status"] == "ARRIVED"


# ------------------------------------------------------------------ validation + ETA cadence
def test_impossible_jumps_and_old_fixes_are_ignored(world, admin_user):  # noqa: F811
    _, _, _, _ = _assigned(world, admin_user)
    clock = Clock()
    rid = world["rider"].id
    clock.fix(rid, NEAR_STORE)
    jump = clock.fix(rid, north_of(NEAR_STORE, 5000), after=2)  # 2.5 km/s
    assert jump["ignored"] == "impossible_speed"
    assert math.isclose(Rider.objects.get(id=rid).last_location.y, NEAR_STORE[0], abs_tol=1e-6)
    clock.t -= timedelta(seconds=30)
    assert clock.fix(rid, north_of(NEAR_STORE, 30), after=1)["ignored"] == "out_of_order"  # a replayed buffer never moves backwards


def test_eta_is_refreshed_at_most_every_20_s_and_reroutes_are_announced(world, admin_user, django_capture_on_commit_callbacks, events, monkeypatch):  # noqa: F811
    _, _, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    calls = []

    class Provider:
        def route(self, a, b, **kw):
            calls.append(a)
            return {"durationSeconds": 600 - len(calls), "distanceMeters": 3000, "polyline": f"poly{len(calls)}"}

    monkeypatch.setattr(maps, "get", lambda: Provider())
    DeliveryJob.objects.filter(id=jid).update(eta_updated_at=None)
    clock = Clock()
    for i in range(21):  # 63 s of fixes every 3 s
        clock.fix(world["rider"].id, north_of(MIKOCHENI, 2500 - i * 20))
    assert 3 <= len(calls) <= 4, len(calls)
    routes = [e for g, e in events if g == f"order.{o['id']}" and e["type"] == "job.route"]
    assert len(routes) == len(calls) and routes[-1]["polyline"] == f"poly{len(calls)}" and routes[-1]["routeLeg"] == "to_client"


# ------------------------------------------------------------------ completion rules
def test_photo_required_setting(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("delivery.dispatch", {"proofPhotoRequired": True, "deliveryPinEnabled": False})
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    rc.post(f"/v1/rider/jobs/{jid}", {"step": "ARRIVED", "lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json")
    r = rc.post(f"/v1/rider/jobs/{jid}", {"step": "COMPLETED", "cashCollected": True}, format="json")
    assert r.status_code == 400 and r.json()["code"] == "photo_required"


@pytest.mark.django_db(transaction=True)
def test_simultaneous_offers_have_exactly_one_winner(world):  # noqa: F811
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier

    from django.db import connections

    from accounts.models import User
    from core.exceptions import ApiError
    from delivery.models import DeliveryOffer

    settings_service.update("delivery.dispatch", {"mode": "manual"})
    _, _, job = _order(world)
    job.status = "OFFERED"
    job.save(update_fields=["status"])
    first = world["rider"]
    first.presence = "IDLE"
    first.save(update_fields=["presence"])
    other = Rider.objects.create(user=User.objects.create(name="Second rider"), status="ACTIVE", presence="IDLE")
    offers = [DeliveryOffer.objects.create(job=job, rider=r, expires_at=timezone.now() + timedelta(minutes=1))
              for r in (first, other)]
    gate = Barrier(2)

    def claim(offer):
        try:
            gate.wait(timeout=10)
            return dispatch.accept(offer.rider, offer.pk).rider_id
        except ApiError as exc:
            assert exc.status_code == 409 and exc.code == "offer_taken"
            return None
        finally:
            connections.close_all()

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(claim, offers))
    job.refresh_from_db()
    assert results.count(None) == 1
    assert job.rider_id in results
    assert job.offers.get(status="ACCEPTED").rider_id == job.rider_id
    loser = job.offers.get(status="WITHDRAWN").rider
    assert rider_client(loser.user).post(f"/v1/rider/jobs/{job.pk}", {"step": "STARTED"}, format="json").status_code == 404
    with pytest.raises(ApiError, match="no longer assigned"):
        dispatch.advance(job, "STARTED", actor="rider", actor_id=str(loser.user_id))
