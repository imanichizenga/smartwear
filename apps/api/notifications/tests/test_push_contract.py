"""
Push contract tests without real credentials: FCM HTTP v1 and APNs mocked with their documented responses
(fixtures/fcm), plus the sandbox provider that writes everything to PushOutbox and never touches the network.
"""
from __future__ import annotations

import json
from pathlib import Path

import httpx
import pytest
import respx
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

from accounts.models import User
from conftest import admin_client
from core import settings_service
from notifications import push
from notifications.models import PushOutbox, PushToken

pytestmark = pytest.mark.django_db
FIX = Path(__file__).parent / "fixtures" / "fcm"
FCM_URL = "https://fcm.googleapis.com/v1/projects/smartwear-test/messages:send"


def fx(name: str) -> dict:
    return json.loads((FIX / name).read_text())


class _Creds:
    valid = True
    token = "ya29.fake-access-token"


@pytest.fixture
def fcm(monkeypatch):
    settings_service.update("push", {"provider": "fcm_apns", "fcmServiceAccountJson": json.dumps({"project_id": "smartwear-test", "type": "service_account"})})
    monkeypatch.setattr(push, "_fcm_credentials", lambda _sa: (_Creds(), "smartwear-test"))
    sleeps: list[float] = []
    monkeypatch.setattr(push, "_sleep", sleeps.append)
    return sleeps


@pytest.fixture
def user():
    return User.objects.create(phone="+255754111222", name="Asha Customer")


def _token(user, n: int = 1, provider: str = "fcm", platform: str = "android") -> PushToken:
    return PushToken.objects.create(user=user, token=f"{provider}-token-{n}", provider=provider, platform=platform)


# ------------------------------------------------------------------ FCM HTTP v1


@respx.mock
def test_fcm_success_sends_v1_message_with_rich_image(fcm, user):
    t = _token(user)
    route = respx.post(FCM_URL).mock(return_value=httpx.Response(200, json=fx("send_ok.json")))
    res = push.send([t], "New drop", "Zuri dress — TZS 85,000", {"type": "product", "productId": "p1", "route": "/p/zuri"}, image="https://cdn.example/zuri.jpg", channel="marketing", priority="normal")
    assert res == {"sent": 1, "ok": 1, "errors": [], "okTokens": [t.pk]}
    req = route.calls[0].request
    assert req.headers["Authorization"] == "Bearer ya29.fake-access-token"
    msg = json.loads(req.content)["message"]
    assert msg["token"] == "fcm-token-1" and msg["notification"] == {"title": "New drop", "body": "Zuri dress — TZS 85,000", "image": "https://cdn.example/zuri.jpg"}
    assert msg["data"] == {"type": "product", "productId": "p1", "route": "/p/zuri"}  # FCM data values must be strings
    assert msg["android"]["notification"]["channel_id"] == "marketing" and msg["android"]["priority"] == "NORMAL"
    assert msg["apns"]["payload"]["aps"]["mutable-content"] == 1 and msg["apns"]["fcm_options"]["image"] == "https://cdn.example/zuri.jpg"


@respx.mock
def test_fcm_unregistered_disables_the_token(fcm, user):
    t = _token(user)
    respx.post(FCM_URL).mock(return_value=httpx.Response(404, json=fx("unregistered.json")))
    res = push.send([t], "Hi", "There")
    assert res["ok"] == 0 and res["errors"] == ["UNREGISTERED"]
    t.refresh_from_db()
    assert t.disabled_at is not None
    assert push.send_to_user(user, "Again", "Nobody")["sent"] == 0


@respx.mock
def test_fcm_invalid_token_disables_but_invalid_payload_does_not(fcm, user):
    bad, good = _token(user, 1), _token(user, 2)

    def reply(request):
        tok = json.loads(request.content)["message"]["token"]
        return httpx.Response(400, json=fx("invalid_token.json" if tok == bad.token else "invalid_payload.json"))

    respx.post(FCM_URL).mock(side_effect=reply)
    res = push.send([bad, good], "Hi", "There", image="not a url")
    assert res["ok"] == 0 and res["errors"] == ["INVALID_ARGUMENT", "INVALID_ARGUMENT"]
    bad.refresh_from_db()
    good.refresh_from_db()
    assert bad.disabled_at is not None, "a malformed token is dead"
    assert good.disabled_at is None, "a bad image URL must never disable the device"


@respx.mock
def test_fcm_quota_retries_with_retry_after_then_succeeds(fcm, user):
    t = _token(user)
    route = respx.post(FCM_URL).mock(side_effect=[httpx.Response(429, json=fx("quota.json"), headers={"Retry-After": "2"}), httpx.Response(200, json=fx("send_ok.json"))])
    res = push.send([t], "Hi", "There")
    assert res["ok"] == 1 and route.call_count == 2
    assert fcm == [2.0]


@respx.mock
def test_fcm_5xx_backs_off_exponentially_and_reports_unavailable(fcm, user):
    t = _token(user)
    route = respx.post(FCM_URL).mock(return_value=httpx.Response(503, json=fx("unavailable.json")))
    res = push.send([t], "Hi", "There")
    assert route.call_count == push.FCM_MAX_ATTEMPTS
    assert fcm == [0.5, 1.0]
    assert res["ok"] == 0 and res["errors"] == ["UNAVAILABLE"]
    t.refresh_from_db()
    assert t.disabled_at is None, "an outage must not cost us the device"


@respx.mock
def test_fcm_network_error_retries(fcm, user):
    t = _token(user)
    route = respx.post(FCM_URL).mock(side_effect=[httpx.ConnectError("reset"), httpx.Response(200, json=fx("send_ok.json"))])
    assert push.send([t], "Hi", "There")["ok"] == 1 and route.call_count == 2


def test_fcm_bad_service_account_is_reported_not_raised(user, monkeypatch):
    settings_service.update("push", {"provider": "fcm_apns", "fcmServiceAccountJson": "{not json"})
    push._fcm_credentials.cache_clear()
    res = push.send([_token(user)], "Hi", "There")
    assert res["ok"] == 0 and res["errors"][0].startswith("FCM credentials rejected")


# ------------------------------------------------------------------ APNs


@pytest.fixture
def apns():
    key = ec.generate_private_key(ec.SECP256R1()).private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    settings_service.update("push", {"provider": "fcm_apns", "apnsKeyP8": key, "apnsKeyId": "ABC123DEFG", "apnsTeamId": "TEAM123456", "apnsBundleId": "africa.smartwear.app", "apnsSandbox": True})
    push._apns_jwt.clear()


@respx.mock
def test_apns_success_and_unregistered(apns, user):
    ok, gone = _token(user, 1, "apns", "ios"), _token(user, 2, "apns", "ios")
    host = "https://api.sandbox.push.apple.com/3/device"
    respx.post(f"{host}/{ok.token}").mock(return_value=httpx.Response(200))
    r2 = respx.post(f"{host}/{gone.token}").mock(return_value=httpx.Response(410, json={"reason": "Unregistered", "timestamp": 1733650000000}))
    res = push.send([ok, gone], "Hi", "There", {"orderId": "o1"})
    assert res["ok"] == 1 and res["errors"] == ["Unregistered"]
    req = r2.calls[0].request
    assert req.headers["apns-topic"] == "africa.smartwear.app" and req.headers["authorization"].startswith("bearer ey")
    assert json.loads(req.content) == {"aps": {"alert": {"title": "Hi", "body": "There"}, "sound": "default"}, "orderId": "o1"}
    gone.refresh_from_db()
    assert gone.disabled_at is not None


# ------------------------------------------------------------------ sandbox


@pytest.fixture
def sandbox():
    settings_service.update("push", {"provider": "sandbox", "quietHoursEnabled": False})


def test_sandbox_writes_the_outbox_and_sends_nothing(sandbox, user):
    t = _token(user, 1, "fcm", "ios")
    with respx.mock(assert_all_mocked=True):  # any network call would raise
        res = push.send_to_user(user, "Your rider is here", "Juma is outside", {"type": "order.arrived", "orderId": "o1", "route": "/orders/o1"}, channel="orders")
    assert res["sandbox"] and res["ok"] == 1 and res["okTokens"] == [t.pk]
    row = PushOutbox.objects.get()
    assert (row.user_id, row.token_id, row.platform, row.provider) == (user.id, t.id, "ios", "fcm")
    assert (row.title, row.body, row.deep_link, row.channel, row.source) == ("Your rider is here", "Juma is outside", "/orders/o1", "orders", "delivery")
    assert push.route_of({"orderId": "o9"}) == "/orders/o9/track" and push.route_of({"threadId": "t1", "orderId": "o9"}) == "/chat/t1"


def test_sandbox_records_recipients_without_a_device(sandbox, user):
    res = push.send_to_user(user, "Hello", "World")
    assert res["sent"] == 0 and res["outbox"] == 1
    assert PushOutbox.objects.get().platform == "none"


def test_sandbox_campaign_lands_in_the_outbox(sandbox, admin_user):
    from marketing.models import Campaign
    from marketing.tasks import send_campaign

    users = [User.objects.create(phone=f"+25575400{i:04d}", name=f"Fan {i}", phone_verified_at="2026-01-01T00:00:00Z") for i in range(3)]
    _token(users[0], 1)
    c = Campaign.objects.create(name="Drop", channel="push", title="New in", body="Fresh denim", audience={}, created_by=admin_user)
    stats = send_campaign(str(c.id))
    # The sandbox previews the whole audience: one device row + one "no device" row per other customer.
    assert stats["audience"] == 3 and stats["delivered"] == 1
    rows = PushOutbox.objects.filter(source="campaign")
    assert rows.count() == 3 and {r.title for r in rows} == {"New in"}
    assert sorted(rows.values_list("platform", flat=True)) == ["android", "none", "none"]


def test_admin_outbox_endpoint_lists_and_clears(sandbox, user, admin_user):
    push.send_to_user(user, "One", "First", {"type": "campaign", "route": "/c/1"})
    push.send_to_user(user, "Two", "Second", {"type": "chat", "threadId": "t"})
    c = admin_client(admin_user)
    body = c.get("/v1/admin/push/outbox").json()
    assert body["sandbox"] is True and body["total"] == 2
    assert [i["title"] for i in body["items"]] == ["Two", "One"]
    assert body["items"][1]["deepLink"] == "/c/1" and body["items"][1]["recipient"]["name"] == "Asha Customer"
    assert [i["title"] for i in c.get("/v1/admin/push/outbox", {"source": "chat"}).json()["items"]] == ["Two"]
    assert c.delete("/v1/admin/push/outbox").json() == {"deleted": 2}
    assert PushOutbox.objects.count() == 0


def test_push_test_connection_in_sandbox(sandbox, admin_user):
    from core.integrations.testers import test_push

    res = test_push({}, admin=admin_user)
    # No credentials yet: the test reports that, stays in Sandbox, and still writes a preview to the outbox.
    assert not res["ok"] and "Firebase service account" in res["message"]
    assert settings_service.get("push").provider == "sandbox"
    assert any("Push outbox" in c["message"] for c in res["checks"])
    assert PushOutbox.objects.filter(admin=admin_user).count() == 1


# ------------------------------------------------------------------ provider default + Test connection switch


def test_provider_defaults_to_sandbox_until_credentials_exist():
    from core.settings_schema import Push

    assert Push().provider == "sandbox"
    assert Push.model_validate({}).provider == "sandbox"
    assert Push.model_validate({"fcmServiceAccountJson": "{...}"}).provider == "fcm_apns"
    # The retired Expo value never stays: live only with credentials.
    assert Push.model_validate({"provider": "expo"}).provider == "sandbox"
    assert Push.model_validate({"provider": "expo", "apnsKeyP8": "-----BEGIN"}).provider == "fcm_apns"
    assert Push.model_validate({"provider": "sandbox", "fcmServiceAccountJson": "{...}"}).provider == "sandbox"


@respx.mock
def test_expo_tokens_are_skipped_harmlessly(fcm, user):
    old, new = _token(user, 1, "expo"), _token(user, 2, "fcm")
    route = respx.post(FCM_URL).mock(return_value=httpx.Response(200, json=fx("send_ok.json")))
    res = push.send([old, new], "Hi", "There")
    assert res == {"sent": 1, "ok": 1, "errors": [], "okTokens": [new.pk]}
    assert len(route.calls) == 1 and json.loads(route.calls[0].request.content)["message"]["token"] == "fcm-token-2"
    old.refresh_from_db()
    assert old.disabled_at is None  # left alone, not an error
    with respx.mock(assert_all_mocked=True):  # an Expo-only recipient: no network at all
        assert push.send([old], "Hi", "There")["sent"] == 0


@pytest.fixture
def sa_saved(monkeypatch):
    """Credentials pasted while still in Sandbox."""
    settings_service.update("push", {"provider": "sandbox", "fcmServiceAccountJson": json.dumps({"project_id": "smartwear-test", "type": "service_account"})})
    monkeypatch.setattr(push, "_fcm_credentials", lambda _sa: (_Creds(), "smartwear-test"))


@respx.mock
def test_test_connection_validates_fcm_without_a_device_and_switches_to_live(sa_saved, admin_user):
    from core.integrations.testers import test_push

    route = respx.post(FCM_URL).mock(return_value=httpx.Response(200, json={"name": "projects/smartwear-test/messages/0:1"}))
    res = test_push({}, admin=admin_user)
    body = json.loads(route.calls[0].request.content)
    assert body["validate_only"] is True and body["message"]["topic"] == "sw-connection-test"  # nothing delivered
    assert res["ok"] and any(c["name"] == "Provider" and "Switched" in c["message"] for c in res["checks"])
    assert settings_service.get("push").provider == "fcm_apns"
    assert PushOutbox.objects.count() == 0


@respx.mock
def test_test_connection_explains_fcm_api_not_enabled_and_stays_in_sandbox(sa_saved, admin_user):
    from core.integrations.testers import test_push

    respx.post(FCM_URL).mock(return_value=httpx.Response(403, json={"error": {"code": 403, "message": "Firebase Cloud Messaging API has not been used in project 123 before or it is disabled.", "status": "PERMISSION_DENIED"}}))
    res = test_push({}, admin=admin_user)
    assert not res["ok"] and "Firebase Cloud Messaging" in res["message"]
    assert settings_service.get("push").provider == "sandbox"


@respx.mock
def test_apns_key_check_uses_bad_device_token_as_proof(apns):
    route = respx.post("https://api.sandbox.push.apple.com/3/device/" + "0" * 64).mock(return_value=httpx.Response(400, json={"reason": "BadDeviceToken"}))
    assert push.check_apns() == (True, "Apple accepted the key for africa.smartwear.app")
    assert route.calls[0].request.headers["authorization"].startswith("bearer ey")
    route.mock(return_value=httpx.Response(403, json={"reason": "InvalidProviderToken"}))
    ok, msg = push.check_apns()
    assert not ok and "key ID and team ID" in msg
