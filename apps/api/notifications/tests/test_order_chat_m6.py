"""Milestone 6 — one chat per order with three parties: customer and rider from assignment, Room Of Jeans staff once
they join; system events for the trip; location pins; per-party read ticks and unread; pushes to everyone but the
sender; read-only after `chatReadOnlyAfterHours`; a reassigned rider loses the thread; support chats unchanged."""
from __future__ import annotations

from datetime import timedelta

import pytest
from django.utils import timezone

from commerce.tests.test_order_lifecycle import world  # noqa: F401 - fixture
from conftest import admin_client, make_admin
from core import settings_service
from delivery.models import DeliveryJob
from delivery.tests.test_dispatch_m3 import _assigned, _en_route
from notifications.models import ChatThread, PushOutbox

pytestmark = pytest.mark.django_db


def _tid(o) -> str:
    return str(ChatThread.objects.get(kind="order", order_id=o["id"]).id)


def _events(client, tid) -> list[str]:
    return [m["data"]["event"] for m in client.get(f"/v1/chat/threads/{tid}/messages").json()["items"] if m["kind"] == "event"]


def test_assignment_opens_the_chat_and_steps_post_events(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    tid = _tid(o)
    assert _events(c, tid) == ["assigned", "started"]
    with django_capture_on_commit_callbacks(execute=True):
        assert admin_client(admin_user).post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "COMPLETED", "reason": "Phone died at gate", "cashCollected": True}, format="json").status_code == 200
    assert _events(c, tid) == ["assigned", "started", "arrived", "delivered"]
    # The customer and the rider are both in it, with role-tagged participants.
    t = c.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]
    assert t["participants"]["rider"]["name"] and t["participants"]["staff"] == []
    first = c.get(f"/v1/chat/threads/{tid}/messages").json()["items"][0]
    assert first["sender"] == "system" and "delivering" in first["body"]


def test_staff_joins_then_all_three_get_unread_and_pushes(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("push", {"provider": "sandbox"})
    c, rc, o, _ = _assigned(world, admin_user)
    tid = _tid(o)
    adm = admin_client(admin_user)
    # Reading the order chat from Live Operations doesn't join it.
    g = adm.get(f"/v1/admin/orders/{o['id']}/chat").json()["thread"]
    assert g["id"] == tid and g["joined"] is False
    with django_capture_on_commit_callbacks(execute=True):
        c.post(f"/v1/chat/threads/{tid}/messages", {"body": "Gate is blue"}, format="json")
    t = ChatThread.objects.get(pk=tid)
    assert t.unread_for_rider == 1 and t.unread_for_staff == 0  # staff not in it yet
    # Join (once), then a staff message reaches both the customer and the rider.
    j = adm.post(f"/v1/admin/orders/{o['id']}/chat", {"join": True}, format="json").json()["thread"]
    assert j["joined"] is True and [s["name"] for s in j["participants"]["staff"]]
    adm.post(f"/v1/admin/orders/{o['id']}/chat", {"join": True}, format="json")
    assert _events(c, tid).count("joined") == 1
    PushOutbox.objects.all().delete()
    with django_capture_on_commit_callbacks(execute=True):
        r = adm.post(f"/v1/chat/threads/{tid}/messages", {"body": "We're on it", "clientId": "s-1"}, format="json")
        assert r.status_code == 201 and r.json()["sender"] == "staff" and "·" in r.json()["name"]
    t.refresh_from_db()
    assert t.unread_for_user >= 1 and t.unread_for_rider == 2
    apps = {(p.user_id, p.app) for p in PushOutbox.objects.filter(source="chat")}
    assert (world["customer"].id, "customer") in apps and (world["riderUser"].id, "rider") in apps
    # Now the customer's and the rider's messages count for staff too.
    with django_capture_on_commit_callbacks(execute=True):
        rc.post(f"/v1/chat/threads/{tid}/messages", {"body": "I'm outside"}, format="json")
    t.refresh_from_db()
    assert t.unread_for_staff == 1


def test_read_ticks_per_party_and_location_pins(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, _ = _assigned(world, admin_user)
    tid = _tid(o)
    with django_capture_on_commit_callbacks(execute=True):
        m = c.post(f"/v1/chat/threads/{tid}/messages", {"body": "", "location": {"lat": -6.7712, "lng": 39.2399, "label": "Blue gate"}}, format="json").json()
    assert m["kind"] == "location" and m["data"] == {"lat": -6.7712, "lng": 39.2399, "label": "Blue gate"}
    assert c.post(f"/v1/chat/threads/{tid}/messages", {"location": {"lat": 200, "lng": 0}}, format="json").status_code == 400
    assert c.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]["readBy"]["rider"] is None
    rc.get(f"/v1/chat/threads/{tid}/messages")  # the rider opens it
    read_by = c.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]["readBy"]
    assert read_by["rider"] and read_by["customer"] and read_by["staff"] is None


def test_read_only_after_the_window_and_rider_privacy(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    tid = _tid(o)
    assert rc.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]["customer"]["phone"]
    with django_capture_on_commit_callbacks(execute=True):
        admin_client(admin_user).post(f"/v1/admin/dispatch/jobs/{jid}/advance", {"to": "COMPLETED", "reason": "Phone died at gate", "cashCollected": True}, format="json")
    # Still open right after delivery; the rider no longer sees the phone number.
    t = rc.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]
    assert t["canReply"] is True and t["customer"]["phone"] is None
    assert c.post(f"/v1/chat/threads/{tid}/messages", {"body": "Thanks!"}, format="json").status_code == 201
    # 48 h later: read-only for everyone, still readable.
    DeliveryJob.objects.filter(pk=jid).update(completed_at=timezone.now() - timedelta(hours=49))
    t = c.get(f"/v1/chat/threads/{tid}/messages").json()["thread"]
    assert t["canReply"] is False and t["window"]["open"] is False
    r = rc.post(f"/v1/chat/threads/{tid}/messages", {"body": "hello?"}, format="json")
    assert r.status_code == 409 and r.json()["code"] == "thread_read_only"
    assert rc.get(f"/v1/chat/threads/{tid}/messages").status_code == 200


def test_a_reassigned_rider_loses_the_thread(world, admin_user):  # noqa: F811
    from conftest import rider_client
    from delivery.models import Rider

    c, rc, o, jid = _assigned(world, admin_user)
    tid = _tid(o)
    assert rc.get(f"/v1/chat/threads/{tid}/messages").status_code == 200
    # Hand the job to another rider: the first one can no longer read it.
    from accounts.models import User

    ou = User.objects.create(phone="+255713000777", name="Halima Said", phone_verified_at="2026-01-01T00:00:00Z")
    other = Rider.objects.create(user=ou, status="ACTIVE", rating_avg=4.7)
    orc = rider_client(other.user)
    orc.post("/v1/rider/presence", {"online": True, "lat": -6.77, "lng": 39.24}, format="json")
    assert admin_client(admin_user).post(f"/v1/admin/orders/{o['id']}/actions", {"action": "assign", "riderId": str(other.id)}, format="json").status_code == 200
    assert rc.get(f"/v1/chat/threads/{tid}/messages").status_code == 404
    assert orc.get(f"/v1/chat/threads/{tid}/messages").status_code == 200


def test_who_may_open_and_write_order_chats(world, admin_user):  # noqa: F811
    _, _, o, _ = _assigned(world, admin_user)
    tid = _tid(o)
    disp = admin_client(make_admin("DISPATCHER", "dispatch-chat@example.com"))
    assert disp.post(f"/v1/admin/orders/{o['id']}/chat", {"join": True}, format="json").status_code == 201
    assert disp.post(f"/v1/chat/threads/{tid}/messages", {"body": "Dispatch here"}, format="json").status_code == 201
    fin = admin_client(make_admin("FINANCE", "finance-chat@example.com"))
    assert fin.get(f"/v1/admin/orders/{o['id']}/chat").status_code == 403
    assert fin.get(f"/v1/chat/threads/{tid}/messages").status_code == 403
