from __future__ import annotations

from django.db import connection
from django.utils import timezone
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import AdminPerm
from core import settings_service
from core.audit import audit
from core.exceptions import ApiError
from core.pagination import keyset, page, page_params

from . import checks, integrations, metrics, uptime
from .models import Alert
from .sentry import release


class ReadyzView(APIView):
    """Load balancer / external monitor: the database and Redis answer. 200 or 503, plus the deployed release."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request):
        state = {}
        try:
            with connection.cursor() as c:
                c.execute("SELECT 1")
            state["database"] = True
        except Exception:  # noqa: BLE001
            state["database"] = False
        try:
            state["redis"] = bool(settings_service.redis_client().ping())
        except Exception:  # noqa: BLE001
            state["redis"] = False
        state["migrations"] = state["database"] and _migrations_applied()
        ok = all(state.values())
        return Response({"ok": ok, "checks": state, "release": release()}, status=200 if ok else 503)


_MIGRATED = {"ok": False}


def _migrations_applied() -> bool:
    """No unapplied migrations (M10 §3): a release whose migrations didn't run is not ready. Once true it stays
    true for the life of the process (migrations only ever run before the new code starts)."""
    if _MIGRATED["ok"]:
        return True
    try:
        from django.db import connection as conn
        from django.db.migrations.executor import MigrationExecutor

        executor = MigrationExecutor(conn)
        _MIGRATED["ok"] = not executor.migration_plan(executor.loader.graph.leaf_nodes())
    except Exception:  # noqa: BLE001
        return False
    return _MIGRATED["ok"]


class SchedulerHealthView(APIView):
    """External monitor: 503 when the Celery heartbeat is older than the threshold (timed jobs have stopped)."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request):
        age = metrics.heartbeat_age()
        limit = settings_service.get("monitoring").thresholds.beatStaleSeconds
        ok = age is not None and age <= limit
        return Response({"ok": ok, "heartbeatAgeSeconds": None if age is None else round(age)}, status=200 if ok else 503)


def alert_out(a: Alert) -> dict:
    return {
        "id": a.id, "key": a.key, "kind": a.kind, "severity": a.severity, "title": a.title, "detail": a.detail, "data": a.data,
        "status": a.status, "openedAt": a.opened_at.isoformat(), "lastSeenAt": a.last_seen_at.isoformat(),
        "resolvedAt": a.resolved_at.isoformat() if a.resolved_at else None, "occurrences": a.occurrences,
        "notifiedAt": a.notified_at.isoformat() if a.notified_at else None,
        "acknowledgedAt": a.acknowledged_at.isoformat() if a.acknowledged_at else None,
        "acknowledgedBy": a.acknowledged_by.name if a.acknowledged_by else None,
    }


def _backup_detail(at: str) -> str:
    from datetime import datetime

    if not at:
        return "Not reported yet (set up with the AWS deployment)"
    try:
        hours = (timezone.now() - datetime.fromisoformat(at.replace("Z", "+00:00"))).total_seconds() / 3600
    except ValueError:
        return "Unreadable backup time"
    return f"Last backup {int(hours * 60)} min ago" if hours < 1 else f"Last backup {hours:.0f} h ago"


def _state(ok: bool | None, warn: bool = False) -> str:
    return "unknown" if ok is None else ("ok" if ok else ("warning" if warn else "down"))


class SystemHealthView(APIView):
    """Admin → System health: live component state (computed now) plus open alerts."""

    permission_classes = [AdminPerm("system.view")]

    def get(self, request):
        cfg = settings_service.get("monitoring")
        t = cfg.thresholds
        db_ok = redis_ok = True
        try:
            with connection.cursor() as c:
                c.execute("SELECT 1")
        except Exception:  # noqa: BLE001
            db_ok = False
        try:
            settings_service.redis_client().ping()
        except Exception:  # noqa: BLE001
            redis_ok = False
        age = metrics.heartbeat_age()
        queues = checks.queue_depths()
        usage = checks.storage_usage()
        sent, failed = metrics.total("fcm.sent", 60), metrics.total("fcm.failed", 60)
        components = [
            {"key": "database", "title": "Database", "state": _state(db_ok), "detail": f"{usage['dbBytes'] / 1024**3:.2f} GB" if usage.get("dbBytes") else ""},
            {"key": "redis", "title": "Redis (cache, queues, live updates)", "state": _state(redis_ok), "detail": ""},
            {"key": "scheduler", "title": "Scheduled jobs (Celery beat + workers)", "state": _state(None if age is None else age <= t.beatStaleSeconds), "detail": "Never ran" if age is None else f"Last heartbeat {int(age)} s ago"},
            {"key": "queues", "title": "Job queues", "state": _state(None if not queues else all(n <= t.queueBacklog for n in queues.values()), warn=True), "detail": ", ".join(f"{q} {n}" for q, n in queues.items())},
            {"key": "disk", "title": "Server disk", "state": _state(None if usage.get("diskPercent") is None else usage["diskPercent"] <= t.diskPercent, warn=True), "detail": f"{usage['diskPercent']:.0f}% used" if usage.get("diskPercent") is not None else ""},
            {"key": "push", "title": "Push delivery (last hour)", "state": _state(None if not sent else failed / sent < t.fcmFailureRate, warn=True), "detail": f"{sent - failed} of {sent} delivered" if sent else "No pushes in the last hour"},
            {"key": "backup", "title": "Database backups", "state": _state(None if not cfg.lastBackupAt else not checks.check_backup()), "detail": _backup_detail(cfg.lastBackupAt)},
        ]
        return Response({
            "enabled": cfg.enabled,
            "environment": cfg.environment,
            "release": release(),
            "checkedAt": timezone.now().isoformat(),
            "components": components,
            "uptime": list(uptime.last_results().values()),
            "integrations": [{"key": k, **v} for k, v in integrations.last_results().items()],
            "errorTracking": {
                "api": bool(cfg.apiDsn), **{k: bool(v) for k, v in cfg.clientDsns.model_dump().items()},
            },
            "notify": {"emails": len(cfg.alertEmails), "phones": len(cfg.alertPhones), "smtp": bool(cfg.smtpHost and cfg.smtpFrom)},
            "openAlerts": [alert_out(a) for a in Alert.objects.filter(status="open").select_related("acknowledged_by").order_by("-opened_at")[:50]],
            "counts": {"open": Alert.objects.filter(status="open").count(), "critical": Alert.objects.filter(status="open", severity="critical").count()},
        })


class AlertListView(APIView):
    permission_classes = [AdminPerm("system.view")]

    def get(self, request):
        qs = Alert.objects.select_related("acknowledged_by")
        status = request.query_params.get("status")
        if status in ("open", "resolved"):
            qs = qs.filter(status=status)
        kind = request.query_params.get("kind")
        if kind:
            qs = qs.filter(kind=kind)
        cursor, limit = page_params(request, default=30)
        rows, nxt = keyset(qs, ["-opened_at", "-id"], cursor, limit)
        return Response(page(rows, nxt, alert_out))


class AlertAcknowledgeView(APIView):
    """'I'm on it': stops the reminders for this alert (it still resolves by itself when the check passes)."""

    permission_classes = [AdminPerm("system.view")]

    def post(self, request, aid: int):
        a = Alert.objects.filter(id=aid, status="open").first()
        if a is None:
            raise ApiError.not_found("Open alert")
        a.acknowledged_at, a.acknowledged_by = timezone.now(), request.user.admin
        a.save(update_fields=["acknowledged_at", "acknowledged_by"])
        audit("monitoring.alert.acknowledge", "Alert", a.id, request=request, meta={"key": a.key})
        return Response(alert_out(a))


class RunChecksView(APIView):
    """'Check now': runs every check (integrations included) and reconciles the alerts without waiting for beat."""

    permission_classes = [AdminPerm("settings.manage")]

    def post(self, request):
        if settings_service.get("monitoring").syntheticChecks:
            uptime.run()
        integrations.run()
        result = checks.evaluate(notify=settings_service.get("monitoring").enabled)
        audit("monitoring.checks.run", "System", "", request=request, meta=result)
        return Response(result)
