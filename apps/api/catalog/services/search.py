"""
Catalog listing & search on Postgres:
  * full-text on `search_vector`: simple config (Swahili, brand names) + English stemming ("dresses" ↔ "dress"),
    weighted title A · brand/category B · tags/attributes/colours/materials C · description D
  * synonyms from settings (gauni ↔ dress) OR-ed into the query; an exact match outranks a synonym match
  * typo tolerance via pg_trgm word similarity on normalised title + search text, blended in whenever
    full-text finds fewer than `search.minFtResults` — never only on zero results
  * query understanding: colours, sizes, prices, departments, brands, categories written in the query
  * did-you-mean from the catalogue's own vocabulary
  * category filters include the whole subtree (indexed path prefix)
  * facets for the filter sheet: subcategories, brands, sizes, colours/shades (with hex), price range, attributes
"""
from __future__ import annotations

import base64
import json
from collections import Counter
from datetime import timedelta
from typing import Any

from django.contrib.postgres.search import SearchQuery, SearchRank, TrigramWordSimilarity
from django.db import connection
from django.db.models import (
    Case,
    CharField,
    Count,
    ExpressionWrapper,
    F,
    FloatField,
    Func,
    Max,
    Min,
    Q,
    QuerySet,
    Subquery,
    Value,
    When,
)
from django.db.models.expressions import RawSQL
from django.db.models.functions import Cast, Greatest, Ln, Lower
from django.utils import timezone

from core import settings_service
from core.exceptions import ApiError
from core.pagination import keyset

from ..models import AttributeDefinition, Brand, Category, OptionValue, Product
from . import categories as cat_svc
from . import search_nlp as nlp

SORTS = {
    "newest": ["-published_at", "-id"],
    "price_asc": ["min_price", "id"],
    "price_desc": ["-min_price", "-id"],
    "rating": ["-rating_avg", "-id"],
    "popular": ["-popularity", "-id"],
}
RESERVED_PARAMS = {"q", "noParse", "noCorrect", "view", "event", "category", "brand", "brands", "collection", "sizes", "colors", "shades", "minPrice", "maxPrice", "minRating", "inStock", "isNew", "badge", "sort", "cursor", "limit", "department", "facets", "ids", "featured", "onSale"}


def published() -> QuerySet:
    now = timezone.now()
    return Product.objects.filter(status="PUBLISHED", deleted_at__isnull=True).filter(Q(unpublish_at__isnull=True) | Q(unpublish_at__gt=now))


def _csv(v: str | None) -> list[str]:
    return [x.strip() for x in (v or "").split(",") if x.strip()]


def _int(v, field: str) -> int | None:
    if v in (None, ""):
        return None
    try:
        return int(v)
    except (TypeError, ValueError) as e:
        raise ApiError.bad_request(f"{field} must be a whole number") from e


def apply_filters(qs: QuerySet, params: dict[str, Any], *, skip: set[str] | None = None) -> QuerySet:
    skip = skip or set()
    if params.get("category") and "category" not in skip:
        cat = cat_svc.resolve(params["category"])
        qs = qs.filter(Q(category_links__category__path=cat.path) | Q(category_links__category__path__startswith=cat.path + "/"))
    if params.get("department") and "department" not in skip:
        qs = qs.filter(department__in=_csv(params["department"]) + ["unisex"])
    brands = _csv(params.get("brand") or params.get("brands"))
    if brands and "brand" not in skip:
        qs = qs.filter(Q(brand__slug__in=brands) | Q(brand_id__in=[b for b in brands if len(b) == 36]))
    if params.get("collection"):
        from ..models import Collection

        coll = Collection.objects.filter(Q(slug=params["collection"]) | Q(id__in=[params["collection"]] if len(params["collection"]) == 36 else [])).first()
        if coll is None:
            raise ApiError.not_found("Collection")
        qs = qs.filter(collection_rule_q(coll))
    for key, kinds in (("sizes", ["size"]), ("colors", ["color"]), ("shades", ["shade"])):
        vals = _csv(params.get(key))
        if vals and key not in skip:
            qs = qs.filter(variants__is_active=True, variants__option_values__option_type__kind__in=kinds, variants__option_values__value__in=vals)
    lo, hi = _int(params.get("minPrice"), "minPrice"), _int(params.get("maxPrice"), "maxPrice")
    if lo is not None and "price" not in skip:
        qs = qs.filter(min_price__gte=lo)
    if hi is not None and "price" not in skip:
        qs = qs.filter(min_price__lte=hi)
    if params.get("minRating"):
        qs = qs.filter(rating_avg__gte=float(params["minRating"]), rating_count__gt=0)
    if str(params.get("inStock", "")).lower() in ("1", "true"):
        qs = qs.filter(in_stock=True)
    if str(params.get("isNew", "")).lower() in ("1", "true"):
        qs = qs.filter(published_at__gte=timezone.now() - timedelta(days=21))
    if str(params.get("onSale", "")).lower() in ("1", "true"):
        qs = qs.filter(variants__is_active=True, variants__compare_at_price__isnull=False)
    if str(params.get("featured", "")).lower() in ("1", "true"):
        qs = qs.filter(featured=True)
    if params.get("badge"):
        qs = qs.filter(badges__key__in=_csv(params["badge"]))
    if params.get("ids"):
        qs = qs.filter(id__in=_csv(params["ids"])[:100])
    # Attribute filters: attr.<key>=a,b
    for k, v in params.items():
        if k.startswith("attr.") and v and k not in skip:
            key = k[5:]
            vals = _csv(v)
            q = Q()
            for val in vals:
                q |= Q(**{f"attributes__{key}": val}) | Q(**{f"attributes__{key}__contains": [val]})
            qs = qs.filter(q)
    return qs.distinct()


def collection_rule_q(coll) -> Q:
    manual = Q(collectionproduct__collection=coll)
    rule = coll.rule or {}
    if not rule:
        return manual
    rq = Q()
    if rule.get("categoryIds"):
        cq = Q()
        for c in Category.objects.filter(id__in=rule["categoryIds"]):
            cq |= Q(category_links__category__path=c.path) | Q(category_links__category__path__startswith=c.path + "/")
        rq &= cq
    if rule.get("brandIds"):
        rq &= Q(brand_id__in=rule["brandIds"])
    if rule.get("tags"):
        tq = Q()
        for t in rule["tags"]:
            tq |= Q(tags__contains=[t])
        rq &= tq
    if rule.get("isNewDays"):
        rq &= Q(published_at__gte=timezone.now() - timedelta(days=int(rule["isNewDays"])))
    if rule.get("minPrice") is not None:
        rq &= Q(min_price__gte=rule["minPrice"])
    if rule.get("maxPrice") is not None:
        rq &= Q(min_price__lte=rule["maxPrice"])
    if rule.get("department"):
        rq &= Q(department=rule["department"])
    return manual | rq


# ================================================================ search v2
# Hybrid ranking, always blended: full-text (simple + English stemming, synonyms OR-ed in, prefix on the last
# word) ∪ trigram matches whenever full-text is thin, scored by one weighted formula from settings.search.weights.
MAX_CANDIDATES = 2000
TRGM_TITLE = 0.4  # word similarity on the title ("linnen maxi" ~ "linen maxi dress"); one-letter typos go to did-you-mean
TRGM_TEXT = 0.5  # strict word similarity on tags/attributes/colours — looser would match noise
_VOCAB_KEY = "sw:search:vocab:v3"


def _cfg():
    return settings_service.get("search")


def synonyms() -> nlp.Synonyms:
    return nlp.Synonyms([g.terms for g in _cfg().synonyms])


def vocab() -> nlp.Vocab:
    """Colours, sizes, brands, categories and title words of the live catalogue (Redis, 5 minutes)."""
    r = None
    try:
        r = settings_service.redis_client()
        raw = r.get(_VOCAB_KEY)
        if raw:
            d = json.loads(raw)
            return nlp.Vocab(colors=d["colors"], sizes=d["sizes"], brands={k: tuple(v) for k, v in d["brands"].items()},
                             categories={k: [tuple(x) for x in v] for k, v in d["categories"].items()}, words=set(d["words"]))
    except Exception:  # noqa: BLE001
        r = None
    live = published()
    colors: dict[str, str] = {}
    sizes: dict[str, str] = {}
    for kind, value in OptionValue.objects.filter(option_type__product__in=live, option_type__kind__in=["color", "size"]).values_list("option_type__kind", "value").distinct():
        (colors if kind == "color" else sizes).setdefault(nlp.normalize(value), value)
    brands = {nlp.normalize(b.name): (b.slug, b.name) for b in Brand.objects.filter(is_active=True, products__in=live).distinct()}
    by_root = {c.id: c for c in Category.objects.filter(parent__isnull=True)}
    categories: dict[str, list] = {}
    for c in Category.objects.filter(is_active=True, archived_at__isnull=True, product_count__gt=0):
        root = by_root.get(c.id) if c.parent_id is None else next((x for x in by_root.values() if c.path.startswith(x.path + "/")), None)
        dept = c.department or (root.department if root else None)
        for nm in {c.name, c.name_sw} - {""}:
            categories.setdefault(nlp.normalize(nm), []).append((c.slug, c.name, dept, c.depth))
    words: set[str] = set()
    for t in live.values_list("search_title", flat=True)[:20000]:
        words.update(w for w in t.split() if len(w) >= 3 and not w.isdigit())
    for k in [*brands, *categories, *synonyms().terms(), *colors]:
        words.update(w for w in k.split() if len(w) >= 3)
    for q in _top_queries(200):
        words.update(w for w in q.split() if len(w) >= 3 and not w.isdigit())
    v = nlp.Vocab(colors=colors, sizes=sizes, brands=brands, categories=categories, words=words)
    if r is not None:
        try:
            r.set(_VOCAB_KEY, json.dumps({"colors": colors, "sizes": sizes, "brands": brands, "categories": categories, "words": sorted(words)}), ex=300)
        except Exception:  # noqa: BLE001, S110
            pass
    return v


def invalidate_vocab() -> None:
    try:
        settings_service.redis_client().delete(_VOCAB_KEY)
    except Exception:  # noqa: BLE001, S110
        pass


def _queries(text: str):
    """(exact, expanded) tsqueries for normalised `text`: simple config with a prefix on the last word, OR-ed
    with the English-stemmed form; `expanded` also ORs every word with its synonyms."""
    units = synonyms().units(text.split())

    def q(expand: bool) -> SearchQuery:
        return SearchQuery(nlp.tsquery(units, expand=expand), search_type="raw", config="simple") | SearchQuery(nlp.tsquery(units, expand=expand, prefix_last=False), search_type="raw", config="english")

    terms = {u for u, _ in units for u in u.split()} | {w for _, alts in units for a in alts for w in a.split()}
    return q(False), q(True), terms


def _set_trgm_threshold() -> None:
    with connection.cursor() as c:
        c.execute("SELECT set_config('pg_trgm.word_similarity_threshold', %s, false), set_config('pg_trgm.strict_word_similarity_threshold', %s, false)",
                  [str(TRGM_TITLE), str(TRGM_TEXT)])


def _score(qs: QuerySet, text: str, exact: SearchQuery, expanded: SearchQuery) -> QuerySet:
    w = _cfg().weights
    fv = lambda x: Value(float(x), output_field=FloatField())  # noqa: E731
    rank = fv(0.6) * SearchRank(F("search_vector"), exact, cover_density=True, normalization=Value(32)) + fv(0.4) * SearchRank(F("search_vector"), expanded, cover_density=True, normalization=Value(32))
    trig = Greatest(TrigramWordSimilarity(text, "search_title"), TrigramWordSimilarity(text, "search_norm") * fv(0.7))
    phrase = Case(When(search_title__contains=text, then=fv(1)), default=fv(0), output_field=FloatField())
    pop = Ln(F("popularity") + fv(1))
    n = Cast(F("rating_count"), FloatField())
    rating = (fv(5 * 3.5) + F("rating_avg") * n) / (fv(5) + n) / fv(5)  # Bayesian: 5 phantom 3.5★ reviews
    recency = RawSQL("1.0 / (1.0 + GREATEST(0, EXTRACT(EPOCH FROM (now() - COALESCE(catalog_product.published_at, now() - interval '365 days'))) / 86400.0) / 30.0)", [], output_field=FloatField())
    stock = Case(When(in_stock=True, then=fv(1)), default=fv(0), output_field=FloatField())
    score = fv(w.text) * rank + fv(w.fuzzy) * trig + fv(w.phrase) * phrase + fv(w.popularity) * pop + fv(w.rating) * rating + fv(w.recency) * recency + fv(w.inStock) * stock
    return qs.annotate(score=ExpressionWrapper(score, output_field=FloatField()))


def _text_search(qs: QuerySet, text: str, *, min_ft: int | None = None) -> tuple[QuerySet, dict]:
    """Candidates for normalised `text` within `qs` (≤2000), annotated with `score`. Typo-tolerant matches are
    blended in whenever full-text finds fewer than `min_ft` (default settings.search.minFtResults).
    Returns (queryset, info) with info = {ft: full-text matches found (capped), fuzzy: only typo matches, terms}."""
    cfg = _cfg()
    min_ft = cfg.minFtResults if min_ft is None else min_ft
    exact, expanded, terms = _queries(text)
    ft_q = Q(search_vector=expanded)
    ft = len(qs.filter(ft_q).values_list("id", flat=True)[: max(min_ft, 1)])
    match = ft_q
    if cfg.typoTolerance and ft < min_ft:
        _set_trgm_threshold()
        match |= Q(search_title__trigram_word_similar=text) | Q(search_norm__trigram_strict_word_similar=text)
    # apply_filters ends in DISTINCT; re-select by id so the cap can order by popularity.
    cand = Product.objects.filter(id__in=qs.filter(match).values("id")).order_by("-popularity").values("id")[:MAX_CANDIDATES]
    scored = _score(Product.objects.filter(id__in=Subquery(cand)), text, exact, expanded)
    return scored, {"ft": ft, "fuzzy": ft == 0 and cfg.typoTolerance, "terms": terms}


def _understand(base: QuerySet, params: dict[str, Any], raw_q: str) -> tuple[dict[str, Any], str, list[dict]]:
    """Filters written in the query become real filters — only when they still leave results."""
    text = nlp.normalize(raw_q)
    no = set(_csv(params.get("noParse")))
    if not _cfg().queryUnderstanding or "all" in no:
        return params, text, []
    parsed = nlp.parse_query(raw_q, vocab(), synonyms(), skip=no, locale=params.get("_locale", "en"))
    if not parsed.understood:  # nothing to apply — but words of removed chips still leave the text
        return params, parsed.text or text, []
    trial = dict(params)
    for k, v in parsed.filters.items():
        if not trial.get(k):  # an explicit filter from the app always wins
            trial[k] = v
    scope = apply_filters(base, trial)
    if parsed.text:
        scope, _ = _text_search(scope, parsed.text)
    if scope.exists():
        return trial, parsed.text, parsed.understood
    # The filters leave nothing: search the words without them. Price phrases ("under 50k") never help as text.
    return params, parsed.text or text, []


def _maybe_correct(base: QuerySet, params: dict[str, Any], text: str, info: dict, found: bool) -> str | None:
    """Did-you-mean: when the text only matched by typo tolerance (or not at all), try the closest known words."""
    cfg = _cfg()
    if not cfg.didYouMean or not text or (found and info["ft"] > 0):
        return None
    fixed = nlp.correct(text, vocab().words)
    if not fixed or fixed == text:
        return None
    qs, inf = _text_search(apply_filters(base, params), fixed)
    return fixed if inf["ft"] > 0 and qs.exists() else None


def list_products(params: dict[str, Any], *, cursor: str | None, limit: int, want_facets: bool = False) -> dict[str, Any]:
    base = published()
    raw_q = (params.get("q") or "").strip()[:120]
    sort = params.get("sort") or ("relevance" if raw_q else "newest")
    if sort not in SORTS and sort != "relevance":
        raise ApiError.bad_request("Unknown sort")
    understood: list[dict] = []
    corrected = None
    text = ""
    fuzzy = False
    terms: set[str] = set()
    eff = params
    if raw_q:
        eff, text, understood = _understand(base, params, raw_q)
    filtered = apply_filters(base, eff)
    if text:
        scored, info = _text_search(filtered, text)
        # `noCorrect=1`: the shopper tapped "Search instead for …" — use their words as typed.
        fixed = None if str(params.get("noCorrect", "")) in ("1", "true") else _maybe_correct(base, eff, text, info, scored.exists())
        if fixed:
            corrected = {"from": text, "to": fixed}
            text = fixed
            scored, info = _text_search(filtered, text)
        fuzzy, terms, filtered = info["fuzzy"] or bool(corrected), info["terms"], scored
    if sort == "relevance" and text:
        offset = 0
        if cursor:
            try:
                offset = int(json.loads(base64.urlsafe_b64decode(cursor + "==").decode())["o"])
            except Exception as e:  # noqa: BLE001
                raise ApiError.bad_request("Invalid cursor") from e
        ids = list(filtered.order_by("-score", "-id").values_list("id", flat=True)[offset : offset + limit + 1])
        more = len(ids) > limit
        ids = ids[:limit]
        nxt = base64.urlsafe_b64encode(json.dumps({"o": offset + limit}).encode()).decode().rstrip("=") if more else None
        rows = ids
    else:
        if sort == "relevance":
            sort = "popular" if raw_q else "newest"  # every word was a filter: most-loved first
        id_qs = Product.objects.filter(id__in=filtered.values("id"))
        found, nxt = keyset(id_qs.only("id", "published_at", "min_price", "rating_avg", "popularity"), SORTS[sort], cursor, limit)
        rows = [r.id for r in found]
    out: dict[str, Any] = {"ids": rows, "nextCursor": nxt, "fuzzy": fuzzy, "sort": sort, "understood": understood, "corrected": corrected, "text": text, "terms": sorted(terms)}
    if want_facets and not cursor:
        out["facets"], out["priceRange"] = facets(base, eff, filtered if text else None)
        out["total"] = filtered.count()
    return out


def facets(base: QuerySet, params: dict[str, Any], text_filtered: QuerySet | None = None) -> tuple[list[dict], dict]:
    locale = params.get("_locale", "en")
    scope = text_filtered if text_filtered is not None else base
    ctx_qs = apply_filters(scope, params, skip={"brand", "sizes", "colors", "shades", "price"} | {k for k in params if k.startswith("attr.")})
    ids = list(ctx_qs.values_list("id", flat=True)[:5000])
    result: list[dict] = []
    # subcategories of the current category (or roots)
    current = cat_svc.resolve(params["category"]) if params.get("category") else None
    children = Category.objects.filter(parent=current, is_active=True, archived_at__isnull=True) if current else Category.objects.filter(parent__isnull=True, is_active=True, archived_at__isnull=True)
    cat_values = []
    for c in children.order_by("sort_order"):
        n = Product.objects.filter(id__in=ids).filter(Q(category_links__category__path=c.path) | Q(category_links__category__path__startswith=c.path + "/")).distinct().count()
        if n:
            cat_values.append({"value": c.slug, "label": c.name_sw if locale == "sw" and c.name_sw else c.name, "count": n})
    if cat_values:
        result.append({"key": "category", "label": "Category", "values": cat_values})
    brand_counts = Brand.objects.filter(products__id__in=ids).annotate(n=Count("products", distinct=True)).order_by("-n", "name")[:40]
    if brand_counts:
        result.append({"key": "brand", "label": "Brand", "values": [{"value": b.slug, "label": b.name, "count": b.n} for b in brand_counts]})
    for kind, key, label in (("size", "sizes", "Size"), ("color", "colors", "Colour"), ("shade", "shades", "Shade")):
        vals = OptionValue.objects.filter(option_type__kind=kind, option_type__product_id__in=ids).values("value").annotate(n=Count("option_type__product", distinct=True), hex=Max("swatch_hex"), label=Max("label"), so=Min("sort_order")).order_by("so", "value")[:60]
        if vals:
            result.append({"key": key, "label": label, "values": [{"value": v["value"], "label": v["label"] or v["value"], "count": v["n"], "hex": v["hex"] or None} for v in vals]})
    if current is not None:
        keys = cat_svc.effective_attribute_keys(current)
        counters: dict[str, Counter] = {k: Counter() for k in keys}
        for attrs in Product.objects.filter(id__in=ids).values_list("attributes", flat=True):
            for k in keys:
                v = (attrs or {}).get(k)
                for x in (v if isinstance(v, list) else [v] if v else []):
                    counters[k][str(x)] += 1
        for d in AttributeDefinition.objects.filter(key__in=keys, filterable=True):
            if counters.get(d.key):
                labels = {o["value"]: (o.get("labelSw") if locale == "sw" and o.get("labelSw") else o["label"]) for o in d.options}
                result.append({"key": f"attr.{d.key}", "label": d.label_sw if locale == "sw" and d.label_sw else d.label, "values": [{"value": v, "label": labels.get(v, v), "count": n} for v, n in counters[d.key].most_common()]})
    pr = Product.objects.filter(id__in=ids).aggregate(lo=Min("min_price"), hi=Max("min_price"))
    return result, {"min": pr["lo"] or 0, "max": pr["hi"] or 0}


# ================================================================ suggest, trending, analytics
_POPULAR = "sw:search:popular"  # all-time submitted queries (completions)
_DAY = "sw:search:{kind}:{day}"  # kind ∈ submit | zero | click; 40-day retention
_SUGGEST_KEY = "sw:suggest:v2:{locale}:{q}"


def _redis():
    try:
        return settings_service.redis_client()
    except Exception:  # noqa: BLE001
        return None


def _clean_q(q: str) -> str:
    return " ".join(nlp.fold(q or "").split())[:60]


def _blocked(q: str) -> bool:
    bl = [nlp.normalize(b) for b in _cfg().blocklist if b.strip()]
    words = set(nlp.normalize(q).split())
    return any((" " in b and b in nlp.normalize(q)) or b in words for b in bl)


def _days(n: int) -> list[str]:
    today = timezone.localdate()
    return [(today - timedelta(days=i)).strftime("%Y%m%d") for i in range(n)]


def _top_queries(n: int) -> list[str]:
    r = _redis()
    if r is None:
        return []
    try:
        return list(r.zrevrange(_POPULAR, 0, n - 1))
    except Exception:  # noqa: BLE001
        return []


def record_event(kind: str, q: str, *, results: int | None = None) -> None:
    """kind: submit (a search the shopper ran) or click (a product opened from its results)."""
    q = _clean_q(q)
    if len(q) < 2 or kind not in ("submit", "click"):
        return
    if kind == "submit" and results == 0:
        from core import funnel

        funnel.record("search_no_results")
    r = _redis()
    if r is None:
        return
    day = _days(1)[0]
    try:
        p = r.pipeline()
        k = _DAY.format(kind=kind, day=day)
        p.zincrby(k, 1, q)
        p.expire(k, 40 * 86400)
        if kind == "submit":
            p.zincrby(_POPULAR, 1, q)
            if results == 0:
                z = _DAY.format(kind="zero", day=day)
                p.zincrby(z, 1, q)
                p.expire(z, 40 * 86400)
        p.execute()
    except Exception:  # noqa: BLE001, S110
        pass


def record_query(q: str) -> None:
    """Back-compat: a submitted search."""
    record_event("submit", q)


def _window(kind: str, days: int) -> Counter:
    r = _redis()
    out: Counter = Counter()
    if r is None:
        return out
    try:
        p = r.pipeline()
        for d in _days(days):
            p.zrevrange(_DAY.format(kind=kind, day=d), 0, 499, withscores=True)
        for rows in p.execute():
            for q, n in rows:
                out[q] += int(n)
    except Exception:  # noqa: BLE001, S110
        pass
    return out


def trending() -> list[str]:
    """Pinned terms first, then real searches from the last N days that cleared the bar."""
    cfg = _cfg()
    out = [t for t in cfg.trending if t.strip()]
    seen = {nlp.normalize(t) for t in out}
    for q, n in _window("submit", cfg.trendingDays).most_common(100):
        if len(out) >= max(cfg.trendingLimit, len(cfg.trending)):
            break
        if n >= cfg.trendingMinCount and nlp.normalize(q) not in seen and not _blocked(q):
            out.append(q)
            seen.add(nlp.normalize(q))
    return out


def search_report(days: int = 7) -> dict[str, Any]:
    subs, clicks, zero = _window("submit", days), _window("click", days), _window("zero", days)
    total_s, total_c = sum(subs.values()), sum(clicks.values())
    return {
        "days": days,
        "totals": {"searches": total_s, "clicks": total_c, "ctr": round(total_c / total_s * 100, 1) if total_s else None, "zeroResults": sum(zero.values())},
        "top": [{"query": q, "searches": n, "clicks": clicks.get(q, 0), "ctr": round(min(clicks.get(q, 0), n) / n * 100, 1)} for q, n in subs.most_common(25)],
        "zero": [{"query": q, "searches": n} for q, n in zero.most_common(25)],
    }


def _completions(qn: str, v: nlp.Vocab, limit: int = 6) -> list[str]:
    out: list[str] = []
    seen = {qn}

    def add(c: str) -> None:
        if c not in seen and not _blocked(c) and len(out) < limit:
            out.append(c)
            seen.add(c)

    for t in _top_queries(400):
        if nlp.normalize(t).startswith(qn):
            add(nlp.normalize(t))
    head, _, last = qn.rpartition(" ")
    if last:
        phrases = sorted({k for k in [*v.categories, *v.brands, *synonyms().terms()] if k.startswith(qn)}, key=len)
        for k in phrases:
            add(k)
        for w in sorted((w for w in v.words if w.startswith(last) and w != last), key=lambda w: (len(w), w)):
            add(f"{head} {w}".strip())
    return out


def suggest(q: str, *, limit: int = 4, locale: str = "en") -> dict[str, Any]:
    """As-you-type: completions, categories (with crumb), brands and the top products. Cached 60 s per query."""
    qn = nlp.normalize(q)
    empty = {"productIds": [], "categories": [], "brands": [], "queries": [], "completions": []}
    if len(qn) < 2:
        return empty
    r = _redis()
    key = _SUGGEST_KEY.format(locale=locale, q=qn)
    if r is not None:
        try:
            hit = r.get(key)
            if hit:
                return json.loads(hit)
        except Exception:  # noqa: BLE001, S110
            pass
    v = vocab()
    scored, _ = _text_search(published(), qn, min_ft=1)  # as you type: typo matches only when nothing matches
    ids = [str(i) for i in scored.order_by("-score", "-popularity").values_list("id", flat=True)[:limit]]
    norm_name = Func(Lower("name"), function="sw_unaccent", output_field=CharField())
    cats = (
        Category.objects.filter(is_active=True, archived_at__isnull=True, show_in_nav=True)
        .annotate(sim=Greatest(TrigramWordSimilarity(qn, "name"), TrigramWordSimilarity(qn, "name_sw")))
        .filter(Q(name__icontains=qn) | Q(name_sw__icontains=qn) | Q(sim__gt=0.45)).order_by("-sim", "depth", "sort_order")[:4]
    )
    brands = Brand.objects.filter(is_active=True).annotate(n=norm_name, sim=TrigramWordSimilarity(qn, norm_name)).filter(Q(n__contains=qn) | Q(sim__gt=0.45)).order_by("-sim", "name")[:3]

    def crumb(c: Category) -> str:
        chain = cat_svc.ancestors(c)
        return " · ".join((x.name_sw if locale == "sw" and x.name_sw else x.name) for x in chain[:-1])

    completions = _completions(qn, v)
    out = {
        "productIds": ids,
        "categories": [{"id": str(c.id), "slug": c.slug, "name": c.name_sw if locale == "sw" and c.name_sw else c.name, "context": crumb(c)} for c in cats],
        "brands": [{"id": str(b.id), "slug": b.slug, "name": b.name} for b in brands],
        "queries": completions[:5],
        "completions": completions,
    }
    if r is not None:
        try:
            r.set(key, json.dumps(out), ex=60)
        except Exception:  # noqa: BLE001, S110
            pass
    return out
