"""M10 §6 — privacy-respecting product analytics: daily counters per event and platform, nothing per person.

Server-side (trustworthy): add_to_bag, order_placed, order_paid, search_no_results.
From the apps / web (POST /v1/analytics/events): product_view, checkout_opened, categories_menu_opened,
tracking_opened. Switched on/off in Admin → Settings → Launch (`funnelAnalytics`).
"""
from __future__ import annotations

import logging

from django.db import IntegrityError, transaction
from django.db.models import F
from django.utils import timezone

from core import settings_service

logger = logging.getLogger("smartwear.funnel")

FUNNEL = ("product_view", "add_to_bag", "checkout_opened", "order_placed", "order_paid")
EXTRA = ("categories_menu_opened", "search_no_results", "tracking_opened")
CLIENT_EVENTS = {"product_view", "checkout_opened", "categories_menu_opened", "tracking_opened"}
PLATFORMS = {"app", "web", "server"}


def enabled() -> bool:
    try:
        return settings_service.get("launch").funnelAnalytics
    except Exception:  # noqa: BLE001
        return False


def record(event: str, platform: str = "server", n: int = 1) -> None:
    """Never raises: analytics must not break a checkout."""
    if event not in FUNNEL + EXTRA or platform not in PLATFORMS or n <= 0 or not enabled():
        return
    from core.models import FunnelDaily

    day = timezone.localdate()
    try:
        with transaction.atomic():
            if not FunnelDaily.objects.filter(day=day, event=event, platform=platform).update(count=F("count") + n):
                try:
                    with transaction.atomic():
                        FunnelDaily.objects.create(day=day, event=event, platform=platform, count=n)
                except IntegrityError:  # created by a concurrent request in between
                    FunnelDaily.objects.filter(day=day, event=event, platform=platform).update(count=F("count") + n)
    except Exception:  # noqa: BLE001
        logger.warning("funnel counter failed", exc_info=True)


def report(frm, to) -> dict:
    from django.db.models import Sum

    from core.models import FunnelDaily

    qs = FunnelDaily.objects.filter(day__gte=frm, day__lte=to)
    totals = {e: 0 for e in FUNNEL + EXTRA}
    for r in qs.values("event").annotate(n=Sum("count")):
        totals[r["event"]] = r["n"] or 0
    by_platform: dict[str, dict[str, int]] = {}
    for r in qs.values("event", "platform").annotate(n=Sum("count")):
        by_platform.setdefault(r["event"], {})[r["platform"]] = r["n"] or 0
    days: dict[str, dict[str, int]] = {}
    for r in qs.values("day", "event").annotate(n=Sum("count")).order_by("day"):
        days.setdefault(r["day"].isoformat(), {e: 0 for e in FUNNEL})[r["event"]] = r["n"] or 0
    steps = []
    prev = None
    for e in FUNNEL:
        n = totals[e]
        steps.append({"event": e, "count": n, "fromPrevious": round(100 * n / prev, 1) if prev else None, "fromStart": round(100 * n / totals[FUNNEL[0]], 1) if totals[FUNNEL[0]] else None})
        prev = n
    return {"steps": steps, "extra": {e: totals[e] for e in EXTRA}, "byPlatform": by_platform, "days": [{"date": d, **v} for d, v in days.items()], "enabled": enabled()}
