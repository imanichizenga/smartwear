"""Two apps, one account (RIDER_APP_M4 §3.2 / §5): the shopping app and the Room Of Jeans Rider app get separate
sessions (JWT claim `app`), separate push tokens, and can never use each other's endpoints or socket powers."""
from __future__ import annotations

import re

import httpx
import pytest
import respx
from asgiref.sync import async_to_sync

from accounts.models import Session, User
from conftest import admin_client, rider_client, user_client
from core import settings_service
from delivery.models import Rider
from notifications.models import PushOutbox, PushToken

pytestmark = pytest.mark.django_db
SMS = "https://apisms.beem.africa/v1/send"
PHONE = "+255754600100"


def _rider(status: str = "ACTIVE", phone: str = PHONE) -> Rider:
    return Rider.objects.create(user=User.objects.create(phone=phone, name="Juma Rider"), status=status, suspended_reason="Late documents" if status == "SUSPENDED" else "")


@respx.mock
def _verify(api, phone: str, app: str = "rider"):
    settings_service.update("sms.beem", {"apiKey": "key-123", "secretKey": "secret-3fA9", "senderId": "ROJ"})
    sent: dict = {}
    respx.post(SMS).mock(side_effect=lambda r: (sent.__setitem__("body", r.read().decode()), httpx.Response(200, json={"successful": True, "code": 100}))[1])
    assert api.post("/v1/auth/otp/request", {"phone": phone}, format="json").status_code == 200
    code = re.search(r"\b(\d{6})\b", sent["body"]).group(1)
    return api.post("/v1/auth/otp/verify", {"phone": phone, "code": code, "deviceId": "rider-dev", "platform": "android", "app": app}, format="json", HTTP_X_DEVICE_ID="rider-dev")


# ---------------------------------------------------------------- sign-in gate
def test_rider_sign_in_active_gets_a_rider_session(api):
    _rider("ACTIVE")
    r = _verify(api, PHONE)
    assert r.status_code == 200, r.json()
    assert r.json()["next"] == "rider_home" and r.json()["isNewUser"] is False
    assert Session.objects.get(user__phone=PHONE).app == "rider"
    me = api.get("/v1/rider/me", HTTP_AUTHORIZATION=f"Bearer {r.json()['accessToken']}")
    assert me.status_code == 200 and me.json()["rider"]["status"] == "ACTIVE"


@pytest.mark.parametrize(("status", "code"), [("PENDING", "rider_pending"), ("SUSPENDED", "rider_suspended"), ("OFFBOARDED", "not_a_rider")])
def test_rider_sign_in_gate_by_status(api, status, code):
    _rider(status)
    r = _verify(api, PHONE)
    assert r.status_code == 403 and r.json()["code"] == code
    if status == "SUSPENDED":
        assert r.json()["details"]["reason"] == "Late documents"
    assert not Session.objects.exists()


def test_rider_sign_in_unknown_number_never_creates_an_account(api):
    r = _verify(api, "+255754600999")
    assert r.status_code == 403 and r.json()["code"] == "not_a_rider"
    assert not User.objects.filter(phone="+255754600999").exists()


def test_a_rider_signing_in_to_the_shopping_app_is_a_customer(api):
    _rider("ACTIVE")
    r = _verify(api, PHONE, app="customer")
    assert r.status_code == 200 and r.json()["next"] == "home"
    assert Session.objects.get(user__phone=PHONE).app == "customer"


# ---------------------------------------------------------------- endpoint separation
def test_customer_session_cannot_use_rider_endpoints_even_for_a_rider():
    rider = _rider("ACTIVE")
    r = user_client(rider.user).get("/v1/rider/me")
    assert r.status_code == 403 and r.json()["code"] == "wrong_app"


def test_rider_session_cannot_shop():
    rider = _rider("ACTIVE")
    rc = rider_client(rider.user)
    for path in ("/v1/cart", "/v1/wishlist", "/v1/orders"):
        r = rc.get(path)
        assert r.status_code == 403 and r.json()["code"] == "wrong_app", path
    assert rc.get("/v1/rider/me").status_code == 200
    assert rc.get("/v1/me").status_code == 200  # shared account endpoints still work


def test_suspending_a_rider_ends_their_rider_session():
    rider = _rider("ACTIVE")
    rc = rider_client(rider.user)
    Rider.objects.filter(pk=rider.pk).update(status="SUSPENDED")
    r = rc.get("/v1/rider/me")
    assert r.status_code == 403 and r.json()["code"] == "rider_inactive" and r.json()["details"]["riderStatus"] == "SUSPENDED"


# ---------------------------------------------------------------- push targeting
def _register(client, token: str, **extra):
    return client.post("/v1/push-tokens", {"token": token, "provider": "fcm", "platform": "android", **extra}, format="json")


def test_push_tokens_are_tagged_with_the_session_app():
    rider = _rider("ACTIVE")
    assert _register(user_client(rider.user), "shop-token").status_code == 200
    assert _register(rider_client(rider.user), "rider-token", app="rider").status_code == 200
    assert PushToken.objects.get(token="shop-token").app == "customer"
    assert PushToken.objects.get(token="rider-token").app == "rider"
    # A session can't register a token for the other app.
    r = _register(user_client(rider.user), "sneaky", app="rider")
    assert r.status_code == 403 and r.json()["code"] == "wrong_app"


def test_pushes_reach_only_the_right_app(django_capture_on_commit_callbacks):
    from notifications.service import notify

    settings_service.update("push", {"provider": "sandbox"})
    rider = _rider("ACTIVE")
    _register(user_client(rider.user), "shop-token")
    _register(rider_client(rider.user), "rider-token")
    with django_capture_on_commit_callbacks(execute=True):
        notify(rider.user, "rider.assigned", {"orderNumber": "RJ-1001", "storeName": "Room Of Jeans Mlimani City"}, data={"jobId": "j1"}, inbox=False)
        notify(rider.user, "order.delivered", {}, data={"orderId": "o1"})
    by_title = {o.title: o for o in PushOutbox.objects.select_related("token")}
    assigned, delivered = by_title["New delivery assigned"], by_title["Delivered"]
    assert assigned.app == "rider" and assigned.token.token == "rider-token" and assigned.channel == "assignments"
    assert delivered.app == "customer" and delivered.token.token == "shop-token"
    assert PushOutbox.objects.count() == 2
    rows = admin_client(_admin()).get("/v1/admin/push/outbox").json()["items"]
    assert {r["app"] for r in rows} == {"rider", "customer"}


def test_marketing_never_reaches_the_rider_app(django_capture_on_commit_callbacks):
    from notifications import push

    settings_service.update("push", {"provider": "sandbox"})
    rider = _rider("ACTIVE")
    _register(rider_client(rider.user), "rider-token")
    res = push.send(list(PushToken.objects.all()), "Sale", "50% off", {"type": "campaign"}, channel="marketing", users=[rider.user], app="customer")
    assert res["sent"] == 0
    assert not PushOutbox.objects.filter(token__token="rider-token").exists()


def _admin():
    from conftest import make_admin

    return make_admin("SUPER_ADMIN", "push-owner@smartwear.test")


# ---------------------------------------------------------------- telemetry
def test_rider_app_state_feeds_admin_riders():
    settings_service.update("riderApp", {"minVersion": "1.2.0"})
    rider = _rider("ACTIVE")
    r = rider_client(rider.user).post("/v1/rider/app-state", {"version": "1.1.9", "platform": "android", "pushEnabled": True, "location": "always"}, format="json")
    assert r.status_code == 200 and r.json()["updateRequired"] is True and r.json()["minVersion"] == "1.2.0"
    assert user_client(rider.user).post("/v1/rider/app-state", {"version": "9"}, format="json").status_code == 403
    rows = admin_client(_admin()).get("/v1/admin/riders").json()["items"]
    app = next(x for x in rows if x["id"] == str(rider.id))["app"]
    assert app["version"] == "1.1.9" and app["platform"] == "android" and app["pushEnabled"] is True and app["location"] == "always" and app["outdated"] is True and app["seenAt"]


def test_public_config_has_rider_app_links(api):
    cfg = api.get("/v1/config/public").json()
    assert cfg["riderApp"]["playStoreUrl"].endswith("tz.co.roomofjeans.rider")


# ---------------------------------------------------------------- websocket
def test_socket_app_claim_decides_rider_powers(monkeypatch):
    from channels.testing import WebsocketCommunicator

    # Channels closes "old" DB connections around every DB call; in a test that would close the test transaction's
    # connection. The DB calls run on this thread (thread-sensitive), so they see the test's rows.
    monkeypatch.setattr("channels.db.close_old_connections", lambda: None)

    from accounts.tokens import start_session
    from smartwear.asgi import application

    rider = _rider("ACTIVE")
    rider.presence = "IDLE"
    rider.save(update_fields=["presence"])

    class Req:
        headers = {"User-Agent": "pytest"}
        META = {"REMOTE_ADDR": "127.0.0.1"}

    def token(app):
        return start_session(rider.user, Req(), device_id=f"ws-{app}", app=app)["accessToken"]

    async def talk(tok):
        c = WebsocketCommunicator(application, f"/realtime/?token={tok}", headers=[(b"origin", b"http://localhost"), (b"host", b"localhost")])
        ok, _ = await c.connect()
        assert ok
        await c.send_json_to({"type": "subscribe", "channel": f"rider.{rider.id}"})
        await c.send_json_to({"type": "rider.location", "lat": -6.77, "lng": 39.24})
        await c.send_json_to({"type": "ping"})
        got = []
        while True:
            m = await c.receive_json_from(timeout=3)
            got.append(m)
            if m["type"] == "pong":
                break
        await c.disconnect()
        return got

    rider_msgs = async_to_sync(talk)(token("rider"))
    assert any(m["type"] == "rider.location.ack" for m in rider_msgs)
    shop_msgs = async_to_sync(talk)(token("customer"))
    assert not any(m["type"] == "rider.location.ack" for m in shop_msgs)
    rider.refresh_from_db()
    assert rider.last_location is not None and abs(rider.last_location.y + 6.77) < 1e-6
