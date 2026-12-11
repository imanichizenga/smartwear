"""Sentry for the API and Celery (M10 §4), configured from Admin → Settings → Monitoring.

Initialised once per process (ASGI/WSGI start, Celery worker and beat start). Changing the DSN or sample rates
applies on the next restart (a deploy restarts every process). Personal data is scrubbed before anything leaves:
phone numbers, tokens and secrets, exact locations, addresses and message text.
"""
from __future__ import annotations

import logging
import os
import re
from typing import Any

logger = logging.getLogger("smartwear.monitoring")

_REDACT = "[scrubbed]"
# Key names (split into words: snake_case, kebab-case, camelCase) that hold personal data or credentials.
_SENSITIVE_WORDS = {
    "password", "passwd", "secret", "token", "authorization", "cookie", "session", "sid", "apikey", "dsn", "otp", "pin",
    "msisdn", "phone", "email", "lat", "latitude", "lng", "lon", "longitude", "location", "destination", "coords",
    "address", "landmark", "notes", "note", "national", "licence", "plate", "payout", "body", "text", "hash", "key",
}
_SPLIT = re.compile(r"[_\-.\s]+|(?<=[a-z0-9])(?=[A-Z])")
_PHONE = re.compile(r"(?<!\d)(\+?255|0)\d{9}(?!\d)")
_JWT = re.compile(r"eyJ[\w-]+\.[\w-]+\.[\w-]+")
_BEARER = re.compile(r"(?i)(bearer|token)\s+[\w.\-~+/=]{12,}")
_COORD = re.compile(r"-?\d{1,3}\.\d{4,}\s*,\s*-?\d{1,3}\.\d{4,}")
_EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")


def release() -> str:
    """The git SHA the image was built from (GIT_SHA build arg), so every event names the exact deploy."""
    return os.environ.get("GIT_SHA") or os.environ.get("SOURCE_VERSION") or "dev"


def scrub_text(s: str) -> str:
    s = _JWT.sub(_REDACT, s)
    s = _BEARER.sub(_REDACT, s)
    s = _PHONE.sub("[phone]", s)
    s = _COORD.sub("[location]", s)
    return _EMAIL.sub("[email]", s)


# Sentry's own structure: never blank these, only scrub patterns inside them.
_SAFE_KEYS = {"message", "formatted", "value", "type", "module", "function", "filename", "abs_path", "category", "level", "logger", "context_line"}


def _sensitive(k: Any) -> bool:
    if not isinstance(k, str) or k in _SAFE_KEYS:
        return False
    words = {w.lower() for w in _SPLIT.split(k) if w}
    return bool(words & _SENSITIVE_WORDS) or "apikey" in k.lower().replace("_", "").replace("-", "")


def _walk(v: Any, depth: int = 0) -> Any:
    if depth > 12:
        return v
    if isinstance(v, dict):
        return {k: (_REDACT if _sensitive(k) and not isinstance(v[k], (dict, list)) else _walk(v[k], depth + 1)) for k in v}
    if isinstance(v, list):
        return [_walk(x, depth + 1) for x in v]
    if isinstance(v, str):
        return scrub_text(v)
    return v


def scrub(event: dict, hint: dict | None = None) -> dict:
    """before_send: drop request bodies, cookies and headers that carry credentials; redact sensitive keys and
    patterns everywhere (frames' local variables included). The user is kept as an id only."""
    req = event.get("request") or {}
    if req:
        req.pop("cookies", None)
        req.pop("data", None)
        hdrs = req.get("headers") or {}
        for h in list(hdrs):
            if h.lower() in ("authorization", "cookie", "x-device-id", "x-forwarded-for", "x-real-ip"):
                hdrs[h] = _REDACT
        if isinstance(req.get("query_string"), str):
            req["query_string"] = scrub_text(req["query_string"])
        req.pop("env", None)
    user = event.get("user") or {}
    if user:
        event["user"] = {"id": user.get("id")} if user.get("id") else {}
    for key in ("extra", "contexts", "breadcrumbs", "exception", "logentry", "message", "tags"):
        if key in event:
            event[key] = _walk(event[key])
    return event


def init(component: str) -> bool:
    """Starts Sentry for this process when Monitoring is enabled with an API DSN. Safe to call when the database
    isn't reachable yet (it just stays off)."""
    try:
        from core import settings_service

        cfg = settings_service.get("monitoring")
    except Exception as e:  # noqa: BLE001
        logger.info("Sentry not started (%s): settings unavailable: %s", component, e)
        return False
    if not cfg.enabled or not cfg.apiDsn:
        return False
    import sentry_sdk

    sentry_sdk.init(
        dsn=cfg.apiDsn,
        environment=cfg.environment,
        release=f"smartwear-api@{release()}",
        sample_rate=cfg.errorSampleRate,
        traces_sample_rate=cfg.tracesSampleRate,
        before_send=scrub,
        before_breadcrumb=lambda crumb, hint: _walk(crumb),
        server_name=component,
    )
    sentry_sdk.set_tag("component", component)
    logger.info("Sentry started for %s (%s, %s)", component, cfg.environment, release())
    return True
