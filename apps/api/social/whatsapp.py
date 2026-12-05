"""WhatsApp "status" for the app.

Meta offers no API to read or post WhatsApp Status. Instead, authorised staff send a photo or video to the shop's
WhatsApp Business (Cloud API) number; the `messages` webhook delivers it and it becomes a WhatsApp status item in the
Stories row (green ring, expires after `statusHours`) — or a Discover clip with #discover. Staff get a short reply.
"""
from __future__ import annotations

import logging
import re
from datetime import UTC, datetime, timedelta
from typing import Any

from django.db import IntegrityError, transaction
from django.utils import timezone

from core import settings_service

from . import meta
from .models import SocialItem, SocialItemMedia, WhatsAppInbound
from .services import parse_caption, whatsapp_account

logger = logging.getLogger("smartwear.social")


def _digits(v: str) -> str:
    return re.sub(r"\D", "", v or "")


def is_staff(sender: str, user_id: str = "") -> bool:
    """Staff are listed as E.164 numbers (+255…) or WhatsApp user ids (a sender with a username has no number)."""
    allowed = settings_service.get("social.whatsapp").staffNumbers
    nums = {_digits(a) for a in allowed if _digits(a)}
    ids = {a.strip() for a in allowed if a.strip()}
    return (bool(sender) and _digits(sender) in nums) or (bool(user_id) and user_id in ids) or (bool(sender) and sender in ids)


def handle_webhook(payload: dict) -> dict[str, int]:
    """Entry point for a verified `POST /v1/webhooks/meta/whatsapp`. Fast: records and enqueues, never downloads."""
    counts = {"queued": 0, "ignored": 0, "replied": 0}
    if payload.get("object") != "whatsapp_business_account":
        return counts
    cfg = settings_service.get("social.whatsapp")
    for entry in payload.get("entry") or []:
        for change in entry.get("changes") or []:
            if change.get("field") != "messages":
                continue
            value = change.get("value") or {}
            pnid = (value.get("metadata") or {}).get("phone_number_id")
            if cfg.phoneNumberId and pnid and pnid != cfg.phoneNumberId:
                continue
            for msg in value.get("messages") or []:
                outcome = handle_message(msg)
                counts[outcome] = counts.get(outcome, 0) + 1
    return counts


def handle_message(msg: dict) -> str:
    from .tasks import ingest_item_task

    mid = msg.get("id") or ""
    sender = msg.get("from") or msg.get("from_user_id") or ""
    user_id = msg.get("from_user_id") or ""
    mtype = msg.get("type") or ""
    if not mid:
        return "ignored"
    try:
        with transaction.atomic():
            inbound = WhatsAppInbound.objects.create(message_id=mid, sender=sender[:40], type=mtype[:16])
    except IntegrityError:
        return "duplicate"  # Meta retries deliveries; each message is handled once
    if not settings_service.get("social.whatsapp").enabled or not is_staff(sender, user_id):
        inbound.outcome, inbound.detail = "ignored", "Not an allowlisted staff sender"
        inbound.save(update_fields=["outcome", "detail", "updated_at"])
        logger.info("whatsapp message from non-staff %s ignored", meta.mask_phone(sender))
        return "ignored"
    if mtype not in ("image", "video"):
        inbound.outcome, inbound.detail = "rejected", f"Unsupported type: {mtype}"
        inbound.save(update_fields=["outcome", "detail", "updated_at"])
        reply(sender, "Send a photo or video to add it to the app. Add #discover for Discover, #draft to review it first.")
        return "replied"
    body = msg.get(mtype) or {}
    caption = body.get("caption") or ""
    cmds = parse_caption(caption)["commands"]
    cfg = settings_service.get("social.whatsapp")
    kind = "clip" if ("#discover" in cmds or "#clip" in cmds) else "story" if ("#status" in cmds or "#story" in cmds) else ("clip" if cfg.defaultKind == "discover" else "story")
    try:
        posted = datetime.fromtimestamp(int(msg.get("timestamp") or 0), tz=UTC) if msg.get("timestamp") else timezone.now()
    except (TypeError, ValueError):
        posted = timezone.now()
    posted = min(posted, timezone.now())
    item = SocialItem.objects.create(
        provider="whatsapp", external_id=mid, account=whatsapp_account(), kind=kind, status="processing", caption=caption[:4000], posted_at=posted,
        expires_at=(timezone.now() + timedelta(hours=cfg.statusHours)) if kind == "story" else None, sender=sender[:40],
        review_reason="draft" if "#draft" in cmds else "", raw={"type": mtype, "mime_type": body.get("mime_type"), "sha256": body.get("sha256"), "sentAt": posted.isoformat()},
    )
    SocialItemMedia.objects.create(item=item, sort_order=0, type="VIDEO" if mtype == "video" else "IMAGE", external_id=body.get("id") or "")
    inbound.outcome, inbound.item = "queued", item
    inbound.save(update_fields=["outcome", "item", "updated_at"])
    transaction.on_commit(lambda: ingest_item_task.delay(str(item.id)))
    return "queued"


# ------------------------------------------------------------------ media urls

def refresh_urls(item: SocialItem) -> None:
    """Temporary links expire within minutes: ask Meta for fresh ones right before each download attempt."""
    pending = list(item.media.filter(media__isnull=True))
    if not pending:
        return
    if item.provider == "whatsapp":
        g = meta.whatsapp_graph()
        for sm in pending:
            if not sm.external_id:
                continue
            r = g.get(sm.external_id)  # {url, mime_type, sha256, file_size, id}
            if r.get("url"):
                sm.source_url = r["url"]
                sm.save(update_fields=["source_url"])
        return
    if item.provider == "facebook":
        from .facebook import refresh_urls as fb_refresh

        fb_refresh(item)
        return
    from .services import _slides

    g = meta.instagram_graph()
    r = g.get(item.external_id, fields=meta.media_fields())
    fresh = {s["external_id"]: s["url"] for s in _slides(r)}
    for sm in pending:
        if fresh.get(sm.external_id):
            sm.source_url = fresh[sm.external_id]
            sm.save(update_fields=["source_url"])


def media_bearer(item: SocialItem) -> str | None:
    """WhatsApp media downloads need the bearer token; Instagram CDN links are pre-signed."""
    return settings_service.get("social.whatsapp").accessToken if item.provider == "whatsapp" else None


# ------------------------------------------------------------------ replies

def reply(to: str, text: str) -> bool:
    """Free text is allowed: the staff member messaged first, which opens the 24 h service window."""
    cfg = settings_service.get("social.whatsapp")
    if not (cfg.replyConfirmations and cfg.phoneNumberId and cfg.accessToken and to):
        return False
    try:
        meta.whatsapp_graph().post(f"{cfg.phoneNumberId}/messages", {"messaging_product": "whatsapp", "recipient_type": "individual", "to": to, "type": "text", "text": {"preview_url": False, "body": text[:1000]}})
        return True
    except meta.MetaError as e:
        logger.warning("whatsapp reply to %s failed: %s", meta.mask_phone(to), e)
        return False


def _local(dt) -> str:
    return timezone.localtime(dt).strftime("%H:%M")


def confirm_success(item: SocialItem) -> None:
    if item.provider != "whatsapp" or not item.sender:
        return
    msg = {
        ("story", "live"): f"Added to Stories · expires {_local(item.expires_at)}" if item.expires_at else "Added to Stories",
        ("clip", "live"): "Added to Discover",
    }.get((item.kind, item.status))
    if msg is None:
        msg = {"pending": "Saved — it will show once it's approved in Admin → Social", "hidden": "Saved but hidden (#noapp)", "expired": "Saved, but it has already expired"}.get(item.status)
    if msg:
        reply(item.sender, msg)
    WhatsAppInbound.objects.filter(item=item).update(outcome=item.status, detail=(msg or "")[:300])


def confirm_failure(item: SocialItem, reason: str) -> None:
    if item.provider != "whatsapp" or not item.sender:
        return
    reply(item.sender, f"Couldn't add that: {reason}"[:300])
    WhatsAppInbound.objects.filter(item=item).update(outcome="failed", detail=reason[:300])


def send_test(to: str) -> dict[str, Any]:
    """Admin 'Send test message': the hello_world template (free text needs an open service window)."""
    cfg = settings_service.get("social.whatsapp")
    return meta.whatsapp_graph().post(f"{cfg.phoneNumberId}/messages", {"messaging_product": "whatsapp", "to": _digits(to), "type": "template", "template": {"name": "hello_world", "language": {"code": "en_US"}}})
