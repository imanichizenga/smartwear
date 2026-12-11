from __future__ import annotations

import time

from celery import shared_task

from core import settings_service

from . import metrics


@shared_task(ignore_result=True)
def heartbeat() -> None:
    """Every 30 s from beat: proves beat schedules and a worker on the `scheduled` queue runs jobs."""
    metrics.beat()


@shared_task(ignore_result=True)
def run_checks() -> dict | None:
    """Every minute: everything except the scheduler check (the API's watchdog owns that one, since this task
    can't run when beat is down) and the slower integration checks."""
    if not settings_service.get("monitoring").enabled:
        return None
    from . import checks, uptime

    cfg = settings_service.get("monitoring")
    if cfg.syntheticChecks:
        uptime.run()
    return checks.evaluate(["queue", "push", "riders", "payments", "storage", "backup", "uptime"])


@shared_task(ignore_result=True)
def run_integration_checks() -> dict | None:
    """Every 5 minutes; runs the testers when `integrationCheckMinutes` has passed since the last run."""
    cfg = settings_service.get("monitoring")
    if not cfg.enabled:
        return None
    r = settings_service.redis_client()
    if not r.set("sw:mon:integrations:lock", str(time.time()), nx=True, ex=cfg.integrationCheckMinutes * 60 - 30):
        return None
    from . import checks, integrations

    integrations.run()
    return checks.evaluate(["integration"])
