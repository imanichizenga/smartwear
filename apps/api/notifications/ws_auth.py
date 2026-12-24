"""WebSocket auth: `?token=<access JWT>` (apps) or the admin session cookie / `?admin=<session>` (Admin)."""
from __future__ import annotations

from urllib.parse import parse_qs

from channels.db import database_sync_to_async
from channels.middleware import BaseMiddleware
from channels.security.websocket import AllowedHostsOriginValidator, WebsocketDenier
from django.conf import settings
from django.http.request import split_domain_port, validate_host


@database_sync_to_async
def _principal(token: str | None, admin_token: str | None):
    from accounts.models import AdminSession, User
    from accounts.principal import Principal, app_principal
    from accounts.tokens import decode_access, is_session_revoked
    from core.crypto import sha256
    from core.exceptions import ApiError

    if token:
        try:
            claims = decode_access(token)
        except Exception:  # noqa: BLE001
            return None
        if is_session_revoked(claims["sid"]):
            return None
        u = User.objects.select_related("rider").filter(id=claims["sub"], deleted_at__isnull=True, is_blocked=False).first()
        if u is None:
            return None
        try:
            return app_principal(u, claims)  # rider-app sockets are riders (may send rider.location); customer sockets never
        except ApiError:
            return None
    if admin_token:
        s = AdminSession.objects.select_related("admin__role").filter(token_hash=sha256(admin_token)).first()
        if s and s.active and s.mfa_passed and s.admin.is_active:
            return Principal(kind="admin", admin=s.admin)
    return None


class TokenAuthMiddleware(BaseMiddleware):
    async def __call__(self, scope, receive, send):
        qs = parse_qs(scope.get("query_string", b"").decode())
        cookies = {}
        for k, v in scope.get("headers", []):
            if k == b"cookie":
                for part in v.decode().split(";"):
                    if "=" in part:
                        a, b = part.strip().split("=", 1)
                        cookies[a] = b
        scope["principal"] = await _principal((qs.get("token") or [None])[0], (qs.get("admin") or [None])[0] or cookies.get("sw_admin"))
        return await super().__call__(scope, receive, send)


def authenticated_websocket(inner):
    auth = TokenAuthMiddleware(inner)
    browser = AllowedHostsOriginValidator(auth)

    async def connect(scope, receive, send):
        headers = dict(scope.get("headers", []))
        if b"origin" in headers:
            return await browser(scope, receive, send)

        # Native Dart sockets omit Origin. Only accept an explicit app access token
        # on a trusted host, never browser cookies or an admin session.
        domain, _ = split_domain_port(headers.get(b"host", b"").decode("latin1"))
        query = parse_qs(scope.get("query_string", b"").decode("latin1"), keep_blank_values=True)
        if (domain and validate_host(domain, settings.ALLOWED_HOSTS) and b"cookie" not in headers
                and set(query) == {"token"} and len(query["token"]) == 1 and query["token"][0]):
            return await auth(scope, receive, send)
        return await WebsocketDenier.as_asgi()(scope, receive, send)

    return connect
