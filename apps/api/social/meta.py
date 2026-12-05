"""Thin Meta Graph API client (Instagram, Facebook Pages + WhatsApp Cloud API).

- The Graph version comes from settings (`meta.graphApiVersion`), never hard-coded at call sites.
- Tokens are sent as Bearer headers (never in logs); errors are re-raised with tokens redacted.
- Usage headers (X-App-Usage, X-Business-Use-Case-Usage) are read on every call; above 80 % the caller is told to
  back off until Meta says access is regained.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import re
from dataclasses import dataclass
from typing import Any

import httpx

from core import settings_service

logger = logging.getLogger("smartwear.social")

IG_HOST = "https://graph.instagram.com"
FB_HOST = "https://graph.facebook.com"
BACKOFF_PERCENT = 80
_TOKEN_RE = re.compile(r"(access_token=|client_secret=|Bearer\s+)[^&\s\"']+", re.I)


class MetaError(Exception):
    def __init__(self, message: str, *, status: int = 0, code: int | None = None, subcode: int | None = None, missing_permission: str | None = None):
        super().__init__(redact(message))
        self.status = status
        self.code = code
        self.subcode = subcode
        self.missing_permission = missing_permission


class MetaThrottled(MetaError):
    def __init__(self, message: str, retry_after_minutes: int = 10):
        super().__init__(message)
        self.retry_after_minutes = retry_after_minutes


def redact(text: str) -> str:
    return _TOKEN_RE.sub(lambda m: m.group(1) + "[redacted]", text or "")


def mask_phone(n: str) -> str:
    """+255712345678 → •••••••••678 (logs and admin lists show the last 3 digits only)."""
    n = (n or "").strip()
    return ("•" * max(0, len(n) - 3)) + n[-3:] if n else ""


def version() -> str:
    return settings_service.get("meta").graphApiVersion


@dataclass
class Usage:
    percent: int = 0
    regain_minutes: int = 0


def _usage(resp: httpx.Response) -> Usage:
    """Highest usage percent across X-App-Usage and X-Business-Use-Case-Usage."""
    pct, regain = 0, 0
    try:
        app = json.loads(resp.headers.get("x-app-usage") or "{}")
        pct = max([pct, *[int(v) for v in app.values() if isinstance(v, (int, float))]])
    except (ValueError, TypeError):
        pass
    try:
        buc = json.loads(resp.headers.get("x-business-use-case-usage") or "{}")
        for rows in buc.values():
            for r in rows if isinstance(rows, list) else []:
                pct = max(pct, int(r.get("call_count", 0)), int(r.get("total_time", 0)), int(r.get("total_cputime", 0)))
                regain = max(regain, int(r.get("estimated_time_to_regain_access", 0) or 0))
    except (ValueError, TypeError, AttributeError):
        pass
    return Usage(pct, regain)


def _raise_for(resp: httpx.Response) -> None:
    if resp.status_code < 400:
        return
    try:
        err = resp.json().get("error") or {}
    except ValueError:
        err = {}
    msg = err.get("message") or resp.text[:300] or f"HTTP {resp.status_code}"
    code = err.get("code")
    if code in (4, 17, 32, 613, 80002, 80001, 80004) or resp.status_code == 429:
        u = _usage(resp)
        raise MetaThrottled(f"Meta rate limit reached: {msg}", retry_after_minutes=max(u.regain_minutes, 5))
    missing = None
    if code in (10, 200) or (isinstance(code, int) and 200 <= code < 300):
        found = re.search(r"\b(instagram_[a-z_]+|pages_[a-z_]+|whatsapp_[a-z_]+|business_management|read_insights)\b", msg)
        missing = found.group(1) if found else "a required permission"
    if code == 190:
        msg = f"The access token is invalid or expired — connect again. ({msg})"
    raise MetaError(msg, status=resp.status_code, code=code, subcode=err.get("error_subcode"), missing_permission=missing)


class Graph:
    """One host + token. `get()` returns parsed JSON and records the usage level on the instance."""

    def __init__(self, host: str, token: str, *, timeout: float = 20.0, transport: httpx.BaseTransport | None = None):
        self.host = host.rstrip("/")
        self.token = token
        self.usage = Usage()
        self._client = httpx.Client(timeout=timeout, transport=transport, headers={"User-Agent": "SmartWear/1.0"})

    def url(self, path: str) -> str:
        if path.startswith("http"):
            return path
        return f"{self.host}/{version()}/{path.lstrip('/')}"

    def request(self, method: str, path: str, *, params: dict | None = None, json_body: dict | None = None, auth: bool = True) -> dict[str, Any]:
        headers = {"Authorization": f"Bearer {self.token}"} if auth and self.token else {}
        try:
            resp = self._client.request(method, self.url(path), params=params, json=json_body, headers=headers)
        except httpx.HTTPError as e:
            raise MetaError(f"Could not reach Meta: {e.__class__.__name__}") from e
        self.usage = _usage(resp)
        _raise_for(resp)
        if self.usage.percent >= BACKOFF_PERCENT:
            logger.warning("meta usage at %s%% — backing off", self.usage.percent)
        try:
            return resp.json()
        except ValueError:
            return {}

    def get(self, path: str, **params: Any) -> dict[str, Any]:
        return self.request("GET", path, params={k: v for k, v in params.items() if v is not None})

    def post(self, path: str, body: dict) -> dict[str, Any]:
        return self.request("POST", path, json_body=body)

    @property
    def throttled(self) -> bool:
        return self.usage.percent >= BACKOFF_PERCENT


# ------------------------------------------------------------------ instagram

def instagram_graph(transport: httpx.BaseTransport | None = None) -> Graph:
    cfg = settings_service.get("social.instagram")
    host = IG_HOST if cfg.loginMode == "instagram_login" else FB_HOST
    return Graph(host, cfg.accessToken, transport=transport)


MEDIA_FIELDS = "id,media_type,media_product_type,media_url,thumbnail_url,permalink,caption,timestamp,children{id,media_type,media_url,thumbnail_url}"
#: Instagram Login does not return caption / media_product_type (Facebook Login only, per the IG Media reference);
#: asking for them there is harmless — they are simply absent — but keep a lean list in case Meta starts rejecting.
MEDIA_FIELDS_IG_LOGIN = "id,media_type,media_url,thumbnail_url,permalink,caption,timestamp,children{id,media_type,media_url,thumbnail_url}"
PROFILE_FIELDS = "id,username,name,profile_picture_url,media_count"


def media_fields() -> str:
    return MEDIA_FIELDS_IG_LOGIN if settings_service.get("social.instagram").loginMode == "instagram_login" else MEDIA_FIELDS


def ig_user_path() -> str:
    cfg = settings_service.get("social.instagram")
    return cfg.igUserId or "me"


# OAuth (Business Login for Instagram)
IG_AUTHORIZE = "https://www.instagram.com/oauth/authorize"
IG_TOKEN = "https://api.instagram.com/oauth/access_token"
IG_SCOPES = "instagram_business_basic"
FB_AUTHORIZE = "https://www.facebook.com/{version}/dialog/oauth"
FB_SCOPES = "instagram_basic,pages_show_list,pages_read_engagement"


# ------------------------------------------------------------------ facebook page

def facebook_graph(transport: httpx.BaseTransport | None = None) -> Graph:
    return Graph(FB_HOST, settings_service.get("social.facebook").accessToken, transport=transport)


FB_ATTACH = "media_type,type,media{image{src,width,height},source},target{id},url"
FB_POST_FIELDS = f"id,message,created_time,permalink_url,attachments{{{FB_ATTACH},subattachments{{{FB_ATTACH}}}}}"
FB_VIDEO_FIELDS = "id,description,created_time,permalink_url,source,picture,length"


# ------------------------------------------------------------------ whatsapp

def whatsapp_graph(transport: httpx.BaseTransport | None = None) -> Graph:
    return Graph(FB_HOST, settings_service.get("social.whatsapp").accessToken, transport=transport)


def verify_signature(raw_body: bytes, header: str | None) -> bool:
    """X-Hub-Signature-256: sha256=<HMAC-SHA256(raw body, App secret)>, compared in constant time."""
    secret = settings_service.get("meta").appSecret
    if not secret or not header or not header.startswith("sha256="):
        return False
    expected = hmac.new(secret.encode(), raw_body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, header.split("=", 1)[1].strip())


def verify_token_ok(given: str | None) -> bool:
    token = settings_service.get("meta").webhookVerifyToken
    return bool(token) and given is not None and hmac.compare_digest(token.encode(), given.encode())
