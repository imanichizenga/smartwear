"""Tiny counters in Redis, bucketed per minute and kept for 2 hours (FCM failures, payment reconciliation, …),
plus the Celery heartbeat. Never raises: monitoring must not break the code it measures."""
from __future__ import annotations

import time

from core.settings_service import redis_client

_KEY = "sw:mon:m:{name}:{minute}"
HEARTBEAT = "sw:mon:heartbeat"


def incr(name: str, n: int = 1) -> None:
    if n <= 0:
        return
    try:
        k = _KEY.format(name=name, minute=int(time.time() // 60))
        p = redis_client().pipeline()
        p.incrby(k, n)
        p.expire(k, 7200)
        p.execute()
    except Exception:  # noqa: BLE001, S110
        pass


def total(name: str, minutes: int) -> int:
    try:
        now = int(time.time() // 60)
        vals = redis_client().mget([_KEY.format(name=name, minute=m) for m in range(now - minutes + 1, now + 1)])
        return sum(int(v or 0) for v in vals)
    except Exception:  # noqa: BLE001
        return 0


def beat() -> None:
    try:
        redis_client().set(HEARTBEAT, str(time.time()), ex=86400)
    except Exception:  # noqa: BLE001, S110
        pass


def heartbeat_age() -> float | None:
    """Seconds since the last heartbeat task ran, or None if it never ran (or Redis is down)."""
    try:
        v = redis_client().get(HEARTBEAT)
    except Exception:  # noqa: BLE001
        return None
    return None if v is None else max(0.0, time.time() - float(v))
