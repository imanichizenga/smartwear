"""Home category bar: payload from the cached nav tree, admin order, empty categories hidden."""
from __future__ import annotations

import pytest

from catalog.models import Category
from catalog.services import categories as cat_svc
from catalog.services.products import upsert_product
from catalog.tests.test_products import dress_payload
from marketing.models import HomeSection
from marketing.services import render_home

pytestmark = pytest.mark.django_db


def test_category_bar_payload(admin_user):
    upsert_product(dress_payload(), admin=admin_user)
    cat_svc.refresh_counts()
    HomeSection.objects.create(type="category_bar", sort_order=0, config={})
    sec = render_home(None)["sections"][0]
    assert sec["type"] == "category_bar" and sec["style"] == "chips" and sec["showAll"] is True
    assert sec["quickFilters"] == ["new_in", "best_sellers", "sale"]
    women = next(i for i in sec["items"] if i["slug"] == "women")
    assert [i["slug"] for i in sec["items"]] == ["women"]  # every other root is empty → hidden
    # Single-child pass-through levels are skipped (Women › Clothing › Dresses › Maxi → Women › Maxi) so the
    # drawer never opens on one lonely tile; the tree is nested so it drills in without another request.
    assert women["hasChildren"] and women["childCount"] == len(women["children"]) == 1
    assert women["children"][0]["slug"] == "women-maxi-dresses" and women["children"][0]["hasChildren"] is False
    assert set(women["children"][0]) >= {"id", "slug", "name", "image", "icon", "hasChildren", "childCount", "children"}


def test_category_bar_admin_order_style_and_empty(admin_user):
    men, women = Category.objects.get(slug="men"), Category.objects.get(slug="women")
    HomeSection.objects.create(type="category_bar", sort_order=0, config={"categoryIds": [str(men.id), str(women.id)], "showEmpty": True, "style": "circles", "quickFilters": ["sale", "bogus"]})
    sec = render_home(None, "sw")["sections"][0]
    assert [i["slug"] for i in sec["items"]] == ["men", "women"] and sec["items"][1]["name"] == "Wanawake"
    assert sec["style"] == "circles" and sec["quickFilters"] == ["sale"]


def test_category_bar_hidden_when_nothing_to_show(db):
    HomeSection.objects.create(type="category_bar", sort_order=0, config={})
    assert render_home(None)["sections"] == []
