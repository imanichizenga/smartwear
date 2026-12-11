"""Milestone 5 — Live Operations: the board with problems (no rider, stuck, rider offline, ETA blown), the job drawer
(order / client / rider with speed + battery), reasoned admin steps, finished jobs and route replay, permissions."""
from __future__ import annotations

from datetime import timedelta

import pytest
from django.utils import timezone

from commerce.models import Order, OrderEvent
from commerce.tests.test_order_lifecycle import world  # noqa: F401 - fixture
from conftest import admin_client, make_admin
from delivery.live_ops import job_problems
from delivery.models import DeliveryJob, Rider
from delivery.services import dispatch
from delivery.tests.test_dispatch_m3 import NEAR_STORE, _assigned, _en_route, _order, events  # noqa: F401 - fixture

pytestmark = pytest.mark.django_db


def _row(board: dict, jid: str) -> dict:
    return next(j for j in board["jobs"] if j["jobId"] == jid)


def test_board_lists_routes_with_eta_and_problem_settings(world, admin_user):  # noqa: F811
    _, _, o, jid = _assigned(world, admin_user)
    b = admin_client(admin_user).get("/v1/admin/dispatch").json()
    row = _row(b, jid)
    assert row["number"] == o["number"] and row["rider"]["name"] and row["store"]["location"]["lat"]
    assert row["problems"] == [] and row["items"] == 1 and row["pendingOffers"] == 0
    assert {"stuckMinutes", "riderSilentMinutes", "etaGraceMinutes"} <= b["problemSettings"].keys()
    assert any(r["id"] == str(world["rider"].id) for r in b["riders"])


def test_problems_no_rider_stuck_offline_and_eta_blown(world, admin_user):  # noqa: F811
    _, o, job = _order(world)
    now = timezone.now()
    DeliveryJob.objects.filter(pk=job.pk).update(searching_since=now - timedelta(minutes=30))
    assert job_problems(DeliveryJob.objects.select_related("order").get(pk=job.pk)) == ["no_rider"]

    _, _, o2, jid = _assigned(world, admin_user)
    j = DeliveryJob.objects.select_related("order", "rider").get(pk=jid)
    assert job_problems(j) == []
    # Silent rider, no step for 25 min, past the promised time.
    Rider.objects.filter(pk=j.rider_id).update(last_seen_at=now - timedelta(minutes=10))
    DeliveryJob.objects.filter(pk=jid).update(accepted_at=now - timedelta(minutes=25), searching_since=now - timedelta(minutes=26))
    Order.objects.filter(pk=o2["id"]).update(promised_by=now - timedelta(minutes=30))
    j = DeliveryJob.objects.select_related("order", "rider").get(pk=jid)
    assert job_problems(j) == ["rider_offline", "stuck", "eta_blown"]
    # The board shows them, and an offline rider holding a job stays on the map.
    Rider.objects.filter(pk=j.rider_id).update(presence="OFFLINE")
    b = admin_client(admin_user).get("/v1/admin/dispatch").json()
    assert _row(b, jid)["problems"] == ["rider_offline", "stuck", "eta_blown"]
    assert any(r["id"] == str(j.rider_id) for r in b["riders"])


def test_drawer_has_order_client_and_rider_with_speed_and_battery(world, admin_user):  # noqa: F811
    _, rc, o, jid = _assigned(world, admin_user)
    rider = Rider.objects.get(pk=world["rider"].id)
    dispatch.update_location(rider, lat=NEAR_STORE[0], lng=NEAR_STORE[1], heading=90, speed=7.5, accuracy=8, battery=0.64)
    d = admin_client(admin_user).get(f"/v1/admin/dispatch/jobs/{jid}").json()
    assert d["order"]["number"] == o["number"] and d["order"]["items"][0]["title"]
    assert d["client"]["phone"] and d["client"]["pastOrders"] == 0 and d["client"]["location"]["lat"]
    assert d["rider"]["speedMps"] == 7.5 and d["rider"]["battery"] == 0.64
    assert [x["number"] for x in d["rider"]["today"]] == [o["number"]]
    assert set(d["job"]["allowed"]) >= {"STARTED", "CANCELLED"} and d["job"]["steps"]["accepted"]


def test_battery_reaches_dispatch_but_not_the_customer(world, admin_user, events, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    events.clear()
    rider = Rider.objects.get(pk=world["rider"].id)
    dispatch.update_location(rider, lat=NEAR_STORE[0] + 0.001, lng=NEAR_STORE[1], heading=0, speed=6, accuracy=8, battery=0.5, recorded_at=timezone.now() + timedelta(minutes=5))
    by_group = {g: e for g, e in events if e["type"] == "rider.location"}
    assert by_group["dispatch"]["battery"] == 0.5
    assert "battery" not in by_group[f"order.{o['id']}"]


def test_admin_marks_complete_with_a_reason_through_arrived(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, _, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    c = admin_client(admin_user)
    assert c.post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "COMPLETED", "reason": ""}, format="json").status_code == 400
    # Unpaid cash on delivery: the dispatcher must confirm the cash, and nothing moves until then.
    r = c.post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "COMPLETED", "reason": "Rider's phone died at the gate"}, format="json")
    assert r.status_code == 400 and r.json()["code"] == "cash_not_confirmed"
    assert DeliveryJob.objects.get(pk=jid).status == "EN_ROUTE"
    with django_capture_on_commit_callbacks(execute=True):
        r = c.post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "COMPLETED", "reason": "Rider's phone died at the gate", "cashCollected": True}, format="json")
    assert r.status_code == 200, r.json()
    assert r.json()["job"]["status"] == "COMPLETED"
    assert Order.objects.get(pk=o["id"]).status == "DELIVERED"
    # The reason is on the order timeline for both steps.
    assert set(OrderEvent.objects.filter(order_id=o["id"], data__reason="Rider's phone died at the gate").values_list("to_status", flat=True)) == {"ARRIVED", "DELIVERED"}
    # Finished today, with a replay of its recorded pings.
    items = c.get("/v1/admin/dispatch/finished").json()["items"]
    assert [x["number"] for x in items] == [o["number"]] and items[0]["status"] == "COMPLETED"
    rp = c.get(f"/v1/admin/dispatch/jobs/{jid}/replay").json()
    assert rp["number"] == o["number"] and "completed" in rp["steps"] and isinstance(rp["points"], list)


def test_live_ops_permissions(world, admin_user):  # noqa: F811
    _, _, _, jid = _assigned(world, admin_user)
    # Support has no dispatch.view: no board, no drawer.
    support = admin_client(make_admin("SUPPORT", "support-live@example.com"))
    assert support.get("/v1/admin/dispatch").status_code == 403
    assert support.get(f"/v1/admin/dispatch/jobs/{jid}").status_code == 403
    # A dispatcher can read and change jobs.
    disp = admin_client(make_admin("DISPATCHER", "dispatch-live@example.com"))
    assert disp.get(f"/v1/admin/dispatch/jobs/{jid}").status_code == 200
    # Finance can't change a job (no dispatch.assign).
    fin = admin_client(make_admin("FINANCE", "finance-live@example.com"))
    assert fin.post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "ARRIVED", "reason": "test"}, format="json").status_code == 403


def test_replay_includes_pings_tagged_with_the_riders_other_job(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    """A rider carrying two jobs tags each ping with only the first; the second job's replay still shows the trip."""
    from django.contrib.gis.geos import Point

    from delivery.models import RiderLocationPing

    _, _, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    j = DeliveryJob.objects.get(pk=jid)
    other = DeliveryJob.objects.exclude(pk=jid).first() or j
    t0 = j.accepted_at + timedelta(seconds=30)
    for i in range(3):
        RiderLocationPing.objects.create(rider_id=j.rider_id, job=other if other.pk != j.pk else None, location=Point(39.27 + i * 0.001, -6.80, srid=4326), recorded_at=t0 + timedelta(seconds=20 * i))
    # A ping from before the job was accepted is not part of its trip.
    RiderLocationPing.objects.create(rider_id=j.rider_id, location=Point(39.0, -6.0, srid=4326), recorded_at=j.accepted_at - timedelta(minutes=5))
    rp = admin_client(admin_user).get(f"/v1/admin/dispatch/jobs/{jid}/replay").json()
    lngs = [round(p["lng"], 3) for p in rp["points"]]
    assert [39.27, 39.271, 39.272] == [x for x in lngs if x >= 39.27] and 39.0 not in lngs
    assert rp["points"] == sorted(rp["points"], key=lambda p: p["at"])
