"""Rider app API (RIDER_APP_M4 §3.3): the order card data (images, line prices, totals, masked phone), every held
job in /rider/me, the admin-assignment push to the Rider app, History filters with releases, the Delivered
summary and the route replay."""
from __future__ import annotations

import pytest

from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import admin_client
from core import settings_service
from delivery.tests.test_dispatch_m3 import NEAR_STORE, Clock, _assigned, _en_route, north_of
from notifications.models import PushOutbox

pytestmark = pytest.mark.django_db


def test_order_card_has_items_prices_totals_and_masked_phone(world, admin_user):  # noqa: F811
    _, rc, o, jid = _assigned(world, admin_user)
    me = rc.get("/v1/rider/me").json()
    assert [j["id"] for j in me["jobs"]] == [jid] and me["activeJob"]["id"] == jid
    assert "distanceMeters" in me["rider"]["today"]
    j = rc.get(f"/v1/rider/jobs/{jid}").json()
    item = j["items"][0]
    assert item["qty"] == 1 and item["unitPrice"] > 0 and item["lineTotal"] == item["unitPrice"] and "image" in item
    t = j["totals"]
    assert t["total"] == t["subtotal"] - t["discount"] + t["deliveryFee"] == o["total"]
    assert j["payment"]["status"] and j["createdAt"]
    phone = j["customer"]["phone"]
    assert j["customer"]["maskedPhone"].endswith(phone[-3:]) and "•" in j["customer"]["maskedPhone"]


def test_admin_assignment_pushes_the_rider_app(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("push", {"provider": "sandbox"})
    with django_capture_on_commit_callbacks(execute=True):
        _assigned(world, admin_user)
    row = PushOutbox.objects.get(title="New delivery assigned")
    assert row.app == "rider" and row.user_id == world["riderUser"].id and row.data["route"].startswith("/jobs/")


def test_history_filters_summary_ratings_and_releases(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("delivery.dispatch", {"deliveryPinEnabled": False, "proofPhotoRequired": False})
    # One delivered job...
    _, rc, _, done_id = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    rc.post(f"/v1/rider/jobs/{done_id}", {"step": "ARRIVED", "lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json")
    assert rc.post(f"/v1/rider/jobs/{done_id}", {"step": "COMPLETED", "cashCollected": True}, format="json").json()["status"] == "COMPLETED"
    # ...and one handed back.
    _, rc, _, rel_id = _assigned(world, admin_user)
    with django_capture_on_commit_callbacks(execute=False):
        assert rc.post(f"/v1/rider/jobs/{rel_id}", {"release": "Puncture"}, format="json").json()["released"] is True

    every = rc.get("/v1/rider/history").json()
    assert [x["status"] for x in every["items"]][:2] in (["RELEASED", "COMPLETED"], ["COMPLETED", "RELEASED"])
    released = rc.get("/v1/rider/history?status=released").json()["items"]
    assert len(released) == 1 and released[0]["reason"] == "Puncture" and released[0]["jobId"] is None
    completed = rc.get("/v1/rider/history?status=completed").json()
    assert [x["jobId"] for x in completed["items"]] == [done_id] and completed["items"][0]["earning"] > 0
    s = completed["summary"]
    assert s["today"]["deliveries"] == 1 and s["week"]["deliveries"] == 1 and s["month"]["earnings"] == s["today"]["earnings"] > 0
    assert completed["rating"]["count"] == 0 and completed["ratings"] == []


def test_route_replay_is_the_riders_own(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    for i in range(5):
        clock.fix(world["rider"].id, north_of(MIKOCHENI, 2000 - i * 30))
    r = rc.get(f"/v1/rider/jobs/{jid}/route").json()
    assert len(r["points"]) >= 1 and r["store"] and r["dropoff"]["lat"] == pytest.approx(MIKOCHENI[0])
    # Admins see it too; other riders never.
    assert admin_client(admin_user).get(f"/v1/admin/riders/{world['rider'].id}/route?jobId={jid}").status_code == 200
    from accounts.models import User
    from conftest import rider_client
    from delivery.models import Rider

    other = Rider.objects.create(user=User.objects.create(phone="+255754600777", name="Other"), status="ACTIVE")
    assert rider_client(other.user).get(f"/v1/rider/jobs/{jid}/route").status_code == 404
    _ = NEAR_STORE


def test_order_chat_rider_app_and_shopping_app(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    from conftest import user_client

    settings_service.update("push", {"provider": "sandbox"})
    c, rc, o, _ = _assigned(world, admin_user)
    # The rider's shopping-app session can't act as the rider.
    assert user_client(world["riderUser"]).post("/v1/chat/threads", {"kind": "order", "orderId": o["id"]}, format="json").status_code == 400
    with django_capture_on_commit_callbacks(execute=True):
        t = rc.post("/v1/chat/threads", {"kind": "order", "orderId": o["id"], "body": "I'm at the gate"}, format="json")
        assert t.status_code == 201, t.json()
        tid = t.json()["id"]
        assert c.post(f"/v1/chat/threads/{tid}/messages", {"body": "Coming down", "clientId": "c-1"}, format="json").status_code in (200, 201)
    rows = {r.title: r for r in PushOutbox.objects.all()}
    to_customer = next(r for r in rows.values() if r.user_id == world["customer"].id and r.source == "chat")
    to_rider = next(r for r in rows.values() if r.user_id == world["riderUser"].id and r.source == "chat")
    assert to_customer.app == "customer" and to_rider.app == "rider" and o["number"] in to_rider.title
    msgs = rc.get(f"/v1/chat/threads/{tid}/messages").json()["items"]
    assert {m["body"] for m in msgs if m["kind"] != "event"} == {"I'm at the gate", "Coming down"}
    assert [m["data"]["event"] for m in msgs if m["kind"] == "event"] == ["assigned"]  # M6: the chat opens at assignment
    assert rc.post("/v1/chat/threads", {"orderId": o["id"]}, format="json").json()["code"] == "wrong_app"
