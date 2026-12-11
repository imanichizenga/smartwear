"""Milestone 7 — order calls: LiveKit room tokens only between participants of an active order, signalling on the
socket rooms, a high-priority push to wake the callee, missed / declined / ended outcomes, the native `tel:`
fallback (calls disabled or chosen), call logs on the order timeline, and the LiveKit Test connection."""
from __future__ import annotations

from datetime import timedelta

import httpx
import jwt
import pytest
from django.utils import timezone

from commerce.models import OrderEvent
from commerce.tests.test_order_lifecycle import world  # noqa: F401 - fixture
from conftest import admin_client, make_admin
from core import settings_service
from delivery.tests.test_dispatch_m3 import _assigned
from notifications import calls
from notifications.models import Call, PushOutbox

pytestmark = pytest.mark.django_db

SECRET = "test-secret-at-least-32-bytes-long-xxxxxx"


@pytest.fixture
def livekit():
    settings_service.update("calls", {"provider": "livekit", "apiUrl": "wss://example.livekit.cloud", "apiKey": "APItest", "apiSecret": SECRET, "ringTimeoutSeconds": 30})
    settings_service.update("push", {"provider": "sandbox"})


@pytest.fixture
def signals(monkeypatch):
    sent: list[tuple[str, dict]] = []
    monkeypatch.setattr(calls, "broadcast", lambda room, ev: sent.append((room, ev)))
    return sent


def test_in_app_call_rider_to_customer_rings_accepts_and_ends(world, admin_user, livekit, signals, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, _ = _assigned(world, admin_user)
    with django_capture_on_commit_callbacks(execute=True):
        r = rc.post("/v1/calls", {"orderId": o["id"], "to": "customer"}, format="json")
    assert r.status_code == 201, r.content
    d = r.json()
    assert d["mode"] == "in_app" and d["status"] == "ringing" and d["other"]["role"] == "customer"
    j = d["join"]
    assert j["url"] == "wss://example.livekit.cloud" and j["room"].startswith("call-")
    claims = jwt.decode(j["token"], SECRET, algorithms=["HS256"])
    # Opaque identity (no names or phones), the API key as issuer, microphone only, short-lived.
    assert claims["iss"] == "APItest" and claims["sub"].startswith("rider-") and "+255" not in claims["sub"]
    assert claims["video"] == {"room": j["room"], "roomJoin": True, "canPublish": True, "canSubscribe": True, "canPublishData": True, "canPublishSources": ["microphone"]}
    assert claims["exp"] - claims["nbf"] <= 30 * 60 + 10
    # Ringing reaches the customer's room and wakes their phone with a high-priority push.
    cid = d["id"]
    assert any(room == f"user.{world['customer'].id}" and ev["type"] == "call.ringing" and ev["from"]["role"] == "rider" for room, ev in signals)
    push = PushOutbox.objects.filter(user=world["customer"]).latest("created_at")
    assert push.priority == "high" and push.channel == "calls" and push.data["type"] == "call.ringing"
    # Only the callee answers; they get their own token for the same room.
    assert rc.post(f"/v1/calls/{cid}/accept").status_code == 403
    with django_capture_on_commit_callbacks(execute=True):
        a = c.post(f"/v1/calls/{cid}/accept").json()
    assert a["status"] == "accepted" and a["join"]["room"] == j["room"] and jwt.decode(a["join"]["token"], SECRET, algorithms=["HS256"])["sub"].startswith("customer-")
    assert any(ev["type"] == "call.accepted" for _, ev in signals)
    Call.objects.filter(id=cid).update(accepted_at=timezone.now() - timedelta(seconds=75))
    with django_capture_on_commit_callbacks(execute=True):
        e = rc.post(f"/v1/calls/{cid}/end").json()
    assert e["status"] == "ended" and 74 <= e["seconds"] <= 77
    assert any(ev["type"] == "call.ended" for _, ev in signals)
    # The order timeline has the log: who, how, how long.
    ev = OrderEvent.objects.filter(order_id=o["id"], type="call").latest("created_at")
    assert ev.data["from"] == "rider" and ev.data["to"] == "customer" and ev.data["mode"] == "in_app" and ev.data["status"] == "ended" and ev.data["seconds"] >= 74
    # Ending again is harmless.
    assert rc.post(f"/v1/calls/{cid}/end").json()["status"] == "ended"


def test_declined_missed_and_ring_timeout(world, admin_user, livekit, signals, django_capture_on_commit_callbacks):  # noqa: F811
    c, rc, o, _ = _assigned(world, admin_user)
    cid = c.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").json()["id"]
    assert rc.post(f"/v1/calls/{cid}/decline").json()["status"] == "declined"
    # The caller hangs up while it rings → missed, and the callee gets a "Missed call" push.
    cid = c.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").json()["id"]
    with django_capture_on_commit_callbacks(execute=True):
        assert c.post(f"/v1/calls/{cid}/end").json()["status"] == "missed"
    assert PushOutbox.objects.filter(user=world["riderUser"], app="rider", data__type="call.missed").exists()
    # Nobody answers: the ring timeout (early runs do nothing) marks it missed.
    cid = c.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").json()["id"]
    calls.ring_timeout(cid)
    assert Call.objects.get(id=cid).status == "ringing"
    Call.objects.filter(id=cid).update(created_at=timezone.now() - timedelta(seconds=31))
    calls.ring_timeout(cid)
    call = Call.objects.get(id=cid)
    assert call.status == "missed" and call.end_reason == "no_answer"
    assert [e.data["status"] for e in OrderEvent.objects.filter(order_id=o["id"], type="call").order_by("created_at")] == ["declined", "missed", "missed"]
    # A failed connection is logged as failed (the app then offers the phone call).
    cid = c.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").json()["id"]
    assert c.post(f"/v1/calls/{cid}/fail", {"reason": "ice_failed"}, format="json").json()["status"] == "failed"


def test_disabled_provider_falls_back_to_the_dialer_and_logs_it(world, admin_user):  # noqa: F811
    settings_service.update("calls", {"provider": "disabled"})
    c, rc, o, _ = _assigned(world, admin_user)
    d = rc.post("/v1/calls", {"orderId": o["id"], "to": "customer"}, format="json").json()
    assert d["mode"] == "native" and d["fallback"] is True and d["tel"] == world["customer"].phone and "join" not in d
    n = c.post("/v1/calls", {"orderId": o["id"], "to": "rider", "mode": "native"}, format="json").json()
    assert n["mode"] == "native" and n["fallback"] is False and n["tel"] == world["riderUser"].phone
    assert OrderEvent.objects.filter(order_id=o["id"], type="call", data__mode="native").count() == 2


def test_only_participants_of_an_active_order_may_call(world, admin_user, livekit):  # noqa: F811
    from accounts.models import User
    from conftest import user_client

    c, rc, o, _ = _assigned(world, admin_user)
    stranger = User.objects.create(phone="+255713000888", name="Stranger", phone_verified_at="2026-01-01T00:00:00Z")
    assert user_client(stranger).post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").status_code == 404
    assert c.post("/v1/calls", {"orderId": o["id"], "to": "customer"}, format="json").status_code == 400  # not yourself
    # Staff: dispatchers and support may call; finance may not.
    disp = admin_client(make_admin("DISPATCHER", "dispatch-call@example.com"))
    assert disp.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").status_code == 201
    fin = admin_client(make_admin("FINANCE", "finance-call@example.com"))
    assert fin.post("/v1/calls", {"orderId": o["id"], "to": "rider"}, format="json").status_code == 404
    # A customer calling Room Of Jeans rings the dispatch room when nobody owns the chat.
    d = c.post("/v1/calls", {"orderId": o["id"], "to": "staff"}, format="json").json()
    assert d["other"]["role"] == "staff" and d["other"]["name"]
    assert disp.post(f"/v1/calls/{d['id']}/accept").json()["status"] == "accepted"
    # Once the order is over, no calls (and no phone numbers).
    from commerce.models import Order
    from delivery.models import DeliveryJob

    DeliveryJob.objects.filter(order_id=o["id"]).update(status="COMPLETED")
    Order.objects.filter(id=o["id"]).update(status="DELIVERED")
    r = c.post("/v1/calls", {"orderId": o["id"], "to": "staff"}, format="json")
    assert r.status_code == 409 and r.json()["code"] == "call_unavailable"


def test_livekit_test_connection_creates_and_deletes_a_room(livekit, monkeypatch):
    seen: list[tuple[str, dict, str]] = []

    def handler(req: httpx.Request) -> httpx.Response:
        import json

        body = json.loads(req.content or b"{}")
        seen.append((req.url.path, body, req.headers["authorization"]))
        if req.url.path.endswith("/CreateRoom"):
            return httpx.Response(200, json={"name": body["name"], "sid": "RM_x"})
        return httpx.Response(200, json={})

    real = httpx.Client
    monkeypatch.setattr(calls.httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(handler), **kw))
    r = calls.test_calls({})
    assert r["ok"] is True, r
    assert [p for p, _, _ in seen] == ["/twirp/livekit.RoomService/CreateRoom", "/twirp/livekit.RoomService/DeleteRoom"]
    assert seen[0][1]["name"] == seen[1][1]["room"]
    tok = jwt.decode(seen[0][2].split(" ")[1], SECRET, algorithms=["HS256"])
    assert tok["video"]["roomCreate"] is True and tok["iss"] == "APItest"

    def refuse(req):
        return httpx.Response(401, json={"code": "unauthenticated", "msg": "invalid API key"})

    monkeypatch.setattr(calls.httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(refuse), **kw))
    r = calls.test_calls({})
    assert r["ok"] is False and "refused" in r["message"]
    settings_service.update("calls", {"provider": "disabled"})
    assert calls.test_calls({})["ok"] is False


def test_ringing_push_is_data_only_on_android_and_alerts_on_ios():
    from notifications.models import PushToken
    from notifications.push import _fcm_message

    t = PushToken(token="tok", provider="fcm", platform="android")
    ring = _fcm_message(t, "Asha", "Calling about order RJ-1", {"type": "call.ringing", "callId": "c1"}, "calls", None, "high")["message"]
    assert "notification" not in ring and ring["android"] == {"priority": "HIGH", "ttl": "30s"}
    assert ring["data"]["type"] == "call.ringing" and ring["apns"]["payload"]["aps"]["alert"]["title"] == "Asha"
    missed = _fcm_message(t, "Missed call", "Asha", {"type": "call.missed", "callId": "c1"}, "calls", None, "high")["message"]
    assert missed["notification"]["title"] == "Missed call" and missed["android"]["notification"]["channel_id"] == "calls"
