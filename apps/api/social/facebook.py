"""Facebook Page polling: posts → Home posts rail, videos + reels → Discover clips, Page stories → the Stories row.

Like Instagram there is no "new post" webhook we rely on: we poll on the admin's intervals, newest first, stopping at
the first known item. Media links in the listings are temporary (and photos are scaled previews), so the full-size
file is looked up by id right before every download (`refresh_urls`).
"""
from __future__ import annotations

import logging
from datetime import timedelta
from typing import Any

from django.utils import timezone

from core import settings_service

from . import meta
from .models import SocialItem
from .services import facebook_account, fb_post_kind, mark_deleted, upsert_facebook

logger = logging.getLogger("smartwear.social")

MAX_PER_RUN = 50
DELETED_WINDOW_DAYS = 30


def ready() -> tuple[bool, str]:
    cfg = settings_service.get("social.facebook")
    if not cfg.enabled:
        return False, "Facebook import is off"
    if not cfg.accessToken or not cfg.pageId:
        return False, "Facebook is not connected"
    return True, ""


def _walk(g: meta.Graph, path: str, fields: str | None, known: set[str], handle) -> tuple[int, int]:
    """Page through an edge newest-first; `handle(row)` returns (created?, counted?). Stops at a known id or 50 new."""
    new = updated = 0
    after = None
    while True:
        page = g.get(path, fields=fields, limit=25, after=after)
        rows = page.get("data") or []
        stop = False
        for row in rows:
            rid = str(row.get("id") or "")
            if rid in known:
                handle(row)
                updated += 1
                stop = True  # everything older is known; captions refresh as we pass
                continue
            created = handle(row)
            if created:
                new += 1
            if new >= MAX_PER_RUN:
                stop = True
                break
        paging = page.get("paging") or {}
        after = (paging.get("cursors") or {}).get("after")
        if stop or not rows or not after or not paging.get("next") or g.throttled:
            break
    return new, updated


def sync_media(graph: meta.Graph | None = None) -> dict[str, Any]:
    """Posts (photos / albums) and, when clips are wanted, uploaded videos + reels."""
    from .tasks import ingest_item_task

    ok, why = ready()
    if not ok:
        return {"skipped": why}
    cfg = settings_service.get("social.facebook")
    g = graph or meta.facebook_graph()
    acc = facebook_account()
    known = set(SocialItem.objects.filter(provider="facebook").values_list("external_id", flat=True))
    out: dict[str, Any] = {}
    try:
        if cfg.importPosts:

            def post(row: dict) -> bool:
                kind = fb_post_kind(row)
                if kind is None:
                    return False
                item, created = upsert_facebook(acc, row, kind=kind)
                if created:
                    ingest_item_task.delay(str(item.id))
                return created

            out["posts"] = dict(zip(("new", "updated"), _walk(g, f"{cfg.pageId}/posts", meta.FB_POST_FIELDS, known, post), strict=True))
        if cfg.importClips:
            seen: set[str] = set()

            def clip(row: dict) -> bool:
                if row["id"] in seen:  # a reel is also an uploaded video
                    return False
                seen.add(row["id"])
                item, created = upsert_facebook(acc, row, kind="clip")
                if created:
                    ingest_item_task.delay(str(item.id))
                return created

            reels = _walk(g, f"{cfg.pageId}/video_reels", meta.FB_VIDEO_FIELDS, known, clip)
            videos = _walk(g, f"{cfg.pageId}/videos", meta.FB_VIDEO_FIELDS, known | seen, clip)
            out["clips"] = {"new": reels[0] + videos[0], "updated": reels[1] + videos[1]}
        acc.last_synced_at = timezone.now()
        acc.last_error = ""
        acc.save(update_fields=["last_synced_at", "last_error", "updated_at"])
    except meta.MetaError as e:
        acc.last_error = str(e)[:1000]
        acc.save(update_fields=["last_error", "updated_at"])
        raise
    return out


def sync_stories(graph: meta.Graph | None = None) -> dict[str, Any]:
    from .tasks import ingest_item_task

    ok, why = ready()
    if not ok:
        return {"skipped": why}
    cfg = settings_service.get("social.facebook")
    if not cfg.importStories:
        return {"skipped": "Stories import is off"}
    g = graph or meta.facebook_graph()
    acc = facebook_account()
    new = live = 0
    for st in g.get(f"{cfg.pageId}/stories").get("data") or []:
        if (st.get("status") or "PUBLISHED").upper() != "PUBLISHED" or not st.get("media_id"):
            continue
        live += 1
        item, created = upsert_facebook(acc, st, kind="story")
        if created:
            new += 1
            ingest_item_task.delay(str(item.id))
    return {"new": new, "live": live}


def detect_deleted(graph: meta.Graph | None = None) -> dict[str, Any]:
    """Posts and clips from the last 30 days the Page no longer returns → deleted (and off every surface)."""
    ok, why = ready()
    if not ok:
        return {"skipped": why}
    cfg = settings_service.get("social.facebook")
    g = graph or meta.facebook_graph()
    since = timezone.now() - timedelta(days=DELETED_WINDOW_DAYS)
    present: set[str] = set()
    for edge in ("posts", "video_reels", "videos"):
        after = None
        for _ in range(20):
            page = g.get(f"{cfg.pageId}/{edge}", fields="id,created_time", limit=50, after=after)
            rows = page.get("data") or []
            present.update(str(r["id"]) for r in rows)
            paging = page.get("paging") or {}
            after = (paging.get("cursors") or {}).get("after")
            oldest = rows[-1].get("created_time") if rows else None
            if not rows or not after or not paging.get("next") or (oldest and oldest < since.isoformat()):
                break
    gone = SocialItem.objects.filter(provider="facebook", kind__in=("post", "clip"), posted_at__gte=since).exclude(status="deleted").exclude(external_id__in=present)
    return {"deleted": mark_deleted(gone.select_related("account"))}


def refresh_urls(item: SocialItem) -> None:
    """Full-size, fresh links by id: photos → the largest of `images`, videos → `source`."""
    g = meta.facebook_graph()
    for sm in item.media.filter(media__isnull=True):
        if not sm.external_id:
            continue
        try:
            if sm.type == "VIDEO":
                r = g.get(sm.external_id, fields="source,picture")
                url = r.get("source") or ""
            else:
                r = g.get(sm.external_id, fields="images")
                imgs = sorted(r.get("images") or [], key=lambda x: int(x.get("width") or 0), reverse=True)
                url = (imgs[0].get("source") if imgs else "") or ""
        except meta.MetaError as e:
            logger.info("facebook media %s lookup failed (%s); keeping the listed link", sm.external_id, e)
            continue
        if url and url != sm.source_url:
            sm.source_url = url
            sm.save(update_fields=["source_url"])
