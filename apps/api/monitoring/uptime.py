"""Synthetic uptime checks from the API's own network (M10 §4): web home, API /readyz, the WebSocket handshake and
the admin sign-in page. They catch a broken deploy or a dead component behind the load balancer. A full outage of
the API host is caught by the external monitor (docs/MONITORING.md), since these can't run when the host is down."""
from __future__ import annotations

import json
import time
from urllib.parse import urlparse

import httpx
from django.utils import timezone

from core import settings_service

KEY = "sw:mon:uptime"


def targets() -> list[tuple[str, str, str]]:
    b = settings_service.get("branding")
    api = (settings_service.get("payments").publicApiBaseUrl or "").rstrip("/")
    web, admin = (b.publicWebUrl or "").rstrip("/"), (b.adminUrl or "").rstrip("/")
    out = []
    if web:
        out.append(("web", "Shop website", web + "/"))
    if api:
        out.append(("api", "API", api + "/readyz"))
        out.append(("ws", "Live updates (WebSocket)", api.replace("https://", "wss://").replace("http://", "ws://") + "/realtime/"))
    if admin:
        out.append(("admin", "Admin sign-in", admin + "/login"))
    return out


def _http(url: str) -> tuple[bool, str, int]:
    t = time.monotonic()
    r = httpx.get(url, timeout=10, follow_redirects=True, headers={"User-Agent": "smartwear-uptime/1"})
    ms = int((time.monotonic() - t) * 1000)
    return r.status_code < 400, f"HTTP {r.status_code} in {ms} ms", ms


def _ws(url: str) -> tuple[bool, str, int]:
    from websockets.exceptions import InvalidStatus
    from websockets.sync.client import connect

    u = urlparse(url)
    origin = f"{'https' if u.scheme == 'wss' else 'http'}://{u.netloc}"
    t = time.monotonic()
    try:
        with connect(url, open_timeout=10, close_timeout=2, origin=origin, user_agent_header="smartwear-uptime/1"):
            pass  # the handshake (HTTP 101) is what we test; unauthenticated sockets are closed by the server
    except InvalidStatus as e:
        return False, f"Handshake refused: HTTP {e.response.status_code}", 0
    ms = int((time.monotonic() - t) * 1000)
    return True, f"Handshake OK in {ms} ms", ms


def run() -> dict:
    out = {}
    for name, title, url in targets():
        try:
            ok, msg, ms = (_ws if name == "ws" else _http)(url)
        except Exception as e:  # noqa: BLE001
            ok, msg, ms = False, f"Unreachable: {str(e)[:200] or type(e).__name__}", 0
        out[name] = {"title": title, "url": url, "ok": ok, "message": msg, "ms": ms, "checkedAt": timezone.now().isoformat()}
    try:
        settings_service.redis_client().set(KEY, json.dumps(out), ex=3600)
    except Exception:  # noqa: BLE001, S110
        pass
    return out


def last_results() -> dict:
    try:
        v = settings_service.redis_client().get(KEY)
        return json.loads(v) if v else {}
    except Exception:  # noqa: BLE001
        return {}
