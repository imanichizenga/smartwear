"""M10 §4: error-tracking scrubbing, operational checks → alerts (open, remind, resolve), System health endpoints."""
from datetime import timedelta

import pytest
from django.contrib.gis.geos import Point
from django.utils import timezone

from conftest import admin_client, make_admin
from core import settings_service
from delivery.models import DeliveryJob
from delivery.tests.test_payouts import order_factory, rider, store  # noqa: F401 - fixtures
from monitoring import checks, metrics, notify
from monitoring.models import Alert
from monitoring.sentry import scrub

pytestmark = pytest.mark.django_db


@pytest.fixture
def sent(monkeypatch):
    """Captures notifications instead of sending email/SMS."""
    out: list[tuple[str, str]] = []
    monkeypatch.setattr(notify, "alert", lambda a, event: out.append((a.key, event)) or {})
    return out


@pytest.fixture
def enabled():
    settings_service.update("monitoring", {"enabled": True})


# ------------------------------------------------------------------ Sentry scrubbing


def test_scrub_removes_credentials_phones_locations_and_bodies():
    event = {
        "request": {
            "url": "https://api.example/v1/orders",
            "headers": {"Authorization": "Bearer abc.def.ghi", "Cookie": "sid=1", "User-Agent": "okhttp"},
            "cookies": {"sid": "1"},
            "data": {"phone": "+255712345678", "pin": "1234"},
            "query_string": "phone=0712345678&page=2",
        },
        "user": {"id": "u1", "email": "a@b.co", "ip_address": "1.2.3.4"},
        "extra": {"order": {"number": "RJ-1001", "contactPhone": "+255712345678", "dropoff": {"lat": -6.7712, "lng": 39.2401}, "shipping": 3000}},
        "exception": {"values": [{"type": "ValueError", "value": "bad number 0712345678 near -6.771234, 39.240112", "stacktrace": {"frames": [{"function": "place", "vars": {"token": "eyJa.eyJb.sig", "qty": 2}}]}}]},
        "breadcrumbs": {"values": [{"category": "http", "message": "POST /v1/auth/otp/verify", "data": {"msisdn": "255712345678"}}]},
    }
    e = scrub(event)
    req = e["request"]
    assert "data" not in req and "cookies" not in req
    assert req["headers"]["Authorization"] == "[scrubbed]" and req["headers"]["User-Agent"] == "okhttp"
    assert "0712345678" not in req["query_string"] and "page=2" in req["query_string"]
    assert e["user"] == {"id": "u1"}
    order = e["extra"]["order"]
    assert order["contactPhone"] == "[scrubbed]" and order["dropoff"] == {"lat": "[scrubbed]", "lng": "[scrubbed]"}
    assert order["number"] == "RJ-1001" and order["shipping"] == 3000, "ordinary fields survive"
    exc = e["exception"]["values"][0]
    assert exc["value"] == "bad number [phone] near [location]" and exc["type"] == "ValueError"
    assert exc["stacktrace"]["frames"][0]["vars"] == {"token": "[scrubbed]", "qty": 2}
    crumb = e["breadcrumbs"]["values"][0]
    assert crumb["message"] == "POST /v1/auth/otp/verify" and crumb["data"]["msisdn"] == "[scrubbed]"


def test_public_config_exposes_client_dsns_only():
    settings_service.update("monitoring", {"enabled": True, "apiDsn": "https://k@o1.ingest.sentry.io/1", "clientDsns": {"rider": "https://r@o1.ingest.sentry.io/2"}, "smtpPassword": "pw", "alertEmails": ["ops@example.com"]})
    m = settings_service.public_config()["monitoring"]
    assert m["clientDsns"]["rider"].endswith("/2") and m["enabled"] is True
    assert "apiDsn" not in m and "smtpPassword" not in m and "alertEmails" not in m


# ------------------------------------------------------------------ alerts lifecycle


def test_scheduler_alert_opens_reminds_and_resolves(sent, enabled):
    r = checks.evaluate(["scheduler"])
    assert r["opened"] == 1
    a = Alert.objects.get(key="scheduler", status="open")
    assert a.severity == "critical" and "never run" in a.detail
    assert sent == [("scheduler", "opened")]

    # Still down: no second notification until repeatHours has passed.
    checks.evaluate(["scheduler"])
    a.refresh_from_db()
    assert a.occurrences == 2 and len(sent) == 1
    Alert.objects.filter(id=a.id).update(notified_at=timezone.now() - timedelta(hours=7))
    checks.evaluate(["scheduler"])
    assert sent[-1] == ("scheduler", "reminder")

    # The heartbeat runs again → resolved, and the owner hears that too.
    metrics.beat()
    r = checks.evaluate(["scheduler"])
    assert r["resolved"] == 1 and sent[-1] == ("scheduler", "resolved")
    a.refresh_from_db()
    assert a.status == "resolved" and a.resolved_at
    # A new outage opens a new row (history keeps the old one).
    settings_service.redis_client().delete(metrics.HEARTBEAT)
    checks.evaluate(["scheduler"])
    assert Alert.objects.filter(key="scheduler").count() == 2


def test_acknowledged_alerts_stop_reminding(sent, enabled):
    checks.evaluate(["scheduler"])
    Alert.objects.filter(key="scheduler").update(acknowledged_at=timezone.now(), notified_at=timezone.now() - timedelta(hours=9))
    checks.evaluate(["scheduler"])
    assert sent == [("scheduler", "opened")]


def test_fcm_failure_spike(sent, enabled):
    metrics.incr("fcm.sent", 100)
    metrics.incr("fcm.failed", 10)
    assert checks.check_fcm() == []
    metrics.incr("fcm.failed", 20)
    (p,) = checks.check_fcm()
    assert p.key == "fcm_failures" and p.data == {"sent": 100, "failed": 30}


def test_queue_backlog_and_payment_failures(enabled):
    r = settings_service.redis_client()
    r.rpush("media", *["x"] * 201)
    assert [p.key for p in checks.check_queues()] == ["queue:media"]
    for _ in range(5):
        metrics.incr("payments.reconcile_failed")
    (p,) = checks.check_payments()
    assert p.severity == "critical" and p.data["failures"] == 5


def test_rider_on_a_job_without_location(rider, store, order_factory, enabled):  # noqa: F811
    from delivery.models import Rider

    job = DeliveryJob.objects.create(order=order_factory(), rider=rider, status="EN_ROUTE", store=store, pickup=Point(39.28, -6.75, srid=4326), dropoff=Point(39.24, -6.77, srid=4326))
    Rider.objects.filter(id=rider.id).update(last_seen_at=timezone.now())
    assert checks.check_rider_location() == []
    Rider.objects.filter(id=rider.id).update(last_seen_at=timezone.now() - timedelta(minutes=3))
    (p,) = checks.check_rider_location()
    assert p.data["jobs"][0]["jobId"] == str(job.id) and p.data["jobs"][0]["orderNumber"] == job.order.number
    DeliveryJob.objects.filter(id=job.id).update(status="COMPLETED")
    assert checks.check_rider_location() == []


def test_a_crashing_check_becomes_its_own_alert(sent, enabled, monkeypatch):
    def boom():
        raise RuntimeError("redis exploded")

    monkeypatch.setitem(checks.CHECKS, "queue", boom)
    checks.evaluate(["queue"])
    a = Alert.objects.get(status="open")
    assert a.key == "check:queue" and "redis exploded" in a.detail
    monkeypatch.setitem(checks.CHECKS, "queue", lambda: [])
    checks.evaluate(["queue"])
    assert not Alert.objects.filter(status="open").exists()


def test_tasks_do_nothing_while_monitoring_is_off(sent):
    from monitoring import tasks

    assert tasks.run_checks() is None and tasks.run_integration_checks() is None
    tasks.heartbeat()
    assert metrics.heartbeat_age() is not None and metrics.heartbeat_age() < 5


def test_notify_email_and_sms_report_missing_setup():
    assert notify.email("s", "b") == (False, "No alert emails set")
    settings_service.update("monitoring", {"alertEmails": ["ops@example.com"]})
    assert notify.email("s", "b")[1].startswith("SMTP is not configured")
    assert notify.sms("x") == (False, "No alert phones set")


# ------------------------------------------------------------------ endpoints


def test_readyz_and_scheduler_health(api):
    r = api.get("/readyz")
    assert r.status_code == 200 and r.json()["checks"] == {"database": True, "redis": True, "migrations": True} and r.json()["release"]
    assert api.get("/readyz/scheduler").status_code == 503
    metrics.beat()
    assert api.get("/readyz/scheduler").json()["ok"] is True


def test_system_health_page(super_client, sent, enabled):
    checks.evaluate(["scheduler"])
    d = super_client.get("/v1/admin/system").json()
    assert d["enabled"] is True and d["counts"] == {"open": 1, "critical": 1}
    comp = {c["key"]: c for c in d["components"]}
    assert comp["database"]["state"] == "ok" and comp["scheduler"]["state"] == "unknown"
    assert d["errorTracking"] == {"api": False, "web": False, "admin": False, "mobile": False, "rider": False}
    aid = d["openAlerts"][0]["id"]
    a = super_client.post(f"/v1/admin/system/alerts/{aid}/acknowledge").json()
    assert a["acknowledgedBy"] == "Owner"
    hist = super_client.get("/v1/admin/system/alerts?status=open").json()
    assert [x["id"] for x in hist["items"]] == [aid]


def test_system_health_needs_permission(db):
    support = admin_client(make_admin("SUPPORT"))
    assert support.get("/v1/admin/system").status_code == 403
    manager = admin_client(make_admin("MANAGER"))
    assert manager.get("/v1/admin/system").status_code == 200
