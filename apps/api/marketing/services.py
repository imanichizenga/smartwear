"""Home layout builder → the exact payload the mobile Home screen renders, section by section."""
from __future__ import annotations

from datetime import timedelta
from typing import Any
from uuid import UUID

from django.db.models import Q
from django.utils import timezone

from catalog.models import Brand, Category, Collection, ProductView
from catalog.services.products import card_queryset, cards
from catalog.services.search import collection_rule_q, published
from catalog.services.viewer import context_for_user
from core.media_urls import media_out

from .models import Banner, HomeSection, Look, LookProductTag, Story, StoryView


def _live(qs):
    now = timezone.now()
    return qs.filter(Q(starts_at__isnull=True) | Q(starts_at__lte=now)).filter(Q(ends_at__isnull=True) | Q(ends_at__gt=now))


def viewer_profile(user) -> dict:
    if user is None:
        return {"signedIn": False, "customerType": "RETAIL", "departments": []}
    return {"signedIn": True, "customerType": "WHOLESALE" if user.customer_type == "WHOLESALE" and user.wholesale_approved else "RETAIL", "departments": (user.style_profile or {}).get("departments") or []}


def _segment_ok(seg: dict, prof: dict) -> bool:
    if not seg:
        return True
    if seg.get("signedIn") is True and not prof["signedIn"]:
        return False
    if seg.get("signedIn") is False and prof["signedIn"]:
        return False
    if seg.get("customerTypes") and prof["customerType"] not in seg["customerTypes"]:
        return False
    if seg.get("departments") and prof["departments"] and not set(prof["departments"]) & set(seg["departments"]):
        return False
    return True


def _cards(qs, user, locale: str, limit: int) -> list[dict]:
    rows = list(card_queryset(qs)[:limit])
    return cards(rows, context_for_user(user), user=user, locale=locale)


def for_you_queryset(user):
    """Honest personalisation: quiz departments/styles, recent views, wishlist and purchase categories."""
    base = published().filter(in_stock=True)
    if user is None:
        return base.order_by("-popularity", "-published_at")
    prof = user.style_profile or {}
    deps = prof.get("departments") or []
    q = Q()
    if deps:
        q |= Q(department__in=deps + ["unisex"])
    viewed_cats = list(Category.objects.filter(primary_products__in=ProductView.objects.filter(user=user).order_by("-viewed_at").values("product_id")[:30]).values_list("path", flat=True).distinct()[:6])
    from commerce.models import OrderItem

    wish_cats = list(Category.objects.filter(primary_products__wishlist_items__board__user=user).values_list("path", flat=True).distinct()[:6])
    bought = list(Category.objects.filter(primary_products__in=OrderItem.objects.filter(order__user=user).values("product_id")).values_list("path", flat=True).distinct()[:6])
    for path in {*viewed_cats, *wish_cats, *bought}:
        parent = path.rsplit("/", 1)[0]
        q |= Q(category_links__category__path__startswith=parent)
    styles = [s.lower() for s in prof.get("styles") or []]
    for s in styles[:6]:
        q |= Q(tags__contains=[s])
    seen = OrderItem.objects.filter(order__user=user).values("product_id")
    qs = base.filter(q).exclude(id__in=seen) if q else base
    if not qs.exists():
        qs = base
    return qs.distinct().order_by("-popularity", "-published_at")


def render_home(user, locale: str = "en", *, profile: dict | None = None) -> dict[str, Any]:
    """`profile` lets Admin preview a segment without a real user (no per-user rows are read)."""
    prof = profile or viewer_profile(user)
    sections = []
    for s in _live(HomeSection.objects.filter(is_active=True)).order_by("sort_order"):
        if not _segment_ok(s.segment or {}, prof):
            continue
        cfg = s.config or {}
        title = s.title_sw if locale == "sw" and s.title_sw else s.title
        limit = int(cfg.get("limit", 10))
        out: dict[str, Any] = {"id": str(s.id), "type": s.type, "title": title or None, "subtitle": s.subtitle or None}
        if s.type == "stories":
            out["items"] = stories_payload(user, locale, show_social=cfg.get("showSocial", True) is not False, order=cfg.get("order", "social_first"))
            if not out["items"]:
                continue
        elif s.type in ("hero", "banner"):
            qs = _live(Banner.objects.filter(is_active=True)).select_related("media")
            if cfg.get("bannerIds"):
                qs = qs.filter(id__in=cfg["bannerIds"])
            out["items"] = [banner_out(b, locale) for b in qs.order_by("sort_order")[:8]]
            out["autoAdvanceMs"] = cfg.get("autoAdvanceMs", 5500)
            if not out["items"]:
                continue
        elif s.type == "new_in":
            out["items"] = _cards(published().filter(published_at__gte=timezone.now() - timedelta(days=int(cfg.get("days", 30)))).order_by("-published_at"), user, locale, limit)
            out["link"] = {"type": "products", "params": {"isNew": "1", "sort": "newest"}}
        elif s.type == "collections":
            now = timezone.now()
            qs = Collection.objects.filter(published=True).filter(Q(launches_at__isnull=True) | Q(launches_at__lte=now)).filter(Q(ends_at__isnull=True) | Q(ends_at__gt=now)).select_related("cover")
            if cfg.get("collectionIds"):
                qs = qs.filter(id__in=cfg["collectionIds"])
            out["items"] = [{"id": str(c.id), "slug": c.slug, "title": c.title_sw if locale == "sw" and c.title_sw else c.title, "subtitle": c.subtitle or None, "cover": media_out(c.cover) if c.cover_id else None} for c in qs.order_by("sort_order")[:8]]
        elif s.type == "for_you":
            out["items"] = _cards(for_you_queryset(user), user, locale, limit)
            out["personalised"] = user is not None
        elif s.type == "brand_spotlight":
            b = Brand.objects.filter(id=cfg.get("brandId")).select_related("cover", "logo").first() if cfg.get("brandId") else Brand.objects.filter(featured=True, is_active=True).select_related("cover", "logo").order_by("?").first()
            if b is None:
                continue
            out["brand"] = {"id": str(b.id), "slug": b.slug, "name": b.name, "story": (b.story_sw if locale == "sw" and b.story_sw else b.story)[:280] or None, "cover": media_out(b.cover) if b.cover_id else None, "logo": media_out(b.logo) if b.logo_id else None}
            out["items"] = _cards(published().filter(brand=b).order_by("-popularity"), user, locale, limit)
        elif s.type == "beauty_corner":
            root = Category.objects.filter(root_key="beauty", parent__isnull=True).first()
            if root is None:
                continue
            out["categories"] = [{"id": str(c.id), "slug": c.slug, "name": c.name_sw if locale == "sw" and c.name_sw else c.name, "image": media_out(c.image) if c.image_id else None, "icon": c.icon or None} for c in root.children.filter(is_active=True, archived_at__isnull=True).select_related("image").order_by("sort_order")]
            out["items"] = _cards(published().filter(category_links__category__path__startswith="beauty").distinct().order_by("-popularity"), user, locale, limit)
        elif s.type == "recently_viewed":
            if user is None:
                continue
            ids = list(ProductView.objects.filter(user=user).order_by("-viewed_at").values_list("product_id", flat=True)[:limit])
            if not ids:
                continue
            by = {p["id"]: p for p in _cards(published().filter(id__in=ids), user, locale, limit)}
            out["items"] = [by[str(i)] for i in ids if str(i) in by]
        elif s.type == "drop_countdown":
            now = timezone.now()
            qs = Collection.objects.filter(published=True, is_drop=True, launches_at__gt=now).select_related("cover")
            if cfg.get("collectionId"):
                qs = qs.filter(id=cfg["collectionId"])
            c = qs.order_by("launches_at").first()
            if c is None:
                continue
            from .models import DropSubscription

            out["drop"] = {"id": str(c.id), "slug": c.slug, "title": c.title_sw if locale == "sw" and c.title_sw else c.title, "subtitle": c.subtitle or None, "cover": media_out(c.cover) if c.cover_id else None, "launchesAt": c.launches_at.isoformat(), "subscribed": DropSubscription.objects.filter(collection=c, user=user).exists() if user else False}
        elif s.type == "category_bar":
            out.update(category_bar(cfg, locale))
            if not out["items"]:
                continue
        elif s.type == "category_tiles":
            qs = Category.objects.filter(is_active=True, archived_at__isnull=True).select_related("image")
            qs = qs.filter(id__in=cfg["categoryIds"]) if cfg.get("categoryIds") else qs.filter(parent__isnull=True)
            out["items"] = [{"id": str(c.id), "slug": c.slug, "name": c.name_sw if locale == "sw" and c.name_sw else c.name, "image": media_out(c.image) if c.image_id else None, "icon": c.icon or None} for c in qs.order_by("sort_order")]
        elif s.type == "product_rail":
            qs = published()
            if cfg.get("productIds"):
                ids = cfg["productIds"]
                by = {p["id"]: p for p in _cards(qs.filter(id__in=ids), user, locale, len(ids))}
                out["items"] = [by[str(i)] for i in ids if str(i) in by]
            else:
                if cfg.get("categoryId"):
                    c = Category.objects.filter(id=cfg["categoryId"]).first()
                    if c:
                        qs = qs.filter(Q(category_links__category__path=c.path) | Q(category_links__category__path__startswith=c.path + "/")).distinct()
                        out["link"] = {"type": "category", "slug": c.slug}
                if cfg.get("collectionId"):
                    coll = Collection.objects.filter(id=cfg["collectionId"]).first()
                    if coll:
                        qs = qs.filter(collection_rule_q(coll)).distinct()
                        out["link"] = {"type": "collection", "slug": coll.slug}
                if cfg.get("tag"):
                    qs = qs.filter(tags__contains=[cfg["tag"]])
                out["items"] = _cards(qs.order_by({"newest": "-published_at", "price_asc": "min_price"}.get(cfg.get("sort"), "-popularity")), user, locale, limit)
        elif s.type == "posts":
            from social.services import account_out, instagram_account, live_posts, posts_payload

            out["items"] = posts_payload(live_posts()[:limit], user, locale)
            out["account"] = account_out(instagram_account())
            out["sources"] = sorted({i["source"] for i in out["items"]})  # the rail is branded by colour, per source
            out["showCaption"] = cfg.get("showCaption", True) is not False
            out["link"] = {"type": "posts"}
        elif s.type == "looks_teaser":
            out["items"] = [look_out(lk, user, locale, compact=True) for lk in Look.objects.filter(published=True).select_related("media").order_by("-published_at")[:limit]]
        if out.get("items") == [] and s.type not in ("drop_countdown", "brand_spotlight"):
            continue
        sections.append(out)
    return {"sections": sections, "generatedAt": timezone.now().isoformat()}


QUICK_FILTERS = ("new_in", "best_sellers", "sale")
BAR_STYLES = ("menu", "chips", "circles")  # menu (default): no inline row; the items feed the Home header's categories menu
MENU_LINKS = ("new_in", "sale", "all_categories")
DEPARTMENTS = ("women", "men", "kids")


def _bar_node(n: dict) -> dict:
    kids = n.get("children") or []
    while len(kids) == 1 and kids[0].get("children"):  # skip pass-through levels (Women → Clothing → Dresses…)
        kids = kids[0]["children"]
    kids = [_bar_node(c) for c in kids]
    return {"id": n["id"], "slug": n["slug"], "name": n["name"], "image": n.get("image"), "icon": n.get("icon"), "productCount": n.get("productCount", 0),
            "hasChildren": bool(kids), "childCount": len(kids), "children": kids}


def category_bar(cfg: dict, locale: str) -> dict[str, Any]:
    """Home's compact category row: roots (or the admin's ordered picks) with their nav children nested, from the
    cached public tree — no per-request category queries."""
    from catalog.services import categories as cat_svc

    show_empty = bool(cfg.get("showEmpty"))

    def prune(n: dict) -> dict | None:
        if not show_empty and not n.get("productCount"):
            return None
        return {**n, "children": [c for c in (prune(x) for x in sorted(n.get("children") or [], key=lambda c: c.get("sortOrder", 0))) if c]}

    tree = cat_svc.public_tree(locale)
    if cfg.get("categoryIds"):
        flat: dict[str, dict] = {}
        stack = list(tree)
        while stack:
            n = stack.pop()
            flat[n["id"]] = n
            stack.extend(n.get("children") or [])
        picked = [flat[i] for i in cfg["categoryIds"] if i in flat]
    else:
        picked = tree
    items = [_bar_node(n) for n in (prune(x) for x in picked) if n]
    quick = cfg.get("quickFilters")
    return {
        "style": cfg.get("style") if cfg.get("style") in BAR_STYLES else "menu",
        "menuGroups": menu_groups(cfg, items, locale),
        "showAll": cfg.get("showAll", True) is not False,
        "showLabel": bool(cfg.get("showLabel")),
        "quickFilters": [q for q in (quick if isinstance(quick, list) else QUICK_FILTERS) if q in QUICK_FILTERS],
        "items": items,
    }


def menu_groups(cfg: dict, items: list[dict], locale: str) -> list[dict]:
    """The header menu's groups, in order: {label, items: [{kind: category, …node} | {kind: link, key}]}.
    Admin's `menuGroups` ([{label, labelSw, categoryIds}]) + `menuLinks`; by default departments (Women, Men, Kids),
    then the other roots, then the quick links. A category not placed in any admin group is appended to the last
    category group, so nothing silently disappears."""
    by_id = {n["id"]: n for n in items}
    links = cfg.get("menuLinks")
    links = [k for k in (links if isinstance(links, list) else MENU_LINKS) if k in MENU_LINKS]
    groups: list[dict] = []
    conf = cfg.get("menuGroups")
    if isinstance(conf, list) and conf:
        placed: set[str] = set()
        for g in conf:
            if not isinstance(g, dict):
                continue
            ids = [i for i in (g.get("categoryIds") or []) if i in by_id and i not in placed]
            placed.update(ids)
            label = (g.get("labelSw") if locale == "sw" and g.get("labelSw") else g.get("label")) or None
            groups.append({"label": label, "items": [{"kind": "category", **by_id[i]} for i in ids]})
        rest = [n for n in items if n["id"] not in placed]
        if rest:
            if groups:
                groups[-1]["items"].extend({"kind": "category", **n} for n in rest)
            else:
                groups.append({"label": None, "items": [{"kind": "category", **n} for n in rest]})
    else:
        dept = sorted((n for n in items if n["slug"].lower() in DEPARTMENTS), key=lambda n: DEPARTMENTS.index(n["slug"].lower()))
        other = [n for n in items if n["slug"].lower() not in DEPARTMENTS]
        groups = [{"label": None, "items": [{"kind": "category", **n} for n in g]} for g in (dept, other)]
    groups = [g for g in groups if g["items"]]
    if links:
        groups.append({"label": None, "items": [{"kind": "link", "key": k} for k in links]})
    return groups


def banner_out(b: Banner, locale: str = "en") -> dict:
    return {"id": str(b.id), "title": b.title_sw if locale == "sw" and b.title_sw else b.title, "subtitle": b.subtitle or None, "eyebrow": b.eyebrow or None, "media": media_out(b.media), "link": b.link, "ctaLabel": b.cta_label or None, "theme": b.theme}


def _story_items(s: Story) -> list:
    """Editorial items as they are; social items only while unexpired and their SocialItem is live."""
    items = list(s.items.all())
    if s.source == "editorial":
        return items
    now = timezone.now()
    return [i for i in items if (i.expires_at is None or i.expires_at > now)]


def story_out(s: Story, seen: bool = False, *, products: dict | None = None) -> dict:
    """`source`, `account` and per-item `type` / `postedAt` / `expiresAt` / `permalink` / `products` are additive."""
    from social.services import account_out, show_link

    link_ok = show_link(s.source)
    items = []
    for i in _story_items(s):
        si = getattr(i, "social_item", None) if i.social_item_id else None
        items.append({
            "id": i.id, "media": media_out(i.media), "caption": i.caption or None, "durationMs": i.duration_ms, "link": i.link or None,
            "type": i.media.type if i.media_id else "IMAGE", "source": i.source,
            "postedAt": si.posted_at.isoformat() if si else None, "expiresAt": i.expires_at.isoformat() if i.expires_at else None,
            "permalink": si.permalink if (si and link_ok and si.permalink) else None,
            "products": (products or {}).get(str(si.id), []) if si else [],
        })
    return {"id": str(s.id), "title": s.title, "kind": s.kind, "cover": media_out(s.cover), "brand": {"name": s.brand.name, "slug": s.brand.slug} if s.brand_id else None, "seen": seen,
            "source": s.source, "account": account_out(s.account) if s.account_id else None, "items": items}


def _attach_look_products(stories: list[dict], user, locale: str) -> None:
    """Resolve look links in batches, preserving tag order and any explicit social products."""
    items = []
    for story in stories:
        for item in story["items"]:
            link = item.get("link") or {}
            if item["products"] or link.get("type") != "look":
                continue
            try:
                look_id = UUID(str(link.get("id")))
            except ValueError:
                continue
            items.append((item, look_id))
    if not items:
        return
    tags = list(LookProductTag.objects.filter(
        look_id__in={lid for _, lid in items}, look__published=True, look__media__status="READY", look__media__deleted_at__isnull=True,
    ).values_list("look_id", "product_id"))
    ids = {pid for _, pid in tags}
    if not ids:
        return
    by_id = {p["id"]: p for p in _cards(published().filter(id__in=ids), user, locale, len(ids))}
    by_look = {}
    for lid, pid in tags:
        if str(pid) in by_id:
            by_look.setdefault(lid, []).append(by_id[str(pid)])
    for item, lid in items:
        item["products"] = by_look.get(lid, [])


def stories_payload(user, locale: str = "en", *, show_social: bool = True, order: str = "social_first") -> list[dict]:
    """Unseen first. Default order: unseen social → unseen editorial → seen social → seen editorial."""
    from social.services import _product_cards

    seen = set(StoryView.objects.filter(user=user).values_list("story_id", flat=True)) if user else set()
    qs = _live(Story.objects.filter(is_active=True)).select_related("cover", "brand", "account", "account__avatar").prefetch_related("items__media", "items__social_item__products")
    if not show_social:
        qs = qs.filter(source="editorial")
    stories = list(qs.order_by("sort_order")[:24])
    social_items = [i.social_item for st in stories for i in st.items.all() if i.social_item_id]
    products = _product_cards(social_items, user, locale) if social_items else {}
    out = [story_out(st, seen=st.id in seen, products=products) for st in stories]
    out = [o for o in out if o["items"] or o["source"] == "editorial"]
    _attach_look_products(out, user, locale)
    social_rank = 0 if order == "social_first" else 1
    out.sort(key=lambda x: (x["seen"], (social_rank if x["source"] != "editorial" else 1 - social_rank)))
    return out


def look_out(lk: Look, user, locale: str = "en", compact: bool = False, reactions: dict | None = None) -> dict:
    out = {"id": str(lk.id), "media": media_out(lk.media), "caption": (lk.caption_sw if locale == "sw" and lk.caption_sw else lk.caption) or None, "credit": lk.credit or None,
           "likes": lk.likes_count, "saves": lk.saves_count, "liked": bool(reactions and (lk.id, "like") in reactions), "saved": bool(reactions and (lk.id, "save") in reactions)}
    out["source"] = lk.source
    out["postedAt"] = lk.published_at.isoformat() if lk.published_at else None
    si = lk.social_item if lk.social_item_id else None
    if si is not None:
        from social.services import account_out, show_link

        out["permalink"] = si.permalink if (si.permalink and show_link(si.provider)) else None
        out["account"] = account_out(si.account)
    else:
        out["permalink"] = None
        out["account"] = None
    if not compact:
        tags = list(lk.tags.select_related("product").all())
        prod_cards = {c["id"]: c for c in _cards(published().filter(id__in=[t.product_id for t in tags]), user, locale, 20)}
        out["tags"] = [{"x": t.x, "y": t.y, "product": prod_cards[str(t.product_id)]} for t in tags if str(t.product_id) in prod_cards]
    return out
