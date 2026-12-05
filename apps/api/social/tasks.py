from __future__ import annotations

import logging
import time

from celery import shared_task

logger = logging.getLogger("smartwear.social")

RETRY_DELAYS = (30, 120, 600, 1800)  # seconds — then the item is marked failed with the reason


def _due(key: str, minutes: int) -> bool:
    """True once every `minutes` (Redis-coordinated across beat restarts and workers)."""
    from core import settings_service

    try:
        r = settings_service.redis_client()
        return bool(r.set(f"sw:social:due:{key}", int(time.time()), nx=True, ex=max(60, minutes * 60 - 5)))
    except Exception:  # noqa: BLE001 — Redis down: run, the sync itself is idempotent
        return True


@shared_task(ignore_result=True)
def dispatch() -> dict:
    """Every minute (beat): run each job when its admin-set interval has passed."""
    from core import settings_service

    cfg = settings_service.get("social.instagram")
    ran = {}
    if cfg.enabled and cfg.accessToken:
        if _due("ig-media", cfg.pollPostsMinutes):
            sync_instagram_media.delay()
            ran["media"] = True
        if cfg.importStories and _due("ig-stories", cfg.pollStoriesMinutes):
            sync_instagram_stories.delay()
            ran["stories"] = True
    fb = settings_service.get("social.facebook")
    if fb.enabled and fb.accessToken and fb.pageId:
        if _due("fb-media", fb.pollPostsMinutes):
            sync_facebook_media.delay()
            ran["fbMedia"] = True
        if fb.importStories and _due("fb-stories", fb.pollStoriesMinutes):
            sync_facebook_stories.delay()
            ran["fbStories"] = True
    expire.delay()
    return ran


@shared_task(ignore_result=True)
def sync_facebook_media() -> dict:
    from .facebook import sync_media
    from .meta import MetaError

    try:
        return sync_media()
    except MetaError as e:
        logger.warning("facebook media sync failed: %s", e)
        return {"error": str(e)}


@shared_task(ignore_result=True)
def sync_facebook_stories() -> dict:
    from .facebook import sync_stories
    from .meta import MetaError

    try:
        return sync_stories()
    except MetaError as e:
        logger.warning("facebook stories sync failed: %s", e)
        return {"error": str(e)}


@shared_task(ignore_result=True)
def sync_instagram_media() -> dict:
    from .meta import MetaError
    from .sync import sync_media

    try:
        return sync_media()
    except MetaError as e:
        logger.warning("instagram media sync failed: %s", e)
        return {"error": str(e)}


@shared_task(ignore_result=True)
def sync_instagram_stories() -> dict:
    from .meta import MetaError
    from .sync import sync_stories

    try:
        return sync_stories()
    except MetaError as e:
        logger.warning("instagram stories sync failed: %s", e)
        return {"error": str(e)}


@shared_task(ignore_result=True)
def expire() -> int:
    from .services import expire_due

    return expire_due()


@shared_task(ignore_result=True)
def detect_deleted() -> dict:
    from .facebook import detect_deleted as run_fb
    from .meta import MetaError
    from .sync import detect_deleted as run

    out = {}
    for name, fn in (("instagram", run), ("facebook", run_fb)):
        try:
            out[name] = fn()
        except MetaError as e:
            out[name] = {"error": str(e)}
    return out


@shared_task(ignore_result=True)
def refresh_tokens() -> dict:
    """Daily. A failure is recorded on the integration status, so Admin shows 'Failing' and a dashboard banner."""
    from core.models import IntegrationStatus

    from .meta import MetaError
    from .sync import refresh_token

    try:
        return refresh_token()
    except MetaError as e:
        from core import settings_service

        IntegrationStatus.objects.update_or_create(group="social.instagram", defaults={"ok": False, "message": f"Token refresh failed: {e}"[:2000], "checks": [{"name": "Token refresh", "ok": False, "message": str(e)}], "settings_version": settings_service.version_of("social.instagram")})
        return {"error": str(e)}


@shared_task(bind=True, ignore_result=True, acks_late=True, max_retries=len(RETRY_DELAYS))
def ingest_item_task(self, item_id: str) -> str:
    """Download → S3 → pipeline for one item's media; live only when every slide is READY."""
    from .ingest import IngestError
    from .meta import MetaError
    from .models import SocialItem
    from .services import ingest_item, mark_failed
    from .whatsapp import media_bearer, refresh_urls

    item = SocialItem.objects.filter(id=item_id).select_related("account").first()
    if item is None or item.status not in ("processing", "failed"):
        return "skip"
    try:
        if self.request.retries or item.provider in ("whatsapp", "facebook") or not item.media.exclude(source_url="").exists():
            refresh_urls(item)  # temporary links: get fresh ones before every attempt
        ingest_item(item, bearer=media_bearer(item))
        if item.provider == "whatsapp":
            from .whatsapp import confirm_success

            confirm_success(item)
        return item.status
    except (IngestError, MetaError) as e:
        if self.request.retries < len(RETRY_DELAYS) and not self.request.is_eager:
            item.error = f"Retrying: {e}"[:1000]
            item.save(update_fields=["error", "updated_at"])
            raise self.retry(countdown=RETRY_DELAYS[self.request.retries], exc=e) from e
        mark_failed(item, str(e))
        from .whatsapp import confirm_failure

        confirm_failure(item, str(e))
        return f"failed: {e}"
