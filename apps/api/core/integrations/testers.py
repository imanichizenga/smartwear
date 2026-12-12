"""
Test connection for every integration. Each returns {"ok": bool, "checks": [{name, ok, message}], "message": str}.
Provider errors are surfaced verbatim so admins can act on them.
"""
from __future__ import annotations

import time
import uuid
from typing import Any

import httpx

from core import settings_service
from core.exceptions import ApiError


def _check(name: str, ok: bool, message: str = "", **extra: Any) -> dict[str, Any]:
    return {"name": name, "ok": ok, "message": message, **extra}


def _result(checks: list[dict]) -> dict[str, Any]:
    ok = all(c["ok"] for c in checks if not c.get("optional"))
    failed = [c for c in checks if not c["ok"] and not c.get("optional")]
    return {"ok": ok, "checks": checks, "message": "All checks passed" if ok else failed[0]["message"]}


def test_s3(params: dict) -> dict:
    from botocore.exceptions import BotoCoreError, ClientError

    from media import storage

    cfg = settings_service.get("storage.s3")
    if not storage.configured():
        return _result([_check("Credentials", False, "Not configured — enter bucket, region, access key and secret")])
    checks = []
    key = f"{storage.key_prefix()}/_healthcheck/{uuid.uuid4().hex}.txt"
    body = f"smartwear-test {time.time()}".encode()
    c = storage.client()
    try:
        c.put_object(Bucket=cfg.bucket, Key=key, Body=body, ContentType="text/plain")
        checks.append(_check("Put object", True, key))
        got = c.get_object(Bucket=cfg.bucket, Key=key)["Body"].read()
        checks.append(_check("Get object", got == body, "Read back matches" if got == body else "Content mismatch"))
        c.delete_object(Bucket=cfg.bucket, Key=key)
        checks.append(_check("Delete object", True))
    except (BotoCoreError, ClientError) as e:
        checks.append(_check("Bucket access", False, str(e)))
        return _result(checks)
    # CORS for direct browser uploads
    try:
        rules = c.get_bucket_cors(Bucket=cfg.bucket).get("CORSRules", [])
        methods = {m for r in rules for m in r.get("AllowedMethods", [])}
        origins = {o for r in rules for o in r.get("AllowedOrigins", [])}
        admin_origin = settings_service.get("branding").adminUrl.rstrip("/")
        ok = ("POST" in methods or "PUT" in methods) and ("*" in origins or admin_origin in origins)
        checks.append(_check("CORS for browser uploads", ok, "POST/PUT allowed for the admin origin" if ok else f"Add a CORS rule allowing POST and PUT from {admin_origin} (and ETag in ExposeHeaders for multipart)", rules=rules))
    except ClientError as e:
        code = e.response.get("Error", {}).get("Code")
        checks.append(_check("CORS for browser uploads", False, "No CORS configuration on the bucket — browser uploads will fail" if code == "NoSuchCORSConfiguration" else str(e)))
    if cfg.cdnBaseUrl:
        try:
            r = httpx.head(cfg.cdnBaseUrl.rstrip("/") + "/", timeout=8, follow_redirects=True)
            checks.append(_check("CDN resolves", r.status_code < 500, f"HTTP {r.status_code} from {cfg.cdnBaseUrl}"))
        except httpx.HTTPError as e:
            checks.append(_check("CDN resolves", False, f"{cfg.cdnBaseUrl}: {e}"))
    else:
        checks.append(_check("CDN", True, "No CDN set — media is served with short-lived presigned URLs", optional=True))
    return _result(checks)


def test_beem(params: dict) -> dict:
    from core.integrations.beem import BeemClient, to_gsm

    client = BeemClient()
    cfg = client.cfg
    if not (cfg.apiKey and cfg.secretKey):
        return _result([_check("Credentials", False, "Not configured — enter the Beem API key and secret")])
    checks = []
    try:
        bal = client.balance()
        checks.append(_check("Account balance", True, f"{bal:,.0f} SMS credits", balance=bal))
        if bal <= 0:
            checks.append(_check("Credit", False, "Balance is zero — top up before sending codes"))
    except ApiError as e:
        checks.append(_check("Account balance", False, e.message))
        return _result(checks)
    checks.append(_check("Sender ID", bool(cfg.senderId), cfg.senderId or "Enter your approved Sender ID (source_addr)"))
    if cfg.otpMode == "beem_otp":
        checks.append(_check("OTP App ID", bool(cfg.otpAppId), cfg.otpAppId or "Enter the OTP App ID from the Beem OTP dashboard"))
    to = (params or {}).get("testPhone")
    if to:
        from django.utils import timezone

        from accounts.phone import normalize_phone

        # Use the admin's own text when given; otherwise build a plain-text (GSM-safe) message.
        text = str((params or {}).get("testMessage") or "").strip()
        if not text:
            text = f"SmartWear test message: your SMS integration works. Sent {timezone.localtime():%d %b %Y %H:%M}."
        try:
            r = client.send_sms([normalize_phone(to)], text)
            detail = f"{r.message} (code {r.code})" if r.code is not None else r.message
            checks.append(_check("Test SMS", r.ok, f"Accepted (request {r.request_id}) — sent: \"{to_gsm(text)}\"" if r.ok else detail))
        except ApiError as e:
            checks.append(_check("Test SMS", False, e.message))
    return _result(checks)


def test_google_auth(params: dict) -> dict:
    from accounts import google

    cfg = settings_service.get("auth")
    checks = []
    for label, cid in (("Web client ID", cfg.googleWebClientId), ("iOS client ID", cfg.googleIosClientId), ("Android client ID", cfg.googleAndroidClientId)):
        if cid:
            ok = google.validate_client_id_format(cid)
            checks.append(_check(label, ok, "Format looks right" if ok else "Expected <number>-<id>.apps.googleusercontent.com"))
        else:
            checks.append(_check(label, label != "Web client ID", "Not set" if label != "Web client ID" else "Required — the app passes it to GoogleSignin.configure()", optional=label != "Web client ID"))
    token = (params or {}).get("idToken")
    if token:
        try:
            claims = google.verify_id_token(token)
            checks.append(_check("Verify ID token", True, f"Signed in as {claims.get('email') or claims['sub']}"))
        except ApiError as e:
            checks.append(_check("Verify ID token", False, e.message))
    return _result(checks)


def _optional_maps_checks(c: httpx.Client, cfg, lat: float, lng: float, checks: list) -> None:
    from . import google_maps
    from .google_maps import _json, _rpc_error, explain

    key = cfg.serverApiKey

    def rpc(name: str, api: str, r: httpx.Response, ok_detail) -> None:
        d = _json(r)
        if r.is_success:
            checks.append(_check(name, True, ok_detail(d), optional=True))
        else:
            st, msg, reason = _rpc_error(r, d)
            checks.append(_check(name, False, explain(api, status=st, message=msg, reason=reason), optional=True))

    probes = [
        ("Routes API — Route Matrix", "matrix", lambda: c.post(google_maps.ROUTE_MATRIX, json={"origins": [{"waypoint": {"location": {"latLng": {"latitude": lat, "longitude": lng}}}}], "destinations": [{"waypoint": {"location": {"latLng": {"latitude": -6.7735, "longitude": 39.2695}}}}], "travelMode": "DRIVE"}, headers={"X-Goog-Api-Key": key, "X-Goog-FieldMask": "originIndex,destinationIndex,duration"}), lambda d: "1 × 1 matrix answered"),
        ("Roads API", "roads", lambda: c.get(f"{google_maps.ROADS}/nearestRoads", params={"points": f"{lat},{lng}", "key": key}), lambda d: f"{len(d.get('snappedPoints', []))} nearest-road point(s)"),
        ("Geolocation API", "geolocation", lambda: c.post(google_maps.GEOLOCATE, params={"key": key}, json={"considerIp": True}), lambda d: f"±{int(d.get('accuracy', 0))} m from this server's IP"),
    ]
    for name, api, call, detail in probes:
        try:
            rpc(name, api, call(), detail)
        except httpx.HTTPError:
            checks.append(_check(name, False, explain(api, status="NETWORK"), optional=True))
    for name, api, path in (("Street View Static API (metadata)", "streetview", "/metadata"), ("Maps Static API", "staticmap", "")):
        try:
            params = {"location": f"{lat},{lng}", "radius": 50} if api == "streetview" else {"center": f"{lat},{lng}", "zoom": 14, "size": "64x64"}
            r = google_maps._static_get(path, params, base_url=google_maps.STATICMAP if api == "staticmap" else google_maps.STREETVIEW)
            if api == "streetview":
                st = _json(r).get("status", r.status_code)
                ok = st in ("OK", "ZERO_RESULTS")
                checks.append(_check(name, ok, "Imagery lookup works" if ok else explain(api, status=st, message=_json(r).get("error_message", "")), optional=True))
            else:
                ok = r.is_success and r.headers.get("content-type", "").startswith("image/")
                checks.append(_check(name, ok, "Map images render" if ok else explain(api, status=r.status_code, message=r.text[:200]), optional=True))
        except (httpx.HTTPError, google_maps.CircuitOpen):
            checks.append(_check(name, False, explain(api, status="NETWORK"), optional=True))


def test_maps(params: dict, admin=None) -> dict:
    """Geocoding, Places (New) and Routes with the saved server key. Every failure becomes one human sentence
    (google_maps.explain). With no key the simulation provider is checked instead; once every Google check passes,
    the provider switches from simulation to Google."""
    from . import google_maps, maps_simulation
    from .google_maps import _json, _rpc_error, explain

    cfg = settings_service.get("maps.google")
    if not cfg.serverApiKey:
        sim = maps_simulation.route((-6.7924, 39.2083), (-6.7735, 39.2695))
        return _result([
            _check("Simulation provider", cfg.provider == "simulation", f"Active — {len(maps_simulation.places())} Dar es Salaam places, sample route {sim['distanceMeters'] / 1000:.1f} km" if cfg.provider == "simulation" else "Provider is Google but no key is saved — search will fail; switch Provider to Simulation or add the key", optional=cfg.provider == "simulation"),
            _check("Server key", False, "Not configured — enter the server API key, save, then test again to switch from simulation to Google"),
        ])
    checks = []
    lat, lng = -6.7924, 39.2083  # Dar es Salaam city centre
    with httpx.Client(timeout=10) as c:
        try:
            d = _json(c.get(google_maps.GEOCODE, params={"latlng": f"{lat},{lng}", "key": cfg.serverApiKey}))
            ok = d.get("status") == "OK"
            checks.append(_check("Geocoding API", ok, d.get("results", [{}])[0].get("formatted_address", "") if ok else explain("geocode", status=d.get("status"), message=d.get("error_message", ""))))
        except httpx.HTTPError:
            checks.append(_check("Geocoding API", False, explain("geocode", status="NETWORK")))
        try:
            r = c.post(f"{google_maps.PLACES}/places:autocomplete", json={"input": "Mlimani City", "locationBias": {"circle": {"center": {"latitude": lat, "longitude": lng}, "radius": 20000.0}}, "includedRegionCodes": [cfg.regionCode]}, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": "suggestions.placePrediction.text"})
            d = _json(r)
            if r.is_success:
                checks.append(_check("Places API (New) — Autocomplete", True, f"{len(d.get('suggestions', []))} suggestions"))
            else:
                st, msg, reason = _rpc_error(r, d)
                checks.append(_check("Places API (New) — Autocomplete", False, explain("places", status=st, message=msg, reason=reason)))
        except httpx.HTTPError:
            checks.append(_check("Places API (New) — Autocomplete", False, explain("places", status="NETWORK")))
        try:
            r = c.post(google_maps.ROUTES, json={"origin": {"location": {"latLng": {"latitude": lat, "longitude": lng}}}, "destination": {"location": {"latLng": {"latitude": -6.7735, "longitude": 39.2695}}}, "travelMode": "DRIVE"}, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": "routes.duration,routes.distanceMeters"})
            d = _json(r)
            if r.is_success and d.get("routes"):
                checks.append(_check("Routes API", True, f"{d['routes'][0].get('distanceMeters', 0)} m, {d['routes'][0].get('duration')}"))
            elif r.is_success:
                checks.append(_check("Routes API", False, "Routes API answered without a route for a known city trip — try again in a minute"))
            else:
                st, msg, reason = _rpc_error(r, d)
                checks.append(_check("Routes API", False, explain("routes", status=st, message=msg, reason=reason)))
        except httpx.HTTPError:
            checks.append(_check("Routes API", False, explain("routes", status="NETWORK")))
        # Maps §7: the other APIs the app uses, one tester each. Optional: each feature degrades on its own.
        _optional_maps_checks(c, cfg, lat, lng, checks)
    if google_maps.open_breakers():
        checks.append(_check("Circuit breakers", False, "Paused after repeated failures: " + ", ".join(google_maps.API_NAMES.get(a, a) for a in google_maps.open_breakers()) + " — the simulation stands in until Google recovers", optional=True))
    result = _result(checks)
    if result["ok"] and cfg.provider == "simulation":
        settings_service.update("maps.google", {"provider": "google"}, admin=admin)
        result["checks"].append(_check("Provider", True, "Switched from simulation to Google — search, addresses and routes now use your key"))
    return result


def test_push(params: dict, admin=None) -> dict:
    """Checks FCM and/or APNs credentials against the real services without a device. When every configured
    service passes while the provider is still Sandbox, it switches to live FCM/APNs (same pattern as maps)."""
    from notifications import push

    cfg = settings_service.get("push")
    checks = []
    if not (cfg.fcmServiceAccountJson or cfg.apnsKeyP8):
        checks.append(_check("Credentials", False, "Not configured — paste the Firebase service account JSON (Android + iOS). Until then push stays in Sandbox: every message goes to Admin → Marketing → Push outbox."))
    else:
        if cfg.fcmServiceAccountJson:
            ok, msg = push.check_fcm(cfg.fcmServiceAccountJson)
            checks.append(_check("FCM (Android + iOS)", ok, msg))
        if cfg.apnsKeyP8:
            ok, msg = push.check_apns()
            checks.append(_check("APNs (older iOS builds)", ok, msg))
        if all(c["ok"] for c in checks) and cfg.provider == "sandbox":
            settings_service.update("push", {"provider": "fcm_apns"}, admin=admin)
            checks.append(_check("Provider", True, "Switched from Sandbox to live FCM/APNs — notifications now reach real phones"))
    cfg = settings_service.get("push")
    if admin is not None and cfg.provider == "sandbox":
        r = push.send_to_admin(admin, "Room Of Jeans test", "Push notifications are working (sandbox).", {"type": "system", "route": "/"})
        checks.append(_check("Sandbox", True, f"Nothing leaves the server — {r.get('outbox', 0)} test message(s) written to Admin → Marketing → Push outbox.", optional=True))
    elif admin is not None and all(c["ok"] for c in checks):
        r = push.send_to_admin(admin, "Room Of Jeans test", "Push notifications are working.")
        if r["sent"]:
            checks.append(_check("Test push to your devices", r["ok"] > 0, f"Delivered to {r['ok']}/{r['sent']} device(s)" + (f" — {r['errors'][0]}" if r.get("errors") else ""), optional=True))
    return _result(checks)


def test_payments(params: dict) -> dict:
    cfg = settings_service.get("payments")
    checks = [_check("Cash on delivery", True, "Enabled" if cfg.cashOnDeliveryEnabled else "Disabled", optional=True)]
    if cfg.mobileMoneyProvider == "snippe":
        from commerce.services import snippe

        if not cfg.snippeApiKey:
            checks.append(_check("Snippe API key", False, "Not configured — create a key (collection:read, collection:create) in Snippe → Settings → API Keys"))
            return _result(checks)
        ok, msg, _bal = snippe.ping()
        checks.append(_check("Snippe API (balance)", ok, msg))
        checks.append(_check("Webhook secret", bool(cfg.snippeWebhookSecret), "Set — payment results are verified" if cfg.snippeWebhookSecret else "Copy Settings → Webhook Secret from the Snippe dashboard; unsigned results are rejected"))
        base = (cfg.publicApiBaseUrl or "").rstrip("/")
        checks.append(_check("Webhook URL", base.startswith("https://"), f"{base}/v1/webhooks/snippe" if base else "Set the public API URL (HTTPS) so Snippe can reach /v1/webhooks/snippe"))
    elif cfg.mobileMoneyProvider == "beem_checkout":
        if not (cfg.beemCheckoutApiKey and cfg.beemCheckoutSecretKey):
            checks.append(_check("Beem Checkout credentials", False, "Not configured — enter the Bpay API key and secret"))
            return _result(checks)
        from commerce.services.payments import beem_checkout_ping

        ok, msg = beem_checkout_ping()
        checks.append(_check("Beem Checkout", ok, msg))
        checks.append(_check("Callback secret", bool(cfg.beemCheckoutCallbackSecret), "Set" if cfg.beemCheckoutCallbackSecret else "Set the callback secure token so payment callbacks can be verified"))
    else:
        checks.append(_check("Mobile money", True, "No mobile-money provider selected", optional=True))
    if cfg.riderPayoutsProvider == "snippe":
        from commerce.services import snippe

        if not cfg.snippeApiKey:
            checks.append(_check("Rider payouts (Snippe)", False, "Enter the Snippe API key above — payouts use the same key"))
        else:
            try:
                fee = snippe.payout_fee(max(cfg.riderPayoutMinimum, 5000))
                checks.append(_check("Rider payouts (Snippe)", True, f"disbursement scope OK — fee on {max(cfg.riderPayoutMinimum, 5000):,} TZS is {int(fee.get('fee_amount') or 0):,} TZS"))
            except ApiError as e:
                checks.append(_check("Rider payouts (Snippe)", False, f"{e.message} — the key needs the disbursement:read and disbursement:create scopes"))
    else:
        checks.append(_check("Rider payouts", True, "Recorded manually (cash or bank) from Admin → Rider payouts", optional=True))
    return _result(checks)


TESTERS = {
    "storage.s3": test_s3,
    "sms.beem": test_beem,
    "auth": test_google_auth,
    "maps.google": test_maps,
    "push": test_push,
    "payments": test_payments,
}


def configured_state(group: str) -> bool:
    from core.settings_schema import INTEGRATIONS

    meta = next((i for i in INTEGRATIONS if i.group == group), None)
    data = settings_service.get(group).model_dump()
    if meta is None:
        return True
    if group == "payments":
        return data["cashOnDeliveryEnabled"] or data["mobileMoneyProvider"] != "none"
    if group == "push":
        return data["provider"] == "sandbox" or bool(data["fcmServiceAccountJson"] or data["apnsKeyP8"])
    if group == "calls" and data["provider"] == "disabled":
        return False
    if group in ("social.instagram", "social.whatsapp", "social.facebook") and not data.get("enabled"):
        return False
    return all(bool(data.get(f)) for f in meta.requiredFields)


# ------------------------------------------------------------------ Meta (Instagram + WhatsApp)

def test_meta_app(params: dict) -> dict:
    from social import meta

    cfg = settings_service.get("meta")
    if not cfg.appId or not cfg.appSecret:
        return _result([_check("App credentials", False, "Enter the App ID and App secret from developers.facebook.com/apps")])
    checks = []
    try:
        # An app access token ({app-id}|{app-secret}) resolves the app only when the pair is right.
        app = meta.Graph(meta.FB_HOST, f"{cfg.appId}|{cfg.appSecret}").get(cfg.appId, fields="id,name")
        checks.append(_check("App ID + secret", True, f"Meta app “{app.get('name') or app.get('id')}”"))
    except meta.MetaError as e:
        checks.append(_check("App ID + secret", False, f"Meta rejected the App ID / secret: {e}"))
    checks.append(_check("Webhook verify token", bool(cfg.webhookVerifyToken), "Set" if cfg.webhookVerifyToken else "Press Regenerate to create one, then paste it in the Meta console", optional=True))
    checks.append(_check("Graph API version", True, cfg.graphApiVersion))
    return _result(checks)


def test_instagram(params: dict) -> dict:
    from django.utils import timezone

    from social import meta

    cfg = settings_service.get("social.instagram")
    if not cfg.accessToken:
        return _result([_check("Connection", False, "Not connected — press Connect Instagram (or paste a token)")])
    g = meta.instagram_graph()
    checks = []
    try:
        if cfg.loginMode == "instagram_login":
            prof = g.get("me", fields="user_id,username,name,profile_picture_url,media_count,account_type")
            ig_id = str(prof.get("user_id") or prof.get("id") or "")
        else:
            prof = g.get(cfg.igUserId or "me", fields="id,username,name,profile_picture_url,media_count")
            ig_id = str(prof.get("id") or "")
        checks.append(_check("Profile", True, f"@{prof.get('username')} · {prof.get('media_count', '?')} posts"))
        patch = {"username": prof.get("username") or cfg.username, "profilePictureUrl": prof.get("profile_picture_url") or ""}
        if ig_id and not cfg.igUserId:
            patch["igUserId"] = ig_id
        settings_service.update("social.instagram", patch)
    except meta.MetaError as e:
        hint = f" Grant {e.missing_permission}." if e.missing_permission else ""
        return _result([_check("Profile", False, f"{e}{hint}")])
    if cfg.tokenExpiresAt:
        from datetime import datetime

        left = (datetime.fromisoformat(cfg.tokenExpiresAt) - timezone.now()).days
        checks.append(_check("Token", left > 0, f"Expires in {left} days (refreshed automatically under 15)" if left > 0 else "Expired — connect again"))
    try:
        page = g.get(f"{meta.ig_user_path()}/media", fields="id,media_type,media_product_type", limit=25)
        kinds: dict[str, int] = {}
        for m in page.get("data") or []:
            k = "clip" if (m.get("media_product_type") == "REELS" or m.get("media_type") == "VIDEO") else "post"
            kinds[k] = kinds.get(k, 0) + 1
        checks.append(_check("Media", True, f"Latest 25: {kinds.get('post', 0)} posts, {kinds.get('clip', 0)} clips"))
    except meta.MetaError as e:
        checks.append(_check("Media", False, f"{e}" + (f" Grant {e.missing_permission}." if e.missing_permission else "")))
    if cfg.loginMode == "instagram_login":
        checks.append(_check("Stories", False, "Instagram Login cannot read stories — switch to Facebook Login to import them", optional=True))
    else:
        try:
            n = len(g.get(f"{meta.ig_user_path()}/stories", fields="id").get("data") or [])
            checks.append(_check("Stories", True, f"{n} live now"))
        except meta.MetaError as e:
            checks.append(_check("Stories", False, f"{e}" + (f" Grant {e.missing_permission}." if e.missing_permission else ""), optional=True))
    if g.usage.percent:
        checks.append(_check("Rate limit", g.usage.percent < meta.BACKOFF_PERCENT, f"{g.usage.percent}% of the hourly allowance used", optional=True))
    return _result(checks)


def test_whatsapp(params: dict) -> dict:
    from social import meta
    from social.whatsapp import send_test

    cfg = settings_service.get("social.whatsapp")
    if not cfg.accessToken or not cfg.phoneNumberId:
        return _result([_check("Credentials", False, "Enter the Phone number ID and the System User access token")])
    g = meta.whatsapp_graph()
    checks = []
    try:
        ph = g.get(cfg.phoneNumberId, fields="display_phone_number,verified_name,quality_rating")
        checks.append(_check("Phone number", True, f"{ph.get('verified_name') or ''} {ph.get('display_phone_number') or ''} · quality {ph.get('quality_rating') or 'n/a'}".strip()))
        if ph.get("display_phone_number") and ph["display_phone_number"] != cfg.displayPhone:
            settings_service.update("social.whatsapp", {"displayPhone": ph["display_phone_number"]})
    except meta.MetaError as e:
        return _result([_check("Phone number", False, f"{e}" + (f" Grant {e.missing_permission}." if e.missing_permission else ""))])
    if cfg.wabaId:
        try:
            apps = g.get(f"{cfg.wabaId}/subscribed_apps").get("data") or []
            mine = settings_service.get("meta").appId
            ok = any(str((a.get("whatsapp_business_api_data") or a).get("id")) == str(mine) for a in apps) if mine else bool(apps)
            checks.append(_check("Webhook subscription", ok, "Our app is subscribed to this WhatsApp account" if ok else "Our app isn't subscribed — subscribe the 'messages' field in the Meta console (WhatsApp → Configuration)"))
        except meta.MetaError as e:
            checks.append(_check("Webhook subscription", False, str(e), optional=True))
    else:
        checks.append(_check("Webhook subscription", False, "Add the WhatsApp Business Account ID to check the subscription", optional=True))
    checks.append(_check("Staff senders", bool(cfg.staffNumbers), f"{len(cfg.staffNumbers)} allowlisted" if cfg.staffNumbers else "Add the staff numbers allowed to post", optional=True))
    if params.get("to"):
        try:
            send_test(params["to"])
            checks.append(_check("Test message", True, "hello_world template sent"))
        except meta.MetaError as e:
            checks.append(_check("Test message", False, str(e)))
    return _result(checks)


def test_facebook(params: dict) -> dict:
    from social import meta

    cfg = settings_service.get("social.facebook")
    if not cfg.accessToken or not cfg.pageId:
        return _result([_check("Credentials", False, "Enter the Page ID and a Page access token")])
    g = meta.facebook_graph()
    checks = []
    try:
        page = g.get(cfg.pageId, fields="id,name,username,picture{url},followers_count")
        checks.append(_check("Page", True, f"{page.get('name') or cfg.pageId}" + (f" · {page['followers_count']} followers" if page.get("followers_count") is not None else "")))
        patch = {"pageName": page.get("name") or cfg.pageName, "pictureUrl": ((page.get("picture") or {}).get("data") or {}).get("url") or ""}
        settings_service.update("social.facebook", patch)
    except meta.MetaError as e:
        return _result([_check("Page", False, f"{e}" + (f" Grant {e.missing_permission}." if e.missing_permission else ""))])
    for label, path, params_, optional in (
        ("Posts", f"{cfg.pageId}/posts", {"fields": "id", "limit": 10}, False),
        ("Videos & reels", f"{cfg.pageId}/video_reels", {"fields": "id", "limit": 10}, True),
        ("Stories", f"{cfg.pageId}/stories", {}, True),
    ):
        try:
            n = len(g.get(path, **params_).get("data") or [])
            checks.append(_check(label, True, f"{n} found" if label != "Stories" else f"{n} live now"))
        except meta.MetaError as e:
            checks.append(_check(label, False, f"{e}" + (f" Grant {e.missing_permission}." if e.missing_permission else ""), optional=optional))
    if g.usage.percent:
        checks.append(_check("Rate limit", g.usage.percent < meta.BACKOFF_PERCENT, f"{g.usage.percent}% of the hourly allowance used", optional=True))
    return _result(checks)


def _test_calls(params: dict) -> dict:
    from notifications.calls import test_calls

    return test_calls(params)


TESTERS.update({"calls": _test_calls, "meta": test_meta_app, "social.instagram": test_instagram, "social.whatsapp": test_whatsapp, "social.facebook": test_facebook})


def test_monitoring(params: dict) -> dict:
    """Settings → Monitoring → Test: sends a test alert by email and SMS to the people set to receive alerts."""
    from monitoring import notify

    cfg = settings_service.get("monitoring")
    checks = [
        _check("Error tracking (API)", bool(cfg.apiDsn), "DSN set: the API and Celery report errors" if cfg.apiDsn else "Add the API project's DSN from Sentry → Settings → Client keys", optional=True),
        _check("Monitoring", cfg.enabled, "On: checks run every minute" if cfg.enabled else "Off: no checks run and nobody is alerted", optional=True),
    ]
    ok, msg = notify.email("[Test] Room Of Jeans alerts work", "This is a test alert from Admin → Settings → Monitoring. No action needed.")
    checks.append(_check("Alert email", ok, msg))
    ok, msg = notify.sms("Room Of Jeans: test alert from Admin → Settings → Monitoring. No action needed.")
    checks.append(_check("Alert SMS", ok, msg, optional=not cfg.alertPhones))
    return _result(checks)


TESTERS["monitoring"] = test_monitoring
