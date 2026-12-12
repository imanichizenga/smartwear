"""Maps §6 — branded static maps (Maps Static API, or the simulation's PNG) for delivery pushes and the admin order
list. Links are signed and expire; every fetch goes through our proxy (`/v1/maps/static`), so the server key and the
URL signing secret never leave the server and no Google image is stored."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import time
from typing import Any

from django.conf import settings as dj

from core import settings_service

DELIVERY_ACTIVE_LEGS = ("ACCEPTED", "STARTED", "AT_STORE", "PICKED_UP", "EN_ROUTE", "ARRIVED")


def _sig(s: str, exp: int) -> str:
    return hmac.new(dj.SECRET_KEY.encode(), f"staticmap|{s}|{exp}".encode(), hashlib.sha256).hexdigest()[:32]


def encode(spec: dict[str, Any]) -> str:
    return base64.urlsafe_b64encode(json.dumps(spec, separators=(",", ":")).encode()).decode().rstrip("=")


def decode(s: str) -> dict[str, Any]:
    return json.loads(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)))


def signed_url(spec: dict[str, Any], *, ttl: int = 7 * 86400) -> str:
    """Absolute link to the proxy (push images are fetched by Firebase / the phone, so it must be public)."""
    exp = int(time.time()) + ttl
    s = encode(spec)
    return f"{(dj.PUBLIC_API_URL or '').rstrip('/')}/v1/maps/static?s={s}&exp={exp}&t={_sig(s, exp)}"


def verify(s: str, exp: int, t: str) -> dict[str, Any] | None:
    if exp < time.time() or not hmac.compare_digest(t, _sig(s, exp)):
        return None
    try:
        spec = decode(s)
    except ValueError:
        return None
    return spec if isinstance(spec, dict) else None


def order_spec(order, *, dark: bool = False, w: int = 600, h: int = 300) -> dict[str, Any] | None:
    """Store (gold), the drop-off (black), the rider (blue) while on the job, and the live route when there is one."""
    markers: list[dict[str, Any]] = []
    if order.store_id and order.store.location:
        markers.append({"kind": "store", "lat": order.store.location.y, "lng": order.store.location.x})
    if order.destination is not None:
        markers.append({"kind": "client", "lat": order.destination.y, "lng": order.destination.x})
    if not markers:
        return None
    job = getattr(order, "delivery", None)
    route = ""
    if job is not None and job.status in DELIVERY_ACTIVE_LEGS:
        route = job.route_polyline or ""
        loc = job.rider.last_location if job.rider_id else None
        if loc is not None:
            markers.append({"kind": "rider", "lat": loc.y, "lng": loc.x})
    return {"w": w, "h": h, "dark": dark, "markers": markers, "route": route}


def order_map_url(order, **kw) -> str | None:
    if not settings_service.get("maps.google").staticMaps:
        return None
    spec = order_spec(order, **kw)
    return signed_url(spec) if spec else None
