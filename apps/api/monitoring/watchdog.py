"""The scheduler watchdog (M10 §4) runs inside the API, not in Celery: when beat or the workers die, nothing in
Celery can raise the alarm. One thread per API process wakes every 60 s; a Redis lock makes only one of them
evaluate per minute across all API containers."""
from __future__ import annotations

import logging
import os
import sys
import threading
import time

logger = logging.getLogger("smartwear.monitoring")
_started = False


def _tick() -> None:
    from django.db import close_old_connections

    from core import settings_service

    from . import checks

    close_old_connections()
    try:
        if not settings_service.get("monitoring").enabled:
            return
        if not settings_service.redis_client().set("sw:mon:watchdog", os.getpid(), nx=True, ex=55):
            return
        checks.evaluate(["scheduler"])
    except Exception:  # noqa: BLE001
        logger.exception("Scheduler watchdog tick failed")
    finally:
        close_old_connections()


def _loop() -> None:
    time.sleep(90)  # let beat start alongside a fresh deploy before judging it
    while True:
        _tick()
        time.sleep(60)


def start() -> None:
    global _started
    from django.conf import settings

    if _started or getattr(settings, "SETTINGS_PUBSUB_DISABLED", False) or "pytest" in sys.modules:
        return
    _started = True
    threading.Thread(target=_loop, name="scheduler-watchdog", daemon=True).start()
