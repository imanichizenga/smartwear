"""Search v2: typos, stemming, Swahili synonyms, query understanding, blended ranking, did-you-mean, suggest,
analytics and the detailed search card — on a small fixture catalogue."""
from __future__ import annotations

import time
import uuid

import pytest

from catalog.models import Brand, Category, Product
from catalog.services import categories as cat_svc
from catalog.services import search as search_svc
from catalog.services import search_nlp as nlp
from catalog.services.products import upsert_product
from catalog.tests.test_products import ready_image, store
from conftest import admin_client, user_client

pytestmark = pytest.mark.django_db


def make(admin, title, cat, *, colours=("Black",), sizes=("S", "M"), price=60000, stock=5, title_sw="", tagline="", brand="Kanga House", popularity=0, description=""):
    b = Brand.objects.get_or_create(name=brand, defaults={"slug": brand.lower().replace(" ", "-")})[0]
    s = store()
    p = upsert_product({
        "title": title, "titleSw": title_sw or None, "brandId": str(b.id), "categoryIds": [str(Category.objects.get(slug=cat).id)], "tagline": tagline or None,
        "descriptionHtml": f"<p>{description}</p>" if description else None,
        "optionTypes": [{"name": "Colour", "kind": "color", "values": [{"value": c} for c in colours]}, {"name": "Size", "kind": "size", "values": [{"value": z} for z in sizes]}],
        "variants": [{"sku": f"T{uuid.uuid4().hex[:8].upper()}-{i}", "optionValues": [{"type": "Colour", "value": c}, {"type": "Size", "value": z}], "retailPrice": price,
                      "stock": [{"storeId": str(s.id), "quantity": stock}]} for i, (c, z) in enumerate((c, z) for c in colours for z in sizes)],
        "media": [{"mediaId": str(ready_image().id), "sortOrder": 0, "role": "gallery"}],
        "status": "PUBLISHED",
    }, admin=admin)
    if popularity:
        Product.objects.filter(id=p.id).update(popularity=popularity)
    return p


@pytest.fixture
def catalogue(admin_user):
    a = admin_user
    ps = {
        "black_dress": make(a, "Usiku black wrap dress", "women-maxi-dresses", title_sw="Vazi jeusi la usiku", tagline="Evening jersey"),
        "ivory_dress": make(a, "Zuri linen maxi dress", "women-maxi-dresses", colours=("Ivory",), title_sw="Vazi refu la kitani", tagline="Breathable linen", price=85000),
        "black_jeans": make(a, "Selvedge slim jeans", "women-jeans", sizes=("28", "30"), price=45000, brand="Dar Denim Works", tagline="Raw selvedge denim"),
        "blue_jeans": make(a, "High-rise straight jeans", "women-jeans", colours=("Blue",), sizes=("28", "30"), price=88000, brand="Dar Denim Works"),
        "jacket": make(a, "Washed denim jacket", "women-jackets-coats", colours=("Blue",), price=99000, brand="Dar Denim Works"),
        "perfume": make(a, "Amber oud eau de parfum", "fragrance-unisex", colours=("Amber",), sizes=("50 ml",), price=120000, brand="Baobab Botanics", description="A warm fragrance of oud and amber."),
    }
    cat_svc.refresh_counts()
    search_svc.invalidate_vocab()
    return ps


def titles(r) -> list[str]:
    return [i["title"] for i in r.json()["items"]]


# ---------------------------------------------------------------- pure helpers
def test_normalise_and_numbers():
    assert nlp.normalize("Café  Crème, 50k!") == "cafe creme 50000"
    assert nlp.normalize("chini ya 50,000") == "chini ya 50000"
    assert nlp.normalize("1.5m") == "1500000"


def test_synonym_phrases_and_tsquery_are_safe():
    syn = nlp.Synonyms([["lipstick", "rangi ya mdomo"], ["dress", "gauni"]])
    units = syn.units("rangi ya mdomo nyekundu".split())
    assert units[0] == ("rangi ya mdomo", {"lipstick"})
    q = nlp.tsquery(syn.units(nlp.tokens("gauni') | !x:*")), expand=True)
    assert set(q) <= set("abcdefghijklmnopqrstuvwxyz0123456789 ()|&<->:*")


def test_correct_uses_closest_known_word():
    assert nlp.correct("jeens", {"jeans", "jacket", "dress"}) == "jeans"
    assert nlp.correct("dress", {"dress"}) is None


def test_highlight_whole_words_accent_insensitive():
    assert nlp.highlight("Zuri Linen Maxi Dresses", {"dress", "linen"}) == [[5, 10], [16, 23]]
    assert nlp.highlight("Crème de la crème", {"creme"}) == [[0, 5], [12, 17]]


# ---------------------------------------------------------------- search
def test_typo_is_corrected(api, catalogue):
    r = api.get("/v1/products", {"q": "jeens"}).json()
    assert {"Selvedge slim jeans", "High-rise straight jeans"} <= {i["title"] for i in r["items"]}
    assert r["corrected"] == {"from": "jeens", "to": "jeans"}
    as_typed = api.get("/v1/products", {"q": "jeens", "noCorrect": "1"}).json()
    assert as_typed["corrected"] is None


def test_stemming_dresses_matches_dress(api, catalogue):
    assert {"Usiku black wrap dress", "Zuri linen maxi dress"} <= set(titles(api.get("/v1/products", {"q": "dresses"})))


def test_swahili_synonyms_and_colour(api, catalogue):
    r = api.get("/v1/products", {"q": "gauni nyeusi"}).json()
    assert [i["title"] for i in r["items"]] == ["Usiku black wrap dress"]
    assert {"key": "colors", "value": "Black", "label": "Black"} in r["understood"]


def test_query_understanding_colour_price(api, catalogue):
    r = api.get("/v1/products", {"q": "black jeans under 50k"}).json()
    assert [i["title"] for i in r["items"]] == ["Selvedge slim jeans"]
    assert {u["key"] for u in r["understood"]} == {"colors", "price"}
    parsed = nlp.parse_query("black jeans under 50k", search_svc.vocab(), search_svc.synonyms())
    assert parsed.filters == {"colors": "Black", "maxPrice": "50000"} and parsed.text == "jeans"
    # Removing a chip re-runs without that part
    again = api.get("/v1/products", {"q": "black jeans under 50k", "noParse": "price"}).json()
    assert {u["key"] for u in again["understood"]} == {"colors"}


def test_understood_filters_fall_back_when_empty(api, catalogue):
    r = api.get("/v1/products", {"q": "blue jeans under 10k"}).json()
    assert r["understood"] == [] and {"High-rise straight jeans", "Selvedge slim jeans"} <= set(i["title"] for i in r["items"])


def test_in_stock_ranks_above_out_of_stock(api, admin_user):
    make(admin_user, "Kanga silk scarf one", "women-maxi-dresses", stock=0)
    make(admin_user, "Kanga silk scarf two", "women-maxi-dresses", stock=4)
    assert titles(api.get("/v1/products", {"q": "kanga silk scarf"})) == ["Kanga silk scarf two", "Kanga silk scarf one"]


def test_exact_beats_synonym_and_pins_order(api, catalogue, admin_user):
    make(admin_user, "Gauni classic", "women-maxi-dresses", colours=("Red",))
    got = titles(api.get("/v1/products", {"q": "gauni"}))
    # Swahili-titled pieces first (exact), then "dress" pieces through the synonym
    assert got[0] == "Gauni classic" and set(got[1:]) >= {"Usiku black wrap dress", "Zuri linen maxi dress"}


def test_department_category_understanding(api, catalogue):
    r = api.get("/v1/products", {"q": "women jeans"}).json()
    assert {u["key"] for u in r["understood"]} == {"category"} and {i["title"] for i in r["items"]} == {"Selvedge slim jeans", "High-rise straight jeans"}


def test_description_is_searchable_at_low_weight(api, catalogue):
    assert titles(api.get("/v1/products", {"q": "fragrance"}))[0] == "Amber oud eau de parfum"


def test_search_view_cards(api, catalogue):
    r = api.get("/v1/products", {"q": "selvedge jeans", "view": "search"}).json()
    card = r["items"][0]
    assert card["tagline"] == "Raw selvedge denim"
    assert card["sizes"] == [{"label": "28", "inStock": True}, {"label": "30", "inStock": True}]
    assert card["lowStock"] is None  # 10 in stock, threshold 3
    assert card["highlight"] == [[0, 8], [14, 19]]
    plain = api.get("/v1/products", {"q": "selvedge jeans"}).json()["items"][0]
    assert "sizes" not in plain and "highlight" not in plain


def test_low_stock_only_from_real_stock(api, admin_user):
    make(admin_user, "Last pieces tunic", "women-maxi-dresses", colours=("Black",), sizes=("S",), stock=2)
    card = api.get("/v1/products", {"q": "tunic", "view": "search"}).json()["items"][0]
    assert card["lowStock"] == 2


def test_old_response_fields_still_exist(api, catalogue):
    body = api.get("/v1/products", {"q": "dress", "facets": "1"}).json()
    assert {"items", "nextCursor", "sort", "fuzzy", "facets", "priceRange", "total"} <= set(body)
    s = api.get("/v1/search/suggest", {"q": "dress"}).json()
    assert {"products", "categories", "brands", "queries", "trending"} <= set(s)
    assert isinstance(api.get("/v1/search/suggest", {"q": ""}).json()["trending"][0], str)


def test_relevance_pagination(api, catalogue):
    first = api.get("/v1/products", {"q": "dar denim works", "limit": 2}).json()
    assert len(first["items"]) == 2 and first["nextCursor"]
    second = api.get("/v1/products", {"q": "dar denim works", "limit": 2, "cursor": first["nextCursor"]}).json()
    assert not {i["id"] for i in first["items"]} & {i["id"] for i in second["items"]}


# ---------------------------------------------------------------- suggest
def test_suggest_prefix_and_full_cards(api, catalogue):
    s = api.get("/v1/search/suggest", {"q": "den"}).json()
    assert "denim" in s["completions"]
    assert any(b["name"] == "Dar Denim Works" for b in s["brands"])
    assert s["products"] and {"title", "price", "cover", "brand"} <= set(s["products"][0]) and s["productIds"][0] == s["products"][0]["id"]
    cats = api.get("/v1/search/suggest", {"q": "magauni"}).json()["categories"]
    assert cats and cats[0]["context"]  # breadcrumb ("Women · …")


# ---------------------------------------------------------------- analytics
def test_only_submits_are_recorded_and_trend(api, catalogue):
    from core import settings_service

    for _ in range(3):
        api.get("/v1/products", {"q": "denim jacket"})
    api.get("/v1/products", {"q": "denim jacke", "event": "refine"})
    api.get("/v1/products", {"q": "zzzqqq nothing"})
    api.post("/v1/search/events", {"type": "click", "q": "denim jacket"}, format="json")
    settings_service.update("search", {"trending": ["linen dress"], "trendingMinCount": 3})
    tr = api.get("/v1/search/suggest", {"q": ""}).json()["trending"]
    assert tr[0] == "linen dress" and "denim jacket" in tr and "denim jacke" not in tr
    rep = search_svc.search_report(7)
    assert rep["totals"]["searches"] == 4 and rep["totals"]["clicks"] == 1
    assert rep["zero"] == [{"query": "zzzqqq nothing", "searches": 1}]


def test_blocklist_hides_trending(api, catalogue):
    from core import settings_service

    settings_service.update("search", {"trending": [], "trendingMinCount": 1, "blocklist": ["rude"]})
    api.get("/v1/products", {"q": "rude words"})
    api.get("/v1/products", {"q": "kanga"})
    assert api.get("/v1/search/suggest", {"q": ""}).json()["trending"] == ["kanga"]


def test_admin_search_report_and_synonym(admin_user, catalogue, api):
    c = admin_client(admin_user)
    api.get("/v1/products", {"q": "kitenge dress"})
    rep = c.get("/v1/admin/reports/search").json()
    assert rep["totals"]["searches"] >= 1 and rep["rows"]
    r = c.post("/v1/admin/search/synonyms", {"terms": ["ankara", "kitenge"]}, format="json")
    assert r.status_code == 200 and any("ankara" in g["terms"] for g in r.json()["synonyms"])
    assert c.post("/v1/admin/search/synonyms", {"terms": ["one"]}, format="json").status_code == 400


# ---------------------------------------------------------------- recent searches
def test_recent_searches_sync(customer, api):
    c = user_client(customer)
    assert c.get("/v1/me/recent-searches").json() == {"items": []}
    r = c.put("/v1/me/recent-searches", {"items": ["Linen  dress", "linen dress", "jeans", *[f"q{i}" for i in range(30)]]}, format="json").json()
    assert r["items"][:2] == ["Linen dress", "jeans"] and len(r["items"]) == 20
    assert api.get("/v1/me/recent-searches").status_code in (401, 403)


# ---------------------------------------------------------------- performance
def test_search_stays_within_its_query_budget(api, catalogue):
    """Deterministic guard for the main suite: an N+1 or a lost prefetch shows up as extra queries, whatever the
    machine's load. (Measured 15 / 33 on 2026-12-11; a little headroom.)"""
    from django.db import connection
    from django.test.utils import CaptureQueriesContext

    api.get("/v1/search/suggest", {"q": "warm"})  # warm vocab + connection
    with CaptureQueriesContext(connection) as suggest:
        api.get("/v1/search/suggest", {"q": "jean"})
    with CaptureQueriesContext(connection) as search:
        api.get("/v1/products", {"q": "black jeans under 50k", "facets": "1", "view": "search"})
    assert len(suggest) <= 18, [q["sql"][:120] for q in suggest.captured_queries]
    assert len(search) <= 38, [q["sql"][:120] for q in search.captured_queries]


@pytest.mark.perf
def test_performance_smoke(api, catalogue):
    """Wall-clock budget. Only in the `perf` job (`pytest -m perf`, one process): under -n 4 next to other suites
    the timings measure the machine, not the code."""
    api.get("/v1/search/suggest", {"q": "warm"})  # warm vocab + connection
    t = time.perf_counter()
    api.get("/v1/search/suggest", {"q": "jean"})
    suggest_ms = (time.perf_counter() - t) * 1000
    t = time.perf_counter()
    api.get("/v1/products", {"q": "black jeans under 50k", "facets": "1", "view": "search"})
    search_ms = (time.perf_counter() - t) * 1000
    assert suggest_ms < 120 and search_ms < 250, (suggest_ms, search_ms)
