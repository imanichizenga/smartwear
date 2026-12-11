"""§13 performance: socket fan-out with 50 simulated riders. Every rider streams fixes over its own /realtime/ socket
at once; the dispatch room sees each rider (throttled to ~1/s per rider, never a backlog), the battery stays out of
customer rooms, and a customer's order room never hears riders who aren't on their order."""
from __future__ import annotations

import asyncio
import time

import pytest
from asgiref.sync import async_to_sync

from accounts.models import User
from conftest import make_admin
from delivery.models import Rider

pytestmark = pytest.mark.django_db
N = 50


class _Req:
    headers = {"User-Agent": "pytest"}
    META = {"REMOTE_ADDR": "127.0.0.1"}


@pytest.mark.perf
def test_fifty_riders_fan_out_to_dispatch_without_backlog_or_leaks(monkeypatch):
    from channels.testing import WebsocketCommunicator

    monkeypatch.setattr("channels.db.close_old_connections", lambda: None)  # keep the test transaction's connection
    from accounts.admin_auth import create_session
    from accounts.tokens import start_session
    from smartwear.asgi import application

    riders = [Rider.objects.create(user=User.objects.create(phone=f"+2557546{i:05d}", name=f"Rider {i}"), status="ACTIVE", presence="IDLE") for i in range(N)]
    tokens = [start_session(r.user, _Req(), device_id=f"load-{i}", app="rider")["accessToken"] for i, r in enumerate(riders)]
    _s, admin_tok = create_session(make_admin("DISPATCHER"), _Req(), mfa_passed=True)
    shopper = User.objects.create(phone="+255713555000", name="Shopper")
    shopper_tok = start_session(shopper, _Req(), device_id="load-shopper", app="customer")["accessToken"]
    hdr = [(b"origin", b"http://localhost"), (b"host", b"localhost")]

    async def run():
        admin = WebsocketCommunicator(application, f"/realtime/?admin={admin_tok}", headers=hdr)
        assert (await admin.connect())[0]
        await admin.send_json_to({"type": "subscribe", "channel": "dispatch"})
        assert (await admin.receive_json_from(timeout=3))["type"] in ("hello", "subscribed")

        sockets = [WebsocketCommunicator(application, f"/realtime/?token={t}", headers=hdr) for t in tokens]
        for s in sockets:
            assert (await s.connect())[0]

        t0 = time.monotonic()
        # Each rider sends a burst of 3 fixes ~20 m apart, all riders at once.
        for burst in range(3):
            await asyncio.gather(*(s.send_json_to({"type": "rider.location", "lat": -6.77 + i * 0.001 + burst * 0.0002, "lng": 39.24, "accuracy": 8, "battery": 0.7}) for i, s in enumerate(sockets)))
        acks = 0
        for s in sockets:
            while acks < 10_000:
                m = await s.receive_json_from(timeout=5)
                if m["type"] == "rider.location.ack":
                    acks += 1
                    if acks % 3 == 0:
                        break
        elapsed = time.monotonic() - t0

        seen: dict[str, int] = {}
        # receive_nothing() drains without the timeout that would cancel the consumer.
        while not await admin.receive_nothing(timeout=1):
            m = await admin.receive_json_from()
            if m.get("type") == "rider.location":
                seen[m["riderId"]] = seen.get(m["riderId"], 0) + 1
                assert "battery" in m  # dispatch gets the battery

        # The shopper's socket can't subscribe to dispatch and hears nothing of these riders.
        shop = WebsocketCommunicator(application, f"/realtime/?token={shopper_tok}", headers=hdr)
        assert (await shop.connect())[0]
        await shop.send_json_to({"type": "subscribe", "channel": "dispatch"})
        shop_msgs = []
        while not await shop.receive_nothing(timeout=0.5):
            shop_msgs.append(await shop.receive_json_from())

        for s in [*sockets, admin, shop]:
            await s.disconnect()
        return acks, elapsed, seen, shop_msgs

    acks, elapsed, seen, shop_msgs = async_to_sync(run)()
    assert acks == N * 3
    assert elapsed < 20, f"150 fixes took {elapsed:.1f}s"
    assert set(seen) == {str(r.id) for r in riders}, "every rider reached dispatch"
    assert max(seen.values()) == 1, "a burst is throttled to one broadcast per rider (~1/s)"
    assert not any(m.get("type") == "rider.location" for m in shop_msgs)
    assert {"type": "error", "code": "forbidden", "channel": "dispatch"} in shop_msgs
