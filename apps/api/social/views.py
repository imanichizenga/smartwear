from __future__ import annotations

import json
import logging
import secrets
from datetime import timedelta
from urllib.parse import urlencode

from django.conf import settings as dj_settings
from django.db.models import Count, Q
from django.http import HttpResponse, HttpResponseRedirect
from django.utils import timezone
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import AdminPerm
from catalog.services.viewer import locale_of, request_user
from core import settings_service
from core.audit import audit
from core.exceptions import ApiError
from core.media_urls import media_out
from core.pagination import keyset, page_params

from . import meta, services
from .models import SocialAccount, SocialItem, SocialItemProduct, WhatsAppInbound

logger = logging.getLogger("smartwear.social")


def webhook_urls() -> dict[str, str]:
    base = dj_settings.PUBLIC_API_URL.rstrip("/")
    return {"whatsapp": f"{base}/v1/webhooks/meta/whatsapp", "instagram": f"{base}/v1/webhooks/meta/instagram", "oauthRedirect": f"{base}/v1/social/instagram/oauth/callback"}


# ================================================================== webhooks

class _MetaWebhook(APIView):
    """GET = Meta's verification handshake; POST = signed deliveries (X-Hub-Signature-256 over the raw body)."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request):
        q = request.query_params
        if q.get("hub.mode") == "subscribe" and meta.verify_token_ok(q.get("hub.verify_token")):
            return HttpResponse(q.get("hub.challenge", ""), content_type="text/plain")
        return HttpResponse("Verification failed", status=403, content_type="text/plain")

    def _verified_payload(self, request) -> dict:
        raw = request.body
        if not meta.verify_signature(raw, request.headers.get("X-Hub-Signature-256")):
            raise ApiError.forbidden("Bad signature")
        try:
            return json.loads(raw or b"{}")
        except ValueError as e:
            raise ApiError.bad_request("Invalid JSON") from e


class WhatsAppWebhookView(_MetaWebhook):
    def post(self, request):
        from .whatsapp import handle_webhook

        payload = self._verified_payload(request)
        return Response({"ok": True, **handle_webhook(payload)})


class InstagramWebhookView(_MetaWebhook):
    def post(self, request):
        """Optional: `story_insights` arrives when a story ends — expire it now instead of waiting for the clock."""
        payload = self._verified_payload(request)
        n = 0
        for entry in payload.get("entry") or []:
            for change in entry.get("changes") or []:
                if change.get("field") != "story_insights":
                    continue
                mid = str((change.get("value") or {}).get("media_id") or "")
                for item in SocialItem.objects.filter(provider="instagram", kind="story", external_id=mid).exclude(status__in=("expired", "deleted")):
                    item.expires_at = min(item.expires_at or timezone.now(), timezone.now())
                    item.save(update_fields=["expires_at", "updated_at"])
                    services.set_status(item, "expired")
                    n += 1
        return Response({"ok": True, "expired": n})


# ================================================================== public

class PostsView(APIView):
    """`GET /v1/social/posts` — the Posts page grid (newest first, cursor paging)."""

    permission_classes = [AllowAny]

    def get(self, request):
        cursor, limit = page_params(request, 18, 48)
        rows, nxt = keyset(services.live_posts(), ["-posted_at", "-id"], cursor, limit)
        acc = services.instagram_account()
        return Response({"items": services.posts_payload(rows, request_user(request), locale_of(request)), "nextCursor": nxt, "account": services.account_out(acc)})


class PostView(APIView):
    permission_classes = [AllowAny]

    def get(self, request, pid):
        item = services.live_posts().filter(id=pid).first()
        if item is None:
            raise ApiError.not_found("Post")
        user, locale = request_user(request), locale_of(request)
        more = services.live_posts().exclude(id=item.id).filter(posted_at__lte=item.posted_at)[:6]
        more = list(more) or list(services.live_posts().exclude(id=item.id)[:6])
        return Response({**services.posts_payload([item], user, locale)[0], "more": services.posts_payload(more, user, locale, compact=True)})


# ================================================================== OAuth (Connect Instagram)

_STATE_KEY = "sw:social:oauth:{state}"


class InstagramConnectView(APIView):
    """Admin → Settings → Instagram → Connect: returns the authorize URL (state kept in Redis for 15 min)."""

    permission_classes = [AdminPerm("settings.manage")]

    def post(self, request):
        app = settings_service.get("meta")
        cfg = settings_service.get("social.instagram")
        if not app.appId or not app.appSecret:
            raise ApiError.bad_request("Fill in the Meta App ID and App secret first")
        state = secrets.token_urlsafe(24)
        settings_service.redis_client().set(_STATE_KEY.format(state=state), json.dumps({"admin": str(request.user.admin.id), "mode": cfg.loginMode}), ex=900)
        redirect_uri = webhook_urls()["oauthRedirect"]
        if cfg.loginMode == "instagram_login":
            url = f"{meta.IG_AUTHORIZE}?" + urlencode({"client_id": app.appId, "redirect_uri": redirect_uri, "response_type": "code", "scope": meta.IG_SCOPES, "state": state})
        else:
            url = meta.FB_AUTHORIZE.format(version=app.graphApiVersion) + "?" + urlencode({"client_id": app.appId, "redirect_uri": redirect_uri, "response_type": "code", "scope": meta.FB_SCOPES, "state": state})
        audit("social.instagram.connect_start", "setting", "social.instagram", request=request)
        return Response({"url": url, "redirectUri": redirect_uri})


class InstagramOAuthCallbackView(APIView):
    """Meta redirects the admin's browser here; we exchange the code server-side and go back to the settings page."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request):
        admin_url = settings_service.get("branding").adminUrl.rstrip("/")
        back = f"{admin_url}/settings/social.instagram?"  # MetaPanel reads ?connect=ok|error&reason=…
        q = request.query_params
        raw = settings_service.redis_client().getdel(_STATE_KEY.format(state=q.get("state", ""))) if q.get("state") else None
        if not raw:
            return HttpResponseRedirect(f"{back}connect=error&reason=expired")
        if q.get("error") or not q.get("code"):
            return HttpResponseRedirect(f"{back}connect=error&reason={q.get('error_reason') or 'denied'}")
        try:
            patch = exchange_code(q["code"], json.loads(raw)["mode"])
        except meta.MetaError as e:
            logger.warning("instagram oauth exchange failed: %s", e)
            return HttpResponseRedirect(f"{back}connect=error&reason=exchange")
        settings_service.update("social.instagram", patch)
        audit("social.instagram.connected", "setting", "social.instagram", meta={"igUserId": patch.get("igUserId")})
        return HttpResponseRedirect(f"{back}connect=ok")


def exchange_code(code: str, mode: str) -> dict:
    app = settings_service.get("meta")
    redirect_uri = webhook_urls()["oauthRedirect"]
    g = meta.Graph(meta.IG_HOST, "")
    if mode == "instagram_login":
        # code → short-lived (1 h) → long-lived (~60 days)
        import httpx

        r = httpx.post(meta.IG_TOKEN, data={"client_id": app.appId, "client_secret": app.appSecret, "grant_type": "authorization_code", "redirect_uri": redirect_uri, "code": code}, timeout=20)
        meta._raise_for(r)
        body = r.json()
        row = (body.get("data") or [body])[0]
        short, user_id = row.get("access_token"), str(row.get("user_id") or "")
        ll = g.request("GET", f"{meta.IG_HOST}/access_token", params={"grant_type": "ig_exchange_token", "client_secret": app.appSecret, "access_token": short}, auth=False)
        token = ll.get("access_token") or short
        expires = (timezone.now() + timedelta(seconds=int(ll.get("expires_in") or 3600))).isoformat()
        prof = meta.Graph(meta.IG_HOST, token).get("me", fields="user_id,username,profile_picture_url")
        return {"accessToken": token, "tokenExpiresAt": expires, "igUserId": str(prof.get("user_id") or prof.get("id") or user_id), "username": prof.get("username") or "", "profilePictureUrl": prof.get("profile_picture_url") or ""}
    # Facebook Login for Business: code → user token → long-lived user token → Page token + linked IG account
    fb = meta.Graph(meta.FB_HOST, "")
    r = fb.request("GET", "oauth/access_token", params={"client_id": app.appId, "client_secret": app.appSecret, "redirect_uri": redirect_uri, "code": code}, auth=False)
    ll = fb.request("GET", "oauth/access_token", params={"grant_type": "fb_exchange_token", "client_id": app.appId, "client_secret": app.appSecret, "fb_exchange_token": r.get("access_token")}, auth=False)
    user = meta.Graph(meta.FB_HOST, ll.get("access_token") or r.get("access_token"))
    pages = user.get("me/accounts", fields="id,name,access_token,instagram_business_account{id,username,profile_picture_url}").get("data") or []
    page = next((p for p in pages if p.get("instagram_business_account")), None)
    if page is None:
        raise meta.MetaError("None of your Facebook Pages has an Instagram business account linked")
    ig = page["instagram_business_account"]
    return {"accessToken": page.get("access_token"), "tokenExpiresAt": None, "pageId": page["id"], "igUserId": ig["id"], "username": ig.get("username") or "", "profilePictureUrl": ig.get("profile_picture_url") or ""}


class RegenerateVerifyTokenView(APIView):
    permission_classes = [AdminPerm("settings.manage")]

    def post(self, request):
        settings_service.update("meta", {"webhookVerifyToken": secrets.token_urlsafe(24)}, admin=request.user.admin, request=request)
        return Response({"ok": True, "value": settings_service.get("meta").webhookVerifyToken})


class MetaInfoView(APIView):
    """Callback URLs (copy buttons) for the integrations page."""

    permission_classes = [AdminPerm("settings.view")]

    def get(self, request):
        return Response(webhook_urls())


# ================================================================== admin: Social page

def _item_admin_out(it: SocialItem) -> dict:
    first = next((r.media for r in it.media.all() if r.media_id and r.media), None)
    return {
        "id": str(it.id), "provider": it.provider, "kind": it.kind, "status": it.status, "caption": it.caption or None, "captionOverride": it.caption_override or None,
        "permalink": it.permalink or None, "postedAt": it.posted_at.isoformat(), "expiresAt": it.expires_at.isoformat() if it.expires_at else None,
        "thumb": media_out(first) if first else None, "slideCount": len(it.media.all()), "hasVideo": any(r.type == "VIDEO" for r in it.media.all()),
        "sender": meta.mask_phone(it.sender) if it.sender else None, "error": it.error or None, "reviewReason": it.review_reason or None,
        "products": [{"productId": str(p.product_id), "title": p.product.title, "source": p.source, "x": p.x, "y": p.y} for p in it.products.all()],
        "account": services.account_out(it.account),
    }


def _admin_qs():
    return SocialItem.objects.select_related("account", "account__avatar").prefetch_related("media__media", "products__product")


def _next_sync(key: str) -> str | None:
    try:
        ttl = settings_service.redis_client().ttl(f"sw:social:due:{key}")
    except Exception:  # noqa: BLE001
        return None
    return (timezone.now() + timedelta(seconds=ttl)).isoformat() if ttl and ttl > 0 else None


class AdminSocialOverviewView(APIView):
    permission_classes = [AdminPerm("marketing.manage")]

    def get(self, request):
        ig, wa, fb = settings_service.get("social.instagram"), settings_service.get("social.whatsapp"), settings_service.get("social.facebook")
        counts = {f"{r['kind']}:{r['status']}": r["n"] for r in SocialItem.objects.values("kind", "status").annotate(n=Count("id"))}
        by_kind = {k: sum(v for key, v in counts.items() if key.startswith(k + ":") and not key.endswith((":deleted", ":expired"))) for k in ("story", "post", "clip")}
        accounts = []
        for acc in SocialAccount.objects.select_related("avatar").order_by("provider"):
            accounts.append({**services.account_out(acc), "id": str(acc.id), "lastSyncedAt": acc.last_synced_at.isoformat() if acc.last_synced_at else None, "lastError": acc.last_error or None,
                             "nextSyncAt": {"instagram": _next_sync("ig-media"), "facebook": _next_sync("fb-media")}.get(acc.provider)})
        return Response({
            "instagram": {"enabled": ig.enabled, "connected": bool(ig.accessToken and ig.igUserId), "username": ig.username or None, "loginMode": ig.loginMode, "storiesSupported": ig.loginMode == "facebook_login", "tokenExpiresAt": ig.tokenExpiresAt},
            "facebook": {"enabled": fb.enabled, "connected": bool(fb.accessToken and fb.pageId), "pageName": fb.pageName or None},
            "whatsapp": {"enabled": wa.enabled, "connected": bool(wa.accessToken and wa.phoneNumberId), "displayPhone": wa.displayPhone or None, "staffNumbers": [meta.mask_phone(n) for n in wa.staffNumbers], "statusHours": wa.statusHours},
            "accounts": accounts, "counts": by_kind, "review": sum(v for k, v in counts.items() if k.endswith(":pending")), "failed": sum(v for k, v in counts.items() if k.endswith(":failed")),
        })


class AdminSocialItemsView(APIView):
    permission_classes = [AdminPerm("marketing.manage")]

    def get(self, request):
        q = request.query_params
        qs = _admin_qs()
        if q.get("kind"):
            qs = qs.filter(kind=q["kind"])
        if q.get("status"):
            qs = qs.filter(status__in=q["status"].split(","))
        else:
            qs = qs.exclude(status="deleted")
        if q.get("provider"):
            qs = qs.filter(provider=q["provider"])
        if q.get("q"):
            qs = qs.filter(Q(caption__icontains=q["q"]) | Q(caption_override__icontains=q["q"]))
        if q.get("since"):
            qs = qs.filter(posted_at__gte=q["since"])
        cursor, limit = page_params(request, 30, 100)
        rows, nxt = keyset(qs, ["-posted_at", "-id"], cursor, limit)
        return Response({"items": [_item_admin_out(r) for r in rows], "nextCursor": nxt})


class AdminSocialItemView(APIView):
    permission_classes = [AdminPerm("marketing.manage")]

    def patch(self, request, iid):
        item = _admin_qs().filter(id=iid).first()
        if item is None:
            raise ApiError.not_found("Item")
        d = request.data or {}
        before = {"status": item.status, "kind": item.kind, "captionOverride": item.caption_override}
        if "captionOverride" in d:
            item.caption_override = (d.get("captionOverride") or "")[:4000]
            item.save(update_fields=["caption_override", "updated_at"])
        if "products" in d:
            SocialItemProduct.objects.filter(item=item).delete()
            for n, p in enumerate(d["products"] or []):
                SocialItemProduct.objects.create(item=item, product_id=p["productId"], source=p.get("source") or "manual", x=p.get("x"), y=p.get("y"), sort_order=n)
        if d.get("kind"):
            services.change_kind(item, d["kind"])
        if d.get("status") in ("live", "hidden"):
            if item.status in ("processing", "failed", "deleted"):
                raise ApiError.bad_request("This item isn't ready to publish")
            services.set_status(item, d["status"])
        else:
            services.apply_surfaces(item)
        audit("social.item.update", "social_item", str(item.id), request=request, before=before, after={"status": item.status, "kind": item.kind, "captionOverride": item.caption_override, "products": len(d.get("products") or [])})
        return Response(_item_admin_out(_admin_qs().get(id=item.id)))


class AdminSocialRetryView(APIView):
    permission_classes = [AdminPerm("marketing.manage")]

    def post(self, request, iid):
        from .tasks import ingest_item_task

        item = SocialItem.objects.filter(id=iid).first()
        if item is None:
            raise ApiError.not_found("Item")
        if item.status != "failed":
            raise ApiError.bad_request("Only failed items can be retried")
        item.status, item.error = "processing", ""
        item.save(update_fields=["status", "error", "updated_at"])
        ingest_item_task.delay(str(item.id))
        audit("social.item.retry", "social_item", str(item.id), request=request)
        return Response({"ok": True})


class AdminSocialImportView(APIView):
    """'Import now': run the Instagram and Facebook syncs right away (also clears the poll timers)."""

    permission_classes = [AdminPerm("marketing.manage")]

    def post(self, request):
        from . import facebook
        from .sync import sync_media, sync_stories

        try:
            settings_service.redis_client().delete("sw:social:due:ig-media", "sw:social:due:ig-stories", "sw:social:due:fb-media", "sw:social:due:fb-stories")
        except Exception as e:  # noqa: BLE001
            logger.warning("could not reset social poll timers: %s", e)
        provider = (request.data or {}).get("provider")  # none → every connected source
        out: dict = {}
        try:
            if provider in (None, "instagram"):
                out["media"] = sync_media()
                out["stories"] = sync_stories()
            if provider in (None, "facebook"):
                out["facebook"] = {"media": facebook.sync_media(), "stories": facebook.sync_stories()}
        except meta.MetaError as e:
            raise ApiError.bad_request(str(e)) from e
        audit("social.import", "social", provider or "all", request=request, meta=out)
        return Response(out)


class AdminWhatsAppView(APIView):
    permission_classes = [AdminPerm("marketing.manage")]

    def get(self, request):
        rows = WhatsAppInbound.objects.order_by("-created_at")[:50]
        return Response({"items": [{"id": r.id, "sender": meta.mask_phone(r.sender), "type": r.type, "outcome": r.outcome, "detail": r.detail or None, "itemId": str(r.item_id) if r.item_id else None, "receivedAt": r.created_at.isoformat()} for r in rows]})


class AdminWhatsAppStatusView(APIView):
    """'New WhatsApp status' upload fallback: an already-uploaded Media becomes a WhatsApp status (or clip)."""

    permission_classes = [AdminPerm("marketing.manage")]

    def post(self, request):
        from media.models import Media

        d = request.data or {}
        m = Media.objects.filter(id=d.get("mediaId"), deleted_at__isnull=True).first()
        if m is None:
            raise ApiError.bad_request("Upload a photo or video first")
        kind = "clip" if d.get("kind") == "clip" else "story"
        cfg = settings_service.get("social.whatsapp")
        now = timezone.now()
        item = SocialItem.objects.create(provider="whatsapp", external_id=f"admin-{secrets.token_hex(8)}", account=services.whatsapp_account(), kind=kind, status="processing",
                                         caption=(d.get("caption") or "")[:4000], posted_at=now, expires_at=now + timedelta(hours=cfg.statusHours) if kind == "story" else None,
                                         review_reason="draft" if d.get("draft") else "")
        item.media.create(media=m, type=m.type, sort_order=0)
        services.finalize(item)
        audit("social.whatsapp.upload", "social_item", str(item.id), request=request, meta={"kind": kind})
        return Response(_item_admin_out(_admin_qs().get(id=item.id)), status=201)


class AdminWhatsAppTestMessageView(APIView):
    permission_classes = [AdminPerm("settings.manage")]

    def post(self, request):
        from .whatsapp import send_test

        to = (request.data or {}).get("to") or ""
        if len(to.strip()) < 8:
            raise ApiError.bad_request("Enter the phone number to send to")
        try:
            r = send_test(to)
        except meta.MetaError as e:
            raise ApiError.bad_request(str(e)) from e
        audit("social.whatsapp.test_message", "setting", "social.whatsapp", request=request, meta={"to": meta.mask_phone(to)})
        return Response({"ok": True, "messageId": ((r.get("messages") or [{}])[0]).get("id")})
