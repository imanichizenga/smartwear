"""Mobile tracking over actual ASGI sockets, without a browser Origin header."""
from datetime import timedelta

import pytest
from asgiref.sync import async_to_sync
from channels.testing import WebsocketCommunicator
from django.utils import timezone

from accounts.admin_auth import create_session
from accounts.tokens import start_session
from commerce.tests.test_order_lifecycle import world  # noqa: F401
from delivery.models import Rider
from delivery.tests.test_dispatch_m3 import NEAR_STORE, _en_route
from notifications.routing import websocket_urlpatterns
from notifications.ws_auth import authenticated_websocket

pytestmark = pytest.mark.django_db
HOST = [(b"host", b"localhost:8000")]


class _Req:
    headers = {"User-Agent": "test"}
    META = {"REMOTE_ADDR": "127.0.0.1"}


def _token(user, app):
    return start_session(user, _Req(), device_id=f"tracking-{app}", app=app)["accessToken"]


def test_native_tracking_reaches_only_the_customer(world, admin_user, monkeypatch, django_capture_on_commit_callbacks):  # noqa: F811
    from smartwear.asgi import application

    monkeypatch.setattr("channels.db.close_old_connections", lambda: None)
    _, _, order, _ = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    Rider.objects.filter(pk=world["rider"].pk).update(last_seen_at=timezone.now() - timedelta(seconds=10))
    customer = _token(world["customer"], "customer")
    rider = _token(world["riderUser"], "rider")
    other = _token(world["riderUser"], "customer")

    async def connect(token, kind):
        ws = WebsocketCommunicator(application, f"/realtime/?token={token}", headers=HOST)
        assert (await ws.connect())[0]
        assert await ws.receive_json_from() == {"type": "hello", "kind": kind}
        return ws

    async def run():
        shop = await connect(customer, "customer")
        courier = await connect(rider, "rider")
        unrelated = await connect(other, "customer")
        request = {"type": "subscribe", "channel": f"order.{order['id']}"}
        await unrelated.send_json_to(request)
        assert (await unrelated.receive_json_from())["code"] == "forbidden"
        await shop.send_json_to(request)
        assert (await shop.receive_json_from())["type"] == "subscribed"
        await courier.send_json_to({"type": "rider.location", "lat": NEAR_STORE[0], "lng": NEAR_STORE[1], "accuracy": 5})
        event = await shop.receive_json_from(timeout=3)
        if event["type"] == "job.route":
            event = await shop.receive_json_from(timeout=3)
        assert event["type"] == "rider.location" and event["orderId"] == order["id"]
        assert (event["lat"], event["lng"]) == NEAR_STORE
        assert await unrelated.receive_nothing()
        for ws in (shop, courier, unrelated):
            await ws.disconnect()

    async_to_sync(run)()


def test_native_auth_does_not_relax_browser_or_admin_checks(customer, admin_user, settings, monkeypatch):
    from channels.routing import URLRouter

    monkeypatch.setattr("channels.db.close_old_connections", lambda: None)
    settings.ALLOWED_HOSTS = ["localhost"]
    application = authenticated_websocket(URLRouter(websocket_urlpatterns))
    token = _token(customer, "customer")
    _, admin = create_session(admin_user, _Req(), mfa_passed=True)

    async def run():
        for query, headers in [
            ("", HOST),
            ("token=invalid", HOST),
            (f"admin={admin}", HOST),
            ("", [*HOST, (b"cookie", f"sw_admin={admin}".encode())]),
            (f"token={token}", [(b"host", b"untrusted.invalid")]),
            (f"token={token}", [*HOST, (b"origin", b"https://untrusted.invalid")]),
            (f"token={token}", [*HOST, (b"origin", b"null")]),
        ]:
            ws = WebsocketCommunicator(application, f"/realtime/?{query}", headers=headers)
            assert not (await ws.connect())[0]
            await ws.disconnect()
        browser = WebsocketCommunicator(application, f"/realtime/?token={token}", headers=[*HOST, (b"origin", b"http://localhost")])
        assert (await browser.connect())[0]
        await browser.disconnect()

    async_to_sync(run)()
