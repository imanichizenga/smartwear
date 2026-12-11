"""Scheduled integration checks (M10 §4): the same testers as Settings → Test connection, minus the ones with side
effects (no test SMS, no test push, no S3 write, no maps provider switch). Results are cached in Redis for the
System health page and the `integration` alerts."""
from __future__ import annotations

import json
import logging

from django.utils import timezone

from core import settings_service

logger = logging.getLogger("smartwear.monitoring")
KEY = "sw:mon:integrations"


def _beem() -> tuple[bool, str]:
    from core.integrations.beem import BeemClient

    c = BeemClient(settings_service.get("sms.beem"))
    if not c.configured:
        return True, "Not configured"
    bal = c.balance()
    return (bal > 0, f"{bal:,.0f} SMS credits" if bal > 0 else "SMS balance is zero: OTP codes can't be sent. Top up Beem.")


def _snippe() -> tuple[bool, str]:
    from core.integrations.testers import test_payments

    r = test_payments({})
    failed = [c for c in r["checks"] if not c.get("ok") and not c.get("optional")]
    return (not failed, failed[0]["message"] if failed else "Balance check OK")


def _s3() -> tuple[bool, str]:
    from media import storage

    if not storage.configured():
        return True, "Not configured (local storage)"
    cfg = settings_service.get("storage.s3")
    storage.client().head_bucket(Bucket=cfg.bucket)
    return True, "Bucket reachable"


def _maps() -> tuple[bool, str]:
    cfg = settings_service.get("maps.google")
    if cfg.provider != "google" or not cfg.serverApiKey:
        return True, "Simulation"
    from core.integrations import google_maps

    google_maps.geocode_text("Kariakoo, Dar es Salaam")
    return True, "Geocoding OK"


def _push() -> tuple[bool, str]:
    from notifications import push

    cfg = settings_service.get("push")
    if not cfg.fcmServiceAccountJson:
        return True, "Not configured"
    return push.check_fcm(cfg.fcmServiceAccountJson)  # validate_only: nothing is delivered


CHECKS = {"beem": ("SMS (Beem)", _beem), "snippe": ("Payments (Snippe)", _snippe), "s3": ("Storage (S3)", _s3), "maps": ("Maps (Google)", _maps), "push": ("Push (Firebase)", _push)}


def run() -> dict:
    out = {}
    for name, (title, fn) in CHECKS.items():
        try:
            ok, msg = fn()
        except Exception as e:  # noqa: BLE001
            ok, msg = False, getattr(e, "message", None) or str(e)[:300]
        out[name] = {"title": title, "ok": ok, "message": msg, "checkedAt": timezone.now().isoformat()}
    try:
        settings_service.redis_client().set(KEY, json.dumps(out), ex=86400)
    except Exception:  # noqa: BLE001
        logger.warning("Could not store integration results")
    return out


def last_results() -> dict:
    try:
        v = settings_service.redis_client().get(KEY)
        return json.loads(v) if v else {}
    except Exception:  # noqa: BLE001
        return {}
