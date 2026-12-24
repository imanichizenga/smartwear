from __future__ import annotations

import pytest

from accounts.models import User
from conftest import admin_client
from marketing.models import Story
from notifications.models import PushToken

pytestmark = pytest.mark.django_db


def test_campaign_reach_estimate_respects_audience_and_opt_outs(admin_user):
    from core import settings_service

    settings_service.update("push", {"provider": "fcm_apns"})  # live: push reach counts only customers with a device
    a = User.objects.create(phone="+255700000001", name="A", customer_type="WHOLESALE")
    b = User.objects.create(phone="+255700000002", name="B")
    User.objects.create(phone="+255700000003", name="C", notification_prefs={"sms": False})
    PushToken.objects.create(user=a, token="tok-a", platform="android")
    c = admin_client(admin_user)
    sms = c.post("/v1/admin/campaigns/estimate", {"channel": "sms", "audience": {}}, format="json").json()["audience"]
    assert sms == 2  # opted-out C excluded, A and B (no prefs set) included
    assert c.post("/v1/admin/campaigns/estimate", {"channel": "sms", "audience": {"customerTypes": ["WHOLESALE"]}}, format="json").json()["audience"] == 1
    assert c.post("/v1/admin/campaigns/estimate", {"channel": "push", "audience": {}}, format="json").json()["audience"] == 1
    assert b.id


def test_story_admin_out_includes_brand_id(admin_user):
    from catalog.models import Brand
    from catalog.tests.test_products import ready_image

    brand = Brand.objects.create(name="Pwani", slug="pwani")
    Story.objects.create(title="Glow", cover=ready_image(), brand=brand)
    items = admin_client(admin_user).get("/v1/admin/stories").json()["items"]
    assert items[0]["brandId"] == str(brand.id)


def test_story_look_includes_only_published_shopping_choices(admin_user):
    from catalog.services.products import upsert_product
    from catalog.tests.test_products import dress_payload, ready_image, store
    from marketing.models import Look, LookProductTag, StoryItem
    from marketing.services import stories_payload

    store()
    product = upsert_product(dress_payload(), admin=admin_user)
    media = ready_image()
    story = Story.objects.create(title="Shop", cover=media)
    look = Look.objects.create(media=media, published=True)
    LookProductTag.objects.create(look=look, product=product, x=0.5, y=0.5)
    StoryItem.objects.create(story=story, media=media, link={"type": "look", "id": str(look.id)})
    assert [p["slug"] for p in stories_payload(None)[0]["items"][0]["products"]] == [product.slug]
    product.status = "DRAFT"
    product.save()
    assert stories_payload(None)[0]["items"][0]["products"] == []
