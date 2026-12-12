"""Operational checks (M10 §4). Each check returns the problems it sees *now*; `evaluate` turns them into Alert rows:
new problem → open + notify, still there → seen again (reminder every repeatHours), gone → resolved + notify.

Checks never raise: a failing check becomes its own alert rather than hiding the others.
"""
from __future__ import annotations

import logging
import shutil
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import timedelta

from django.db import connection, transaction
from django.db.models import Q
from django.utils import timezone

from core import settings_service

from . import metrics
from .models import Alert

logger = logging.getLogger("smartwear.monitoring")

QUEUES = ["scheduled", "media", "notifications", "dispatch", "sms", "celery"]
ACTIVE_JOB = ("STARTED", "AT_STORE", "PICKED_UP", "EN_ROUTE", "ARRIVED")


@dataclass
class Problem:
    key: str
    kind: str
    severity: str
    title: str
    detail: str = ""
    data: dict = field(default_factory=dict)


def _t():
    return settings_service.get("monitoring").thresholds


# ------------------------------------------------------------------ checks


def check_scheduler() -> list[Problem]:
    age = metrics.heartbeat_age()
    limit = _t().beatStaleSeconds
    if age is not None and age <= limit:
        return []
    backlog = queue_depths().get("scheduled", 0)
    if age is None:
        detail = "The scheduled-jobs heartbeat has never run. Start Celery beat and a worker."
    elif backlog > _t().queueBacklog:
        detail = f"No heartbeat for {int(age // 60)} min and {backlog} jobs are waiting: the workers are stuck or too few."
    else:
        detail = f"No heartbeat for {int(age // 60)} min. Celery beat (or every worker) has stopped: timed jobs such as dispatch timeouts, payment reconciliation and pushes are not running."
    return [Problem("scheduler", "scheduler", "critical", "Scheduled jobs stopped", detail, {"ageSeconds": age, "scheduledBacklog": backlog})]


def queue_depths() -> dict[str, int]:
    try:
        r = settings_service.redis_client()
        p = r.pipeline()
        for q in QUEUES:
            p.llen(q)
        return dict(zip(QUEUES, [int(x or 0) for x in p.execute()], strict=True))
    except Exception:  # noqa: BLE001
        return {}


def check_queues() -> list[Problem]:
    limit = _t().queueBacklog
    return [
        Problem(f"queue:{q}", "queue", "warning", f"{n} jobs waiting in the {q} queue", f"More than {limit} jobs are waiting. Add workers or look for a job that keeps failing.", {"queue": q, "depth": n})
        for q, n in queue_depths().items()
        if n > limit
    ]


def check_fcm() -> list[Problem]:
    sent, failed = metrics.total("fcm.sent", 15), metrics.total("fcm.failed", 15)
    t = _t()
    if failed >= t.fcmMinFailures and sent and failed / sent >= t.fcmFailureRate:
        return [Problem("fcm_failures", "push", "warning", f"{failed} of {sent} pushes failed in 15 min", "Firebase is rejecting many pushes. Check Settings → Push (service account) and the Firebase console.", {"sent": sent, "failed": failed})]
    return []


def check_rider_location() -> list[Problem]:
    from delivery.models import DeliveryJob

    mins = _t().riderSilentMinutes
    cutoff = timezone.now() - timedelta(minutes=mins)
    jobs = (
        DeliveryJob.objects.filter(status__in=ACTIVE_JOB, rider__isnull=False)
        .filter(Q(rider__last_seen_at__lt=cutoff) | Q(rider__last_seen_at__isnull=True))
        .select_related("rider__user", "order")
        .order_by("rider__last_seen_at")
    )
    rows = [{"jobId": str(j.id), "orderNumber": j.order.number, "riderId": str(j.rider_id), "rider": j.rider.user.name, "lastSeenAt": j.rider.last_seen_at.isoformat() if j.rider.last_seen_at else None} for j in jobs[:20]]
    if not rows:
        return []
    names = ", ".join(f"{r['rider']} ({r['orderNumber']})" for r in rows[:3])
    return [Problem("riders_silent", "riders", "warning", f"{len(rows)} rider{'s' if len(rows) > 1 else ''} on a delivery sent no location for {mins}+ min", f"{names}{' …' if len(rows) > 3 else ''}. Their phone may be off, offline, or location was switched off.", {"jobs": rows})]


def check_payments() -> list[Problem]:
    n = metrics.total("payments.reconcile_failed", 60)
    if n >= _t().paymentReconcileFailuresPerHour:
        return [Problem("payment_reconcile", "payments", "critical", f"{n} payment checks failed in the last hour", "Snippe status checks are failing: paid orders may stay 'awaiting payment'. Check Settings → Payments and Snippe's status page.", {"failures": n})]
    return []


def storage_usage() -> dict:
    out: dict = {}
    try:
        with connection.cursor() as c:
            c.execute("SELECT pg_database_size(current_database())")
            out["dbBytes"] = int(c.fetchone()[0])
    except Exception:  # noqa: BLE001
        out["dbBytes"] = None
    try:
        du = shutil.disk_usage("/")
        out["diskPercent"] = round(du.used / du.total * 100, 1)
    except Exception:  # noqa: BLE001
        out["diskPercent"] = None
    return out


def check_storage() -> list[Problem]:
    t, u, out = _t(), storage_usage(), []
    if u.get("dbBytes") is not None and u["dbBytes"] > t.dbSizeGb * 1024**3:
        out.append(Problem("db_size", "storage", "warning", f"Database is {u['dbBytes'] / 1024**3:.1f} GB", f"Over the {t.dbSizeGb:g} GB threshold. Plan more storage (RDS) or prune old data.", u))
    if u.get("diskPercent") is not None and u["diskPercent"] > t.diskPercent:
        out.append(Problem("disk", "storage", "critical", f"Server disk {u['diskPercent']:.0f}% full", f"Over {t.diskPercent}%. Free space (logs, temp media) before uploads and the database fail.", u))
    return out


def check_backup() -> list[Problem]:
    from datetime import datetime

    cfg = settings_service.get("monitoring")
    if not cfg.lastBackupAt:
        return []  # not reported yet: System health shows "unknown" (backups come with the AWS setup, §3)
    try:
        at = datetime.fromisoformat(cfg.lastBackupAt.replace("Z", "+00:00"))
    except ValueError:
        return []
    age_h = (timezone.now() - at).total_seconds() / 3600
    if age_h > cfg.backupMaxAgeHours:
        return [Problem("backup", "backup", "critical", f"Last database backup was {age_h:.0f} hours ago", f"Backups should run daily (alert after {cfg.backupMaxAgeHours} h). Check the backup job.", {"lastBackupAt": cfg.lastBackupAt})]
    return []


def check_integrations() -> list[Problem]:
    """From the last scheduled integration run (tasks.run_integration_checks), so this stays cheap."""
    from . import integrations

    return [
        Problem(f"integration:{name}", "integration", "critical" if name in ("snippe", "beem", "s3") else "warning", f"{r['title']} is failing", r["message"], {"checkedAt": r["checkedAt"]})
        for name, r in integrations.last_results().items()
        if not r["ok"]
    ]


def check_maps() -> list[Problem]:
    """Maps §7: an open circuit breaker (customers are on the simulation provider for that API), and usage spikes."""
    from datetime import date

    from core.integrations import google_maps as gm

    if not gm.configured():
        return []
    out = [
        Problem(f"maps_breaker:{api}", "maps", "critical", f"{gm.API_NAMES.get(api, api)} is failing — paused", "Repeated timeouts or server errors from Google. Customers get estimated routes and the offline search for now; it retries every minute.")
        for api in gm.open_breakers()
    ]
    t = _t()
    days = [(date.today() - timedelta(days=i)).isoformat() for i in range(1, 8)]
    history = [gm.day_stats(d) for d in days]
    for api in gm.TIMEOUTS:
        hour = metrics.total(f"maps_calls:{api}", 60)
        avg = sum(h.get(api, {}).get("calls", 0) for h in history) / (7 * 24)
        if hour >= t.mapsSpikeMinCalls and hour >= t.mapsSpikeFactor * max(avg, 1):
            out.append(Problem(f"maps_spike:{api}", "maps", "warning", f"{gm.API_NAMES.get(api, api)}: {hour} calls in the last hour", f"About {hour / max(avg, 1):.0f}× the usual hourly volume ({avg:.0f}). A loop in the code or abuse can run up the Google bill — check Live Operations and the API logs.", {"hour": hour, "avg": round(avg, 1)}))
    return out


def check_uptime() -> list[Problem]:
    from . import uptime

    return [Problem(f"uptime:{name}", "uptime", "critical", f"{r['title']} is down", r["message"], {"url": r["url"]}) for name, r in uptime.last_results().items() if not r["ok"]]


CHECKS: dict[str, Callable[[], list[Problem]]] = {
    "scheduler": check_scheduler,
    "queue": check_queues,
    "push": check_fcm,
    "riders": check_rider_location,
    "payments": check_payments,
    "storage": check_storage,
    "backup": check_backup,
    "integration": check_integrations,
    "uptime": check_uptime,
    "maps": check_maps,
}


# ------------------------------------------------------------------ alerts


def evaluate(kinds: list[str] | None = None, *, notify: bool = True) -> dict:
    """Runs the checks for `kinds` (all by default) and reconciles their alerts."""
    from . import notify as notifier

    kinds = kinds or list(CHECKS)
    problems: list[Problem] = []
    for kind in kinds:
        try:
            problems += CHECKS[kind]()
        except Exception as e:  # noqa: BLE001 — a broken check is itself worth knowing about
            logger.exception("Check %s failed", kind)
            problems.append(Problem(f"check:{kind}", kind, "warning", f"The {kind} check could not run", str(e)[:300]))
    now = timezone.now()
    cfg = settings_service.get("monitoring")
    to_notify: list[tuple[Alert, str]] = []
    seen_keys = {p.key for p in problems}
    with transaction.atomic():
        open_rows = {a.key: a for a in Alert.objects.select_for_update().filter(status="open", kind__in=kinds)}
        # A failing check also owns the "check:<kind>" key so it resolves once the check runs again.
        open_rows.update({a.key: a for a in Alert.objects.select_for_update().filter(status="open", key__in=[f"check:{k}" for k in kinds])})
        for p in problems:
            a = open_rows.get(p.key)
            if a is None:
                a = Alert.objects.create(key=p.key, kind=p.kind, severity=p.severity, title=p.title[:200], detail=p.detail, data=p.data)
                to_notify.append((a, "opened"))
            else:
                a.title, a.detail, a.data, a.severity = p.title[:200], p.detail, p.data, p.severity
                a.last_seen_at, a.occurrences = now, a.occurrences + 1
                a.save(update_fields=["title", "detail", "data", "severity", "last_seen_at", "occurrences"])
                if a.notified_at and now - a.notified_at > timedelta(hours=cfg.repeatHours) and not a.acknowledged_at:
                    to_notify.append((a, "reminder"))
        for key, a in open_rows.items():
            if key not in seen_keys:
                a.status, a.resolved_at = "resolved", now
                a.save(update_fields=["status", "resolved_at"])
                to_notify.append((a, "resolved"))
    if notify:
        for a, event in to_notify:
            notifier.alert(a, event)
            if event != "resolved":
                Alert.objects.filter(id=a.id).update(notified_at=timezone.now())
    return {"problems": len(problems), "opened": sum(1 for _, e in to_notify if e == "opened"), "resolved": sum(1 for _, e in to_notify if e == "resolved")}
