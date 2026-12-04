"""Social items → the app's existing surfaces.

  story (Instagram story / WhatsApp status) → StoryItem under the account's system Story (ring colour by source)
  clip  (Reels, videos)                      → Look in Discover
  post  (image / carousel + caption)         → Home "posts" section + /post/<id> (served from SocialItem)

Everything here is idempotent: re-running a sync updates captions and statuses, never duplicates.
"""
from __future__ import annotations

import logging
import re
from datetime import UTC, datetime, timedelta
from typing import Any

from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from django.utils.dateparse import parse_datetime

from core import settings_service
from core.media_urls import media_out

from .models import SocialAccount, SocialItem, SocialItemMedia, SocialItemProduct

logger = logging.getLogger("smartwear.social")

STORY_HOURS = 24
SURFACE_STATUSES = ("live",)


# ------------------------------------------------------------------ accounts

def instagram_account() -> SocialAccount | None:
    cfg = settings_service.get("social.instagram")
    if not cfg.igUserId:
        return SocialAccount.objects.filter(provider="instagram").order_by("-updated_at").first()
    acc, _ = SocialAccount.objects.get_or_create(provider="instagram", external_id=cfg.igUserId, defaults={"handle": cfg.username})
    if cfg.username and acc.handle != cfg.username:
        acc.handle = cfg.username
        acc.save(update_fields=["handle", "updated_at"])
    return acc


def whatsapp_account() -> SocialAccount:
    cfg = settings_service.get("social.whatsapp")
    acc, _ = SocialAccount.objects.get_or_create(provider="whatsapp", external_id=cfg.phoneNumberId or "whatsapp", defaults={"handle": cfg.displayPhone, "display_name": "WhatsApp"})
    return acc


def account_out(acc: SocialAccount | None) -> dict | None:
    if acc is None:
        return None
    return {"provider": acc.provider, "handle": acc.handle or None, "name": acc.display_name or ("WhatsApp" if acc.provider == "whatsapp" else acc.handle) or None, "avatar": media_out(acc.avatar) if acc.avatar_id else None}


# ------------------------------------------------------------------ captions

HASHTAG_RE = re.compile(r"(?<!\w)#[\wÀ-ɏ]+", re.U)


def _code_re() -> re.Pattern:
    try:
        return re.compile(settings_service.get("social.instagram").productCodePattern, re.I)
    except re.error:
        return re.compile(r"#?ROJ-?(\d{3,6})", re.I)


def parse_caption(text: str) -> dict[str, Any]:
    """skip (the opt-out hashtag), product codes, the caption to show (codes and the opt-out tag removed), and
    WhatsApp commands (#status / #discover / #draft)."""
    text = text or ""
    skip_tag = (settings_service.get("social.instagram").skipHashtag or "").strip().lower()
    words = {w.lower() for w in HASHTAG_RE.findall(text)}
    codes = []
    for m in _code_re().finditer(text):
        code = m.group(0).lstrip("#").upper()
        if code not in codes:
            codes.append(code)
    shown = _code_re().sub("", text)
    commands = {c for c in ("#status", "#discover", "#draft", "#clip", "#story") if c in words}
    for c in commands | ({skip_tag} if skip_tag else set()):
        shown = re.sub(re.escape(c) + r"(?!\w)", "", shown, flags=re.I)
    shown = re.sub(r"[ \t]{2,}", " ", shown).strip()
    return {"skip": bool(skip_tag) and skip_tag in words, "codes": codes, "caption": shown, "commands": commands}


def products_for_codes(codes: list[str]) -> list:
    """`ROJ0142` / `ROJ-0142` → products whose variant SKU (or barcode) is that code, or starts with it plus '-'."""
    from catalog.models import Product

    out = []
    for code in codes:
        bare = code.replace("-", "")
        forms = {code, bare}
        m = re.match(r"([A-Z]+)(\d+)$", bare)
        if m:
            forms.add(f"{m.group(1)}-{m.group(2)}")
        q = Q()
        for f in forms:
            q |= Q(variants__sku__iexact=f) | Q(variants__sku__istartswith=f + "-") | Q(variants__barcode__iexact=f)
        p = Product.objects.filter(q, deleted_at__isnull=True).distinct().first()
        if p and p not in out:
            out.append(p)
    return out


def tag_from_caption(item: SocialItem) -> None:
    parsed = parse_caption(item.caption)
    keep_manual = set(item.products.filter(source="manual").values_list("product_id", flat=True))
    item.products.filter(source="code").delete()
    for n, p in enumerate(products_for_codes(parsed["codes"])):
        if p.id not in keep_manual:
            SocialItemProduct.objects.get_or_create(item=item, product=p, defaults={"source": "code", "sort_order": n})


# ------------------------------------------------------------------ instagram → items

def classify_instagram(m: dict) -> str:
    """REELS / VIDEO → clip; IMAGE / CAROUSEL_ALBUM → post (video children stay as video slides); STORY → story."""
    product = (m.get("media_product_type") or "").upper()
    mtype = (m.get("media_type") or "").upper()
    if product == "STORY":
        return "story"
    if product == "REELS" or mtype == "VIDEO":
        return "clip"
    return "post"


def _ts(v: str | None) -> datetime:
    dt = parse_datetime(v or "") if v else None
    if dt is None:
        return timezone.now()
    return dt if timezone.is_aware(dt) else timezone.make_aware(dt, UTC)


def _slides(m: dict) -> list[dict]:
    """[{external_id, type, url}] — carousel children in order, else the media itself. Video → its file (poster comes
    from our pipeline); a video Meta withholds (copyrighted audio) falls back to its thumbnail as a still."""
    kids = ((m.get("children") or {}).get("data")) or []
    rows = kids if kids else [m]
    out = []
    for c in rows:
        t = (c.get("media_type") or "IMAGE").upper()
        if t == "VIDEO":
            url = c.get("media_url") or ""
            if not url and c.get("thumbnail_url"):
                out.append({"external_id": c.get("id", ""), "type": "IMAGE", "url": c["thumbnail_url"]})
                continue
            out.append({"external_id": c.get("id", ""), "type": "VIDEO", "url": url})
        else:
            out.append({"external_id": c.get("id", ""), "type": "IMAGE", "url": c.get("media_url") or ""})
    return [s for s in out if s["url"]]


def upsert_instagram(acc: SocialAccount, m: dict, *, kind: str | None = None) -> tuple[SocialItem, bool]:
    kind = kind or classify_instagram(m)
    posted = _ts(m.get("timestamp"))
    now = timezone.now()
    item = SocialItem.objects.filter(provider="instagram", external_id=m["id"]).first()
    created = item is None
    if created:
        item = SocialItem(provider="instagram", external_id=m["id"], account=acc, kind=kind, posted_at=posted, status="processing")
        if kind == "story":
            item.expires_at = posted + timedelta(hours=STORY_HOURS)
    item.caption = (m.get("caption") or "")[:4000]
    item.permalink = (m.get("permalink") or "")[:500]
    item.raw = m
    item.last_seen_at = now
    with transaction.atomic():
        item.save()
        if created:
            SocialItemMedia.objects.bulk_create([SocialItemMedia(item=item, sort_order=i, type=s["type"], external_id=s["external_id"], source_url=s["url"]) for i, s in enumerate(_slides(m))])
        else:
            # Fresh temporary URLs for slides that have not been downloaded yet (a retry needs a live link).
            fresh = {s["external_id"]: s["url"] for s in _slides(m)}
            for sm in item.media.filter(media__isnull=True):
                if fresh.get(sm.external_id):
                    sm.source_url = fresh[sm.external_id]
                    sm.save(update_fields=["source_url"])
    if not created and item.status not in ("processing", "failed"):
        # Caption edits on Instagram: re-tag products and refresh what the app shows.
        if parse_caption(item.caption)["skip"] and item.status in ("live", "pending"):
            item.status = "hidden"
            item.review_reason = "skip_hashtag"
            item.save(update_fields=["status", "review_reason", "updated_at"])
        tag_from_caption(item)
        apply_surfaces(item)
    return item, created


# ------------------------------------------------------------------ ingest → publish

def ingest_item(item: SocialItem, *, bearer: str | None = None) -> SocialItem:
    """Download every slide not stored yet, then decide the item's status. Raises IngestError on failure (the task
    retries with backoff; the last attempt marks the item failed)."""
    from .ingest import ingest_url

    for sm in item.media.filter(media__isnull=True).order_by("sort_order"):
        purpose = "look" if item.kind == "clip" else "story"
        m = ingest_url(sm.source_url, purpose=purpose, name=f"{item.provider}-{item.external_id}-{sm.sort_order}"[:80], bearer=bearer, expect=sm.type)
        sm.media = m
        sm.type = m.type
        sm.save(update_fields=["media", "type"])
    return finalize(item)


def _auto_publish(item: SocialItem) -> bool:
    if item.provider == "whatsapp":
        return settings_service.get("social.whatsapp").autoPublish
    ap = settings_service.get("social.instagram").autoPublish
    return {"story": ap.stories, "post": ap.posts, "clip": ap.clips}[item.kind]


def finalize(item: SocialItem) -> SocialItem:
    """All media READY → live / review / hidden / expired. Anything not ready keeps the item off every surface."""
    rows = list(item.media.select_related("media"))
    if not rows:
        return mark_failed(item, "Nothing to show — the post has no photo or video Meta would share")
    if any(r.media is None or r.media.status != "READY" for r in rows):
        return item
    parsed = parse_caption(item.caption)
    if item.status in ("processing", "failed"):
        if parsed["skip"]:
            item.status, item.review_reason = "hidden", "skip_hashtag"
        elif item.review_reason == "draft" or not _auto_publish(item):
            item.status = "pending"
            item.review_reason = item.review_reason or "review"
        else:
            item.status = "live"
        if item.kind == "story" and item.expires_at and item.expires_at <= timezone.now():
            item.status = "expired"
        item.error = ""
        item.save(update_fields=["status", "review_reason", "error", "updated_at"])
    tag_from_caption(item)
    apply_surfaces(item)
    return item


def mark_failed(item: SocialItem, reason: str) -> SocialItem:
    item.status = "failed"
    item.error = reason[:1000]
    item.save(update_fields=["status", "error", "updated_at"])
    apply_surfaces(item)
    return item


def set_status(item: SocialItem, status: str) -> SocialItem:
    """Admin actions: publish / hide (and the system's expire / delete)."""
    if status == "live" and item.kind == "story" and item.expires_at and item.expires_at <= timezone.now():
        status = "expired"
    item.status = status
    if status == "live":
        item.review_reason = ""
    item.save(update_fields=["status", "review_reason", "updated_at"])
    apply_surfaces(item)
    return item


def change_kind(item: SocialItem, kind: str) -> SocialItem:
    """Fix a mis-classified video (clip ↔ post); a story stays a story."""
    if kind not in ("clip", "post") or item.kind == "story" or item.kind == kind:
        return item
    item.kind = kind
    item.save(update_fields=["kind", "updated_at"])
    apply_surfaces(item)
    return item


# ------------------------------------------------------------------ surfaces

def _first_media(item: SocialItem):
    r = item.media.select_related("media").filter(media__status="READY").order_by("sort_order").first()
    return r.media if r else None


def apply_surfaces(item: SocialItem) -> None:
    """Make Discover / Stories match the item: shown only while live (and, for stories, unexpired)."""
    from marketing.models import Look, LookProductTag, StoryItem, StoryView

    live = item.status in SURFACE_STATUSES
    media = _first_media(item) if live else None
    caption = parse_caption(item.shown_caption)["caption"]

    # ---- clip → Look
    look = Look.objects.filter(social_item=item).first()
    if item.kind == "clip" and media is not None:
        if look is None:
            look = Look(social_item=item, source=item.provider, media=media)
        look.media = media
        look.caption = caption[:220]
        look.credit = (f"@{item.account.handle}" if item.provider == "instagram" and item.account.handle else ("WhatsApp" if item.provider == "whatsapp" else ""))[:80]
        look.published = True
        look.published_at = item.posted_at
        look.save()
        tags = list(item.products.select_related("product").order_by("sort_order")[:6])
        LookProductTag.objects.filter(look=look).exclude(product_id__in=[t.product_id for t in tags]).delete()
        for n, t in enumerate(tags):
            # Evenly spaced dots unless Admin placed them: down the middle, alternating sides.
            x = t.x if t.x is not None else (0.32 if n % 2 == 0 else 0.68)
            y = t.y if t.y is not None else min(0.25 + n * 0.12, 0.85)
            LookProductTag.objects.update_or_create(look=look, product_id=t.product_id, defaults={"x": x, "y": y, "sort_order": n})
    elif look is not None:
        if item.status in ("deleted",) or item.kind != "clip":
            look.delete()
        elif look.published:
            look.published = False
            look.save(update_fields=["published", "updated_at"])

    # ---- story / status → StoryItem under the account's system Story
    si = StoryItem.objects.filter(social_item=item).first()
    unexpired = item.expires_at is None or item.expires_at > timezone.now()
    if item.kind == "story" and media is not None and unexpired:
        story = system_story(item.account, cover=media)
        is_new = si is None
        if si is None:
            si = StoryItem(story=story, social_item=item, source=item.provider, media=media)
        si.story = story
        si.media = media
        si.caption = caption[:160]
        si.expires_at = item.expires_at
        si.duration_ms = min(max(media.duration_ms or 5000, 3000), 60000) if media.type == "VIDEO" else 5000
        si.sort_order = int(item.posted_at.timestamp())
        si.save()
        if is_new:
            # Something new in the bubble: it is unseen again for everyone (the ring lights up).
            StoryView.objects.filter(story=story).delete()
        refresh_story(story)
    elif si is not None:
        story = si.story
        si.delete()
        refresh_story(story)


def system_story(acc: SocialAccount, cover=None):
    from marketing.models import Story

    story = Story.objects.filter(account=acc).first()
    title = ("WhatsApp" if acc.provider == "whatsapp" else f"@{acc.handle}" if acc.handle else "Instagram")[:40]
    if story is None:
        story = Story.objects.create(account=acc, source=acc.provider, title=title, kind="editorial", cover=acc.avatar or cover, is_active=True, sort_order=-100)
    elif story.title != title:
        story.title = title
        story.save(update_fields=["title", "updated_at"])
    return story


def refresh_story(story) -> None:
    """Cover = the account avatar (else the newest item); active only while it has live, unexpired items."""
    now = timezone.now()
    items = story.items.filter(Q(expires_at__isnull=True) | Q(expires_at__gt=now)).select_related("media")
    newest = items.order_by("-sort_order").first()
    acc = story.account
    cover_id = (acc.avatar_id if acc and acc.avatar_id else None) or (newest.media_id if newest else story.cover_id)
    active = newest is not None
    if story.cover_id != cover_id or story.is_active != active:
        story.cover_id = cover_id
        story.is_active = active
        story.save(update_fields=["cover", "is_active", "updated_at"])


def expire_due() -> int:
    """Stories / WhatsApp statuses past their time → expired, their StoryItems removed."""
    now = timezone.now()
    n = 0
    for item in SocialItem.objects.filter(kind="story", expires_at__lte=now).exclude(status__in=("expired", "deleted")).select_related("account"):
        item.status = "expired"
        item.save(update_fields=["status", "updated_at"])
        apply_surfaces(item)
        n += 1
    return n


def mark_deleted(items) -> int:
    n = 0
    for item in items:
        item.status = "deleted"
        item.save(update_fields=["status", "updated_at"])
        apply_surfaces(item)
        n += 1
    return n


# ------------------------------------------------------------------ public payloads

def _product_cards(items: list[SocialItem], user, locale: str) -> dict[str, list[dict]]:
    from catalog.services.products import card_queryset, cards
    from catalog.services.search import published
    from catalog.services.viewer import context_for_user

    ids = {p.product_id for it in items for p in it.products.all()}
    if not ids:
        return {}
    rows = list(card_queryset(published().filter(id__in=ids)))
    by = {c["id"]: c for c in cards(rows, context_for_user(user), user=user, locale=locale)}
    return {str(it.id): [by[str(p.product_id)] for p in it.products.all() if str(p.product_id) in by] for it in items}


def show_link() -> bool:
    return settings_service.get("social.instagram").showSourceLink


def post_out(item: SocialItem, products: list[dict] | None = None, *, compact: bool = False) -> dict[str, Any]:
    slides = [media_out(r.media) for r in item.media.all() if r.media_id and r.media and r.media.status == "READY"]
    out = {
        "id": str(item.id), "source": item.provider, "caption": parse_caption(item.shown_caption)["caption"] or None,
        "postedAt": item.posted_at.isoformat(), "permalink": item.permalink if (item.permalink and show_link()) else None,
        "account": account_out(item.account), "slides": slides[:1] if compact else slides, "slideCount": len(slides),
        "products": products or [],
    }
    return out


def live_posts():
    return (SocialItem.objects.filter(kind="post", status="live").select_related("account", "account__avatar")
            .prefetch_related("media__media", "products").order_by("-posted_at", "-id"))


def posts_payload(qs, user, locale: str, *, compact: bool = False) -> list[dict]:
    items = list(qs)
    cards_by = _product_cards(items, user, locale)
    return [post_out(it, cards_by.get(str(it.id)), compact=compact) for it in items if any(r.media_id for r in it.media.all())]
