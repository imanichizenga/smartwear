"""Push delivery from DB credentials: FCM HTTP v1 (Android + iOS, the Flutter apps), plus direct APNs for older iOS tokens.
With Settings → Push → provider = "sandbox" nothing leaves the server: each message is written to PushOutbox instead."""
from __future__ import annotations

import json
import logging
import time
from functools import lru_cache
from typing import Any

import httpx
import jwt

from core import settings_service

from .models import PushToken

logger = logging.getLogger("smartwear.push")
FCM_RETRY_STATUSES = {429, 500, 502, 503, 504}
FCM_MAX_ATTEMPTS = 3
_sleep = time.sleep  # patched in tests



def _now():
    from django.utils import timezone

    return timezone.now()


@lru_cache(maxsize=2)
def _fcm_credentials(sa_json: str):
    from google.oauth2 import service_account

    info = json.loads(sa_json)
    return service_account.Credentials.from_service_account_info(info, scopes=["https://www.googleapis.com/auth/firebase.messaging"]), info["project_id"]


def _fcm_message(t: PushToken, title: str, body: str, data: dict, channel: str, image: str | None, priority: str) -> dict:
    """One FCM v1 message. iOS devices get their APNs fields through FCM (sound, rich image via mutable-content)."""
    note: dict[str, Any] = {"title": title, "body": body}
    if image:
        note["image"] = image
    android: dict[str, Any] = {"priority": "HIGH" if priority == "high" else "NORMAL", "notification": {"channel_id": channel, "sound": "job" if channel == "assignments" else "default", "default_vibrate_timings": True}}
    if image:
        android["notification"]["image"] = image
    apns = {"headers": {"apns-priority": "10" if priority == "high" else "5"}, "payload": {"aps": {"sound": "default", "mutable-content": 1}}, **({"fcm_options": {"image": image}} if image else {})}
    flat = {k: v if isinstance(v, str) else json.dumps(v) for k, v in data.items()}
    if data.get("type") == "call.ringing":
        # A ringing call (M7): data-only on Android so the app's background handler can raise the full-screen
        # incoming-call UI (ConnectionService); iOS gets the alert through APNs (a VoIP/PushKit push needs a VoIP
        # certificate — see docs/CONFIGURATION.md).
        apns["payload"]["aps"]["alert"] = {"title": title, "body": body}
        apns["payload"]["aps"]["interruption-level"] = "time-sensitive"
        return {"message": {"token": t.token, "data": flat, "android": {"priority": "HIGH", "ttl": "30s"}, "apns": apns}}
    return {"message": {"token": t.token, "notification": note, "data": flat, "android": android, "apns": apns}}


def _fcm(tokens: list[PushToken], title: str, body: str, data: dict, channel: str, image: str | None = None, priority: str = "high") -> dict[str, Any]:
    cfg = settings_service.get("push")
    if not cfg.fcmServiceAccountJson:
        return {"sent": len(tokens), "ok": 0, "errors": ["FCM not configured"], "okTokens": []}
    from concurrent.futures import ThreadPoolExecutor

    import urllib3
    from google.auth.transport.urllib3 import Request  # urllib3 is installed; the `requests` transport is not

    try:
        creds, project = _fcm_credentials(cfg.fcmServiceAccountJson)
        if not creds.valid:
            creds.refresh(Request(urllib3.PoolManager()))
    except Exception as e:  # noqa: BLE001 — bad JSON / revoked key: report it, never crash the caller
        logger.warning("FCM credentials rejected: %s", e)
        from monitoring import metrics

        metrics.incr("fcm.sent", len(tokens))
        metrics.incr("fcm.failed", len(tokens))
        return {"sent": len(tokens), "ok": 0, "errors": [f"FCM credentials rejected — check Settings → Push ({str(e)[:60]})"], "okTokens": []}
    url = f"https://fcm.googleapis.com/v1/projects/{project}/messages:send"
    ok_tokens: list[int] = []
    errors: list[str] = []
    failed = 0
    with httpx.Client(timeout=10, headers={"Authorization": f"Bearer {creds.token}"}, limits=httpx.Limits(max_connections=8)) as c:

        def one(t: PushToken) -> tuple[PushToken, str | None]:
            return t, _fcm_post(c, url, _fcm_message(t, title, body, data, channel, image, priority))

        with ThreadPoolExecutor(max_workers=8) as pool:
            for t, err in pool.map(one, tokens):
                if err is None:
                    ok_tokens.append(t.pk)
                else:
                    code, _, bad_token = err.partition("|")
                    errors.append(code)
                    if bad_token:
                        PushToken.objects.filter(pk=t.pk).update(disabled_at=_now())
                    else:
                        failed += 1  # an uninstalled app is normal churn; anything else counts towards the alert
    from monitoring import metrics

    metrics.incr("fcm.sent", len(tokens))
    metrics.incr("fcm.failed", failed)
    return {"sent": len(tokens), "ok": len(ok_tokens), "errors": errors[:5], "okTokens": ok_tokens}


def _fcm_error(r: httpx.Response) -> tuple[str, bool]:
    """(error code, token is dead). FCM v1 puts the precise code in details[].errorCode (UNREGISTERED,
    INVALID_ARGUMENT, QUOTA_EXCEEDED, UNAVAILABLE, …); the google.rpc status is the fallback."""
    try:
        e = (r.json() if r.content else {}).get("error") or {}
    except ValueError:
        e = {}
    details = [d for d in e.get("details") or [] if isinstance(d, dict)]
    code = next((d["errorCode"] for d in details if d.get("errorCode")), "") or e.get("status") or f"HTTP {r.status_code}"
    if code in ("UNREGISTERED", "NOT_FOUND"):
        return code, True
    if code == "INVALID_ARGUMENT":
        # Only a malformed *token* kills the device; a bad payload (e.g. image URL) must not disable every token.
        fields = [v.get("field", "") for d in details for v in d.get("fieldViolations") or [] if isinstance(v, dict)]
        about_token = any("token" in f for f in fields) or "registration token" in str(e.get("message", "")).lower()
        return code, about_token
    return code, False


def _fcm_post(c: httpx.Client, url: str, msg: dict) -> str | None:
    """One message with retry: 429 / 5xx back off (Retry-After when given, else 0.5 s → 1 s, capped at 10 s).
    Returns None on success, else "CODE" or "CODE|dead" when the token should be disabled."""
    for attempt in range(FCM_MAX_ATTEMPTS):
        try:
            r = c.post(url, json=msg)
        except httpx.HTTPError as e:
            if attempt + 1 < FCM_MAX_ATTEMPTS:
                _sleep(0.5 * 2**attempt)
                continue
            return str(e)[:80] or "NETWORK"
        if r.is_success:
            return None
        if r.status_code in FCM_RETRY_STATUSES and attempt + 1 < FCM_MAX_ATTEMPTS:
            try:
                wait = float(r.headers.get("Retry-After", ""))
            except ValueError:
                wait = 0.5 * 2**attempt
            _sleep(min(max(wait, 0.1), 10.0))
            continue
        code, dead = _fcm_error(r)
        return f"{code}|dead" if dead else code
    return "UNAVAILABLE"


_apns_jwt: dict[str, Any] = {}


def _apns(tokens: list[PushToken], title: str, body: str, data: dict, sound: str | None) -> dict[str, Any]:
    cfg = settings_service.get("push")
    if not (cfg.apnsKeyP8 and cfg.apnsKeyId and cfg.apnsTeamId):
        return {"sent": len(tokens), "ok": 0, "errors": ["APNs not configured"]}
    now = int(time.time())
    if not _apns_jwt or now - _apns_jwt.get("iat", 0) > 3000:
        _apns_jwt.update({"iat": now, "token": jwt.encode({"iss": cfg.apnsTeamId, "iat": now}, cfg.apnsKeyP8, algorithm="ES256", headers={"kid": cfg.apnsKeyId})})
    host = "https://api.sandbox.push.apple.com" if cfg.apnsSandbox else "https://api.push.apple.com"
    ok, errors = 0, []
    with httpx.Client(http2=True, timeout=10, headers={"authorization": f"bearer {_apns_jwt['token']}", "apns-topic": cfg.apnsBundleId, "apns-push-type": "alert"}) as c:
        for t in tokens:
            try:
                r = c.post(f"{host}/3/device/{t.token}", json={"aps": {"alert": {"title": title, "body": body}, "sound": sound or "default"}, **data})
            except httpx.HTTPError as e:
                errors.append(str(e)[:80] or "NETWORK")
                continue
            if r.status_code == 200:
                ok += 1
            else:
                reason = (r.json() if r.content else {}).get("reason", f"HTTP {r.status_code}")
                errors.append(reason)
                if reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
                    PushToken.objects.filter(pk=t.pk).update(disabled_at=_now())
    return {"sent": len(tokens), "ok": ok, "errors": errors[:5]}


def _source(data: dict) -> str:
    t = str(data.get("type") or data.get("kind") or "")
    if data.get("productId") or t == "product":
        return "product"
    if t == "campaign":
        return "campaign"
    if t == "chat" or data.get("threadId"):
        return "chat"
    if t.startswith(("order", "job", "delivery", "rider", "dispatch", "call")) or data.get("orderId") or data.get("jobId"):
        return "delivery"
    return "system"


def route_of(data: dict) -> str:
    """Where a tap opens — the same rules as the app's PushService.routeOf (apps/mobile/lib/core/push.dart)."""
    r = str(data.get("route") or "")
    if r.startswith("/"):
        return r
    if data.get("threadId"):
        return f"/chat/{data['threadId']}"
    if data.get("orderId"):
        return f"/orders/{data['orderId']}/track"
    if data.get("productSlug"):
        return f"/p/{data['productSlug']}"
    if data.get("campaignId"):
        return f"/campaign/{data['campaignId']}"
    return ""


SANDBOX_MAX_TOKENLESS = 500  # one "no device" row per recipient, capped so a big audience can't flood the table


def _sandbox(tokens: list[PushToken], title: str, body: str, data: dict, *, channel: str, priority: str, image: str | None, users=(), admins=(), app: str = "") -> dict[str, Any]:
    from .models import PushOutbox

    link = route_of(data)
    common = {"title": title[:200], "body": body or "", "image": image or "", "data": data, "deep_link": link[:500], "channel": channel[:32], "priority": priority[:8], "source": _source(data)}
    rows = [PushOutbox(user_id=t.user_id, admin_id=t.admin_id, token=t, platform=(t.platform or "android")[:8], provider=t.provider, app="" if t.admin_id else t.app, **common) for t in tokens]
    have = {t.user_id for t in tokens if t.user_id} | {f"a{t.admin_id}" for t in tokens if t.admin_id}
    extra = [PushOutbox(user=u, app=app, **common) for u in users if u.id not in have] + [PushOutbox(admin=a, **common) for a in admins if f"a{a.id}" not in have]
    PushOutbox.objects.bulk_create(rows + extra[:SANDBOX_MAX_TOKENLESS])
    logger.info("push sandbox: %s message(s) written to the outbox — %s", len(rows) + min(len(extra), SANDBOX_MAX_TOKENLESS), title)
    return {"sent": len(tokens), "ok": len(tokens), "errors": [], "okTokens": [t.pk for t in tokens], "sandbox": True, "outbox": len(rows) + min(len(extra), SANDBOX_MAX_TOKENLESS)}


def send(tokens: list[PushToken], title: str, body: str, data: dict | None = None, *, sound: str | None = "default", channel: str = "default", priority: str = "high", image: str | None = None, users=(), admins=(), app: str = "") -> dict[str, Any]:
    """Delivers to every live token through the service that issued it (FCM for the Flutter apps; direct APNs
    tokens from older builds still work; Expo tokens are skipped). `okTokens` lists the token ids that were accepted.
    `users` / `admins` name the intended recipients; the sandbox also records those without a device."""
    data = data or {}
    tokens = [t for t in tokens if t.disabled_at is None]
    if app:  # every user push names its app; a token from the other app never receives it
        tokens = [t for t in tokens if t.admin_id or t.app == app]
    if settings_service.get("push").provider == "sandbox":
        return _sandbox(tokens, title, body, data, channel=channel, priority=priority, image=image, users=users, admins=admins, app=app)
    if not tokens:
        return {"sent": 0, "ok": 0, "errors": [], "okTokens": [], "message": "No registered devices"}
    # Expo tokens come from builds before the Flutter apps; they are skipped (never sent, never an error) and the
    # device registers an FCM token the next time the app opens.
    tokens = [t for t in tokens if t.provider != "expo"]
    if not tokens:
        return {"sent": 0, "ok": 0, "errors": [], "okTokens": [], "message": "No registered devices"}
    groups = {p: [t for t in tokens if t.provider == p] for p in ("fcm", "apns")}
    results = []
    if groups["fcm"]:
        results.append(_fcm(groups["fcm"], title, body, data, channel, image, priority))
    if groups["apns"]:
        r = _apns(groups["apns"], title, body, data, sound)
        r.setdefault("okTokens", [t.pk for t in groups["apns"]] if r["ok"] == len(groups["apns"]) else [])
        results.append(r)
    return {"sent": sum(r["sent"] for r in results), "ok": sum(r["ok"] for r in results), "errors": [e for r in results for e in r["errors"]][:5], "okTokens": [i for r in results for i in r.get("okTokens", [])]}


def send_to_user(user, title: str, body: str, data: dict | None = None, *, app: str = "customer", **kw) -> dict[str, Any]:
    """`app`: "customer" (shopping app, the default) or "rider" (Room Of Jeans Rider)."""
    return send(list(PushToken.objects.filter(user=user, app=app, disabled_at__isnull=True)), title, body, data, users=[user], app=app, **kw)


def send_to_admin(admin, title: str, body: str, data: dict | None = None) -> dict[str, Any]:
    return send(list(PushToken.objects.filter(admin=admin, disabled_at__isnull=True)), title, body, data, admins=[admin])


# ---------------------------------------------------------------- Test connection (no device needed)
def check_fcm(sa_json: str) -> tuple[bool, str]:
    """Proves the service account and the FCM API with a `validate_only` send to a topic: nothing is delivered and
    no device token is needed (https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages/send)."""
    import urllib3
    from google.auth.transport.urllib3 import Request

    try:
        creds, project = _fcm_credentials(sa_json)
        if not creds.valid:
            creds.refresh(Request(urllib3.PoolManager()))
    except Exception as e:  # noqa: BLE001
        return False, f"Service account rejected — paste the whole JSON from Firebase → Project settings → Service accounts ({str(e)[:80]})"
    msg = {"validate_only": True, "message": {"topic": "sw-connection-test", "notification": {"title": "Test", "body": "Test"}}}
    try:
        r = httpx.post(f"https://fcm.googleapis.com/v1/projects/{project}/messages:send", json=msg, headers={"Authorization": f"Bearer {creds.token}"}, timeout=10)
    except httpx.HTTPError as e:
        return False, f"Could not reach FCM ({str(e)[:60] or 'network error'})"
    if r.status_code == 200:
        return True, f"Firebase project {project} accepts messages"
    code, _ = _fcm_error(r)
    hint = {
        "403": "Firebase Cloud Messaging API is not enabled for this project — enable it in Google Cloud → APIs & Services.",
        "PERMISSION_DENIED": "The service account may not send messages — give it the Firebase Cloud Messaging Admin role.",
        "UNAUTHENTICATED": "The service account key was rejected — create a new key in Firebase → Service accounts.",
    }
    return False, hint.get(code) or hint.get(str(r.status_code)) or f"FCM refused the test message ({code})"


def check_apns() -> tuple[bool, str]:
    """Signs the provider JWT and sends to a dummy device token: `400 BadDeviceToken` means Apple accepted the key,
    `403 InvalidProviderToken` means it did not. Nothing is delivered."""
    cfg = settings_service.get("push")
    if not (cfg.apnsKeyP8 and cfg.apnsKeyId and cfg.apnsTeamId):
        return False, "Add the APNs key (.p8), key ID and team ID"
    try:
        token = jwt.encode({"iss": cfg.apnsTeamId, "iat": int(time.time())}, cfg.apnsKeyP8, algorithm="ES256", headers={"kid": cfg.apnsKeyId})
    except Exception as e:  # noqa: BLE001
        return False, f"The .p8 key could not be read — paste the whole file including BEGIN/END lines ({str(e)[:60]})"
    host = "https://api.sandbox.push.apple.com" if cfg.apnsSandbox else "https://api.push.apple.com"
    try:
        with httpx.Client(http2=True, timeout=10) as c:
            r = c.post(f"{host}/3/device/{'0' * 64}", json={"aps": {"alert": "test"}}, headers={"authorization": f"bearer {token}", "apns-topic": cfg.apnsBundleId, "apns-push-type": "alert"})
    except httpx.HTTPError as e:
        return False, f"Could not reach APNs ({str(e)[:60] or 'network error'})"
    reason = (r.json() if r.content else {}).get("reason", f"HTTP {r.status_code}")
    if r.status_code == 400 and reason == "BadDeviceToken":
        return True, f"Apple accepted the key for {cfg.apnsBundleId}"
    hint = {
        "InvalidProviderToken": "Apple rejected the key — check the key ID and team ID, and that the key has APNs enabled.",
        "TopicDisallowed": f"This key may not send to {cfg.apnsBundleId} — check the bundle ID.",
        "BadTopic": f"Unknown bundle ID {cfg.apnsBundleId}.",
    }
    return False, hint.get(reason, f"APNs refused the test ({reason})")
