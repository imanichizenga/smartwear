"""Milestone 8 — "Push to customers" from the product editor, and the send-time rules every marketing push obeys.

A product push is an ordinary push `Campaign` with `product_ids=[id]`, sent by `send_campaign`, so it shares the
audience filter, the outbox (sandbox), the rich image (FCM `image`, APNs mutable-content), the deep link (one product
→ `/p/<slug>` in the app and on the web) and the sent / delivered / opened report.

Send-time rules (Settings → Push notifications), for marketing pushes only — order, delivery, chat and call alerts
never wait:
  * quiet hours: a campaign due inside them waits until they end (it becomes SCHEDULED for that time);
  * frequency caps: people who already received `marketingMaxPerDay` marketing pushes in the last 24 h, or
    `marketingMaxPerWeek` in the last 7 days, are skipped (counted as `capped`);
  * opt-outs: people who switched marketing notifications off never match the audience (campaigns.audience_queryset).
"""
from __future__ import annotations

from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo

from django.db.models import Count
from django.utils import timezone

from core import settings_service
from core.brand import brand_name
from core.exceptions import ApiError


# ------------------------------------------------------------------ quiet hours
def _hm(s: str) -> time:
    h, m = s.split(":")
    return time(int(h), int(m))


def quiet_until(now: datetime | None = None) -> datetime | None:
    """When the current quiet hours end (aware datetime), or None when marketing pushes may go out now."""
    cfg = settings_service.get("push")
    if not cfg.quietHoursEnabled:
        return None
    try:
        tz = ZoneInfo(cfg.timezone)
    except Exception:  # noqa: BLE001 — a bad zone name falls back to the shop's
        tz = ZoneInfo("Africa/Dar_es_Salaam")
    local = (now or timezone.now()).astimezone(tz)
    start, end = _hm(cfg.quietHoursStart), _hm(cfg.quietHoursEnd)
    if start == end:
        return None
    t = local.time()
    inside = (start <= t or t < end) if start > end else (start <= t < end)
    if not inside:
        return None
    day = local.date() if t < end else local.date() + timedelta(days=1)
    return datetime.combine(day, end, tzinfo=tz)


# ------------------------------------------------------------------ frequency caps
def capped_user_ids(user_ids: list, *, exclude_campaign=None, now: datetime | None = None) -> set:
    """People who already got as many marketing pushes as the caps allow (per day / per week)."""
    from .models import CampaignDelivery

    cfg = settings_service.get("push")
    now = now or timezone.now()
    out: set = set()
    for cap, window in ((cfg.marketingMaxPerDay, timedelta(days=1)), (cfg.marketingMaxPerWeek, timedelta(days=7))):
        if not cap:
            continue
        qs = CampaignDelivery.objects.filter(user_id__in=user_ids, sent_at__gte=now - window, campaign__channel="push")
        if exclude_campaign is not None:
            qs = qs.exclude(campaign=exclude_campaign)
        out |= {r["user_id"] for r in qs.values("user_id").annotate(n=Count("id")).filter(n__gte=cap)}
    return out


# ------------------------------------------------------------------ product push
def _price(p) -> str:
    return f"{p.currency} {p.min_price:,}" if p.min_price else ""


def defaults(p) -> dict:
    """The composer's starting text: the product name; the tagline and the price."""
    body = " · ".join(x for x in (p.tagline.strip(), _price(p)) if x) or p.title
    return {"title": p.title[:80], "body": body[:480], "bodySw": " · ".join(x for x in ((getattr(p, "tagline_sw", "") or "").strip(), _price(p)) if x)[:480] or None}


def _product(pid):
    from catalog.models import Product

    p = Product.objects.filter(id=pid, deleted_at__isnull=True).first()
    if p is None:
        raise ApiError.not_found("Product")
    return p


def summary(pid) -> dict:
    """`GET /admin/products/<id>/push`: the composer defaults, the cover, and every push of this product with its stats."""
    from core.media_urls import media_out

    from .models import Campaign
    from .views import _campaign_media, campaign_out

    p = _product(pid)
    pushes = Campaign.objects.filter(channel="push", product_ids__contains=[str(p.id)]).order_by("-created_at")[:20]
    probe = Campaign(channel="push", product_ids=[str(p.id)])
    cfg = settings_service.get("push")
    return {
        "product": {"id": str(p.id), "title": p.title, "slug": p.slug, "status": p.status},
        "defaults": defaults(p),
        "image": media_out(_campaign_media(probe)),
        "route": f"/p/{p.slug}",
        "sandbox": cfg.provider == "sandbox",
        "rules": {"quietHours": [cfg.quietHoursStart, cfg.quietHoursEnd] if cfg.quietHoursEnabled else None, "quietUntil": (q.isoformat() if (q := quiet_until()) else None), "maxPerDay": cfg.marketingMaxPerDay, "maxPerWeek": cfg.marketingMaxPerWeek},
        "pushes": [campaign_out(c) for c in pushes],
    }


def _text(p, d: dict) -> tuple[str, str, str]:
    base = defaults(p)
    title = (d.get("title") or base["title"]).strip()[:80]
    body = (d.get("body") or base["body"]).strip()[:480]
    if not body:
        raise ApiError.bad_request("Write the message", {"field": "body"})
    return title, body, (d.get("bodySw") or "").strip()[:480]


def send_test(admin, pid, d: dict) -> dict:
    """"Send test to me": the admin's own devices (or the Push outbox in sandbox), not counted in the stats."""
    from notifications.models import PushToken
    from notifications.push import send

    from .models import Campaign
    from .views import campaign_image_url

    p = _product(pid)
    title, body, _ = _text(p, d)
    probe = Campaign(channel="push", product_ids=[str(p.id)])
    tokens = list(PushToken.objects.filter(admin=admin, disabled_at__isnull=True))
    sandbox = settings_service.get("push").provider == "sandbox"
    if not tokens and not sandbox:
        raise ApiError.bad_request("Your account has no device for notifications yet — sign in to the admin on your phone and allow notifications")
    res = send(tokens, title or brand_name(), body, {"type": "campaign", "route": f"/p/{p.slug}", "productSlug": p.slug, "test": "1"}, channel="marketing", image=campaign_image_url(probe), admins=[admin])
    return {"devices": len(tokens), "delivered": res["ok"], "errors": res["errors"], "sandbox": sandbox}


def create(request, pid, d: dict) -> dict:
    """`POST /admin/products/<id>/push`: a push Campaign for this product, sent now (or when quiet hours end) or at
    `scheduledAt`. Only published products can be pushed (the tap must open a live page)."""
    from django.utils.dateparse import parse_datetime

    from core.audit import audit

    from .campaigns import audience_queryset
    from .models import Campaign
    from .tasks import send_campaign
    from .views import campaign_out

    p = _product(pid)
    if p.status != "PUBLISHED":
        raise ApiError.conflict("not_published", "Publish the product first — the notification opens its page")
    title, body, body_sw = _text(p, d)
    when = parse_datetime(d["scheduledAt"]) if d.get("scheduledAt") else None
    if d.get("scheduledAt") and when is None:
        raise ApiError.bad_request("Pick a valid time", {"field": "scheduledAt"})
    if when is not None and when < timezone.now() - timedelta(minutes=1):
        raise ApiError.bad_request("Pick a time in the future", {"field": "scheduledAt"})
    audience = _audience(d.get("audience") or {})
    c = Campaign.objects.create(
        channel="push", name=f"Push · {p.title}"[:80], title=title, body=body, body_sw=body_sw, audience=audience,
        scheduled_at=when, created_by=request.user.admin, product_ids=[str(p.id)], link={"type": "product", "slug": p.slug},
    )
    c.stats = {"audience": audience_queryset(c.audience, "push").count(), "source": "product"}
    c.status = "SCHEDULED" if when and when > timezone.now() else "SENDING"
    c.save(update_fields=["stats", "status"])
    if c.status == "SCHEDULED":
        send_campaign.apply_async((str(c.id),), eta=when)
    else:
        send_campaign.delay(str(c.id))
    audit("product.push", "product", p.id, request=request, meta={"campaign": str(c.id), "scheduled": bool(when)})
    return campaign_out(c, products=True)


AUDIENCE_KEYS = {"customerTypes", "departments", "hasOrdered", "categoryIds", "lastSeenDays", "locale", "storeIds", "segment"}


def _audience(a: dict) -> dict:
    """Keeps the known filters. `segment` is the composer's shortcut: all | wholesale | ordered."""
    out = {k: v for k, v in a.items() if k in AUDIENCE_KEYS and v not in (None, "", [])}
    seg = out.pop("segment", None)
    if seg == "wholesale":
        out["customerTypes"] = ["WHOLESALE"]
    elif seg == "ordered":
        out["hasOrdered"] = True
    return out
