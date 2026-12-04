"""Instagram polling — Meta has no webhook for "new post published", so we poll on the admin's intervals."""
from __future__ import annotations

import logging
from datetime import timedelta
from typing import Any

from django.utils import timezone

from core import settings_service

from . import meta
from .models import SocialItem
from .services import classify_instagram, instagram_account, mark_deleted, upsert_instagram

logger = logging.getLogger("smartwear.social")

MAX_PER_RUN = 50
DELETED_WINDOW_DAYS = 30


def instagram_ready() -> tuple[bool, str]:
    cfg = settings_service.get("social.instagram")
    if not cfg.enabled:
        return False, "Instagram import is off"
    if not cfg.accessToken or not cfg.igUserId:
        return False, "Instagram is not connected"
    return True, ""


def _wanted(kind: str) -> bool:
    cfg = settings_service.get("social.instagram")
    return {"post": cfg.importPosts, "clip": cfg.importClips, "story": cfg.importStories}[kind]


def sync_media(graph: meta.Graph | None = None) -> dict[str, Any]:
    """Newest first, page by page, until a known id (or 50 new) — then queue downloads for the new ones."""
    from .tasks import ingest_item_task

    ok, why = instagram_ready()
    if not ok:
        return {"skipped": why}
    g = graph or meta.instagram_graph()
    acc = instagram_account()
    known = set(SocialItem.objects.filter(provider="instagram").values_list("external_id", flat=True))
    new, updated, seen = 0, 0, 0
    after = None
    try:
        while True:
            page = g.get(f"{meta.ig_user_path()}/media", fields=meta.media_fields(), limit=25, after=after)
            rows = page.get("data") or []
            stop = False
            for m in rows:
                seen += 1
                if m.get("media_product_type", "").upper() == "STORY":
                    continue  # stories come from the stories edge
                kind = classify_instagram(m)
                if not _wanted(kind):
                    continue
                if m["id"] in known:
                    upsert_instagram(acc, m)
                    updated += 1
                    stop = True  # everything older is already known; captions refresh as we pass
                    continue
                item, created = upsert_instagram(acc, m, kind=kind)
                if created:
                    new += 1
                    ingest_item_task.delay(str(item.id))
                if new >= MAX_PER_RUN:
                    stop = True
                    break
            after = ((page.get("paging") or {}).get("cursors") or {}).get("after")
            if stop or not rows or not after or not (page.get("paging") or {}).get("next") or g.throttled:
                break
        acc.last_synced_at = timezone.now()
        acc.last_error = ""
        acc.save(update_fields=["last_synced_at", "last_error", "updated_at"])
    except meta.MetaError as e:
        acc.last_error = str(e)[:1000]
        acc.save(update_fields=["last_error", "updated_at"])
        raise
    return {"new": new, "updated": updated, "seen": seen}


def sync_stories(graph: meta.Graph | None = None) -> dict[str, Any]:
    from .tasks import ingest_item_task

    ok, why = instagram_ready()
    if not ok:
        return {"skipped": why}
    cfg = settings_service.get("social.instagram")
    if not cfg.importStories:
        return {"skipped": "Stories import is off"}
    if cfg.loginMode == "instagram_login":
        # Meta serves the stories edge only to Facebook Login (instagram_basic + pages_read_engagement).
        return {"skipped": "Stories need the Facebook Login connection mode"}
    g = graph or meta.instagram_graph()
    acc = instagram_account()
    page = g.get(f"{meta.ig_user_path()}/stories", fields=meta.media_fields())
    new = 0
    live_ids = set()
    for m in page.get("data") or []:
        live_ids.add(m["id"])
        item, created = upsert_instagram(acc, m, kind="story")
        if created:
            new += 1
            ingest_item_task.delay(str(item.id))
    return {"new": new, "live": len(live_ids)}


def detect_deleted(graph: meta.Graph | None = None) -> dict[str, Any]:
    """Items from the last 30 days that Instagram no longer returns → deleted (and taken off every surface)."""
    ok, why = instagram_ready()
    if not ok:
        return {"skipped": why}
    g = graph or meta.instagram_graph()
    since = timezone.now() - timedelta(days=DELETED_WINDOW_DAYS)
    present: set[str] = set()
    after = None
    for _ in range(20):
        page = g.get(f"{meta.ig_user_path()}/media", fields="id,timestamp", limit=50, after=after)
        rows = page.get("data") or []
        present.update(r["id"] for r in rows)
        after = ((page.get("paging") or {}).get("cursors") or {}).get("after")
        oldest = rows[-1].get("timestamp") if rows else None
        if not rows or not after or not (page.get("paging") or {}).get("next") or (oldest and oldest < since.isoformat()):
            break
    gone = SocialItem.objects.filter(provider="instagram", kind__in=("post", "clip"), posted_at__gte=since).exclude(status__in=("deleted",)).exclude(external_id__in=present)
    return {"deleted": mark_deleted(gone.select_related("account"))}


def refresh_token(force: bool = False) -> dict[str, Any]:
    """Instagram Login long-lived tokens last ~60 days; refresh when < 15 days are left (token ≥ 24 h old)."""
    from datetime import datetime

    cfg = settings_service.get("social.instagram")
    if not cfg.accessToken:
        return {"skipped": "not connected"}
    if cfg.loginMode != "instagram_login":
        return {"skipped": "Facebook Login tokens (Page / System User) are managed in Meta Business settings"}
    exp = datetime.fromisoformat(cfg.tokenExpiresAt) if cfg.tokenExpiresAt else None
    if not force and exp is not None and exp - timezone.now() > timedelta(days=15):
        return {"skipped": "token is fresh", "expiresAt": cfg.tokenExpiresAt}
    g = meta.Graph(meta.IG_HOST, "")
    r = g.request("GET", f"{meta.IG_HOST}/refresh_access_token", params={"grant_type": "ig_refresh_token", "access_token": cfg.accessToken}, auth=False)
    token = r.get("access_token")
    if not token:
        raise meta.MetaError("Meta did not return a refreshed token")
    expires = (timezone.now() + timedelta(seconds=int(r.get("expires_in") or 5184000))).isoformat()
    settings_service.update("social.instagram", {"accessToken": token, "tokenExpiresAt": expires})
    return {"refreshed": True, "expiresAt": expires}
