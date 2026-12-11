"""Milestone 8 — "Push to customers" from the product editor: defaults from the product, a campaign with the product,
the outbox in sandbox, "Send test to me", quiet hours, frequency caps, opt-outs and the region-by-store audience."""
from __future__ import annotations

from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

import pytest
from django.contrib.gis.geos import Point
from django.utils import timezone

from accounts.models import User
from catalog.models import Category, Product
from conftest import admin_client
from core import settings_service
from marketing.models import Campaign, CampaignDelivery
from marketing.product_push import capped_user_ids, quiet_until
from marketing.tasks import send_campaign
from notifications.models import PushOutbox, PushToken

pytestmark = pytest.mark.django_db
DAR = ZoneInfo("Africa/Dar_es_Salaam")


@pytest.fixture
def push_rules():
    settings_service.update("push", {"provider": "sandbox", "quietHoursEnabled": False, "marketingMaxPerDay": 1, "marketingMaxPerWeek": 3})


@pytest.fixture
def jeans(db):
    cat = Category.objects.filter(parent__isnull=True).first() or Category.objects.create(name="Women", slug="women-m8", path="women-m8")
    return Product.objects.create(title="Wide-leg jeans", slug="wide-leg-jeans", tagline="High rise, raw hem", primary_category=cat, status="PUBLISHED", currency="TZS", min_price=89000)


def _fans(n: int, prefix: str = "7541") -> list[User]:
    return [User.objects.create(phone=f"+255{prefix}{i:05d}", name=f"Fan {i}", phone_verified_at="2026-01-01T00:00:00Z") for i in range(n)]


def test_composer_defaults_and_sandbox_send_opens_the_product(push_rules, jeans, admin_user, django_capture_on_commit_callbacks):
    c = admin_client(admin_user)
    s = c.get(f"/v1/admin/products/{jeans.id}/push").json()
    assert s["defaults"] == {"title": "Wide-leg jeans", "body": "High rise, raw hem · TZS 89,000", "bodySw": "TZS 89,000"}
    assert s["route"] == "/p/wide-leg-jeans" and s["sandbox"] is True and s["pushes"] == []

    fans = _fans(3)
    PushToken.objects.create(user=fans[0], token="fcm-a", provider="fcm", platform="android", app="customer")
    r = c.post(f"/v1/admin/products/{jeans.id}/push", {"title": "", "body": "", "audience": {"segment": "all"}}, format="json")
    assert r.status_code == 201, r.content
    camp = Campaign.objects.get(id=r.json()["id"])
    assert camp.product_ids == [str(jeans.id)] and camp.title == "Wide-leg jeans" and camp.body.startswith("High rise")
    send_campaign(str(camp.id))  # the task (eager here) — sandbox writes the outbox
    rows = PushOutbox.objects.filter(source="campaign")
    assert rows.count() == 3 and all(r.data["route"] == "/p/wide-leg-jeans" for r in rows)
    camp.refresh_from_db()
    assert camp.status == "SENT" and camp.stats["delivered"] == 1 and camp.stats["capped"] == 0
    # The product page lists it with its stats.
    s = c.get(f"/v1/admin/products/{jeans.id}/push").json()
    assert s["pushes"][0]["stats"]["recipients"] == 3 and s["pushes"][0]["route"] == "/p/wide-leg-jeans"


def test_send_test_to_me_reaches_only_my_devices(push_rules, jeans, admin_user):
    c = admin_client(admin_user)
    r = c.post(f"/v1/admin/products/{jeans.id}/push", {"test": True, "title": "Try me", "body": "Only for you"}, format="json")
    assert r.status_code == 200 and r.json()["sandbox"] is True
    row = PushOutbox.objects.get(admin=admin_user)
    assert row.title == "Try me" and row.data["test"] == "1" and row.data["productSlug"] == "wide-leg-jeans"
    assert not Campaign.objects.exists()  # a test isn't a campaign
    settings_service.update("push", {"provider": "fcm_apns", "fcmServiceAccountJson": ""})
    r = c.post(f"/v1/admin/products/{jeans.id}/push", {"test": True}, format="json")
    assert r.status_code == 400 and "no device" in r.json()["message"]


def test_only_published_products_and_future_times(push_rules, jeans, admin_user):
    c = admin_client(admin_user)
    past = (timezone.now() - timedelta(hours=1)).isoformat()
    assert c.post(f"/v1/admin/products/{jeans.id}/push", {"scheduledAt": past}, format="json").status_code == 400
    later = (timezone.now() + timedelta(days=1)).isoformat()
    r = c.post(f"/v1/admin/products/{jeans.id}/push", {"scheduledAt": later}, format="json")
    assert r.status_code == 201 and r.json()["status"] == "SCHEDULED"
    Product.objects.filter(pk=jeans.pk).update(status="DRAFT")
    r = c.post(f"/v1/admin/products/{jeans.id}/push", {}, format="json")
    assert r.status_code == 409 and r.json()["code"] == "not_published"


def test_quiet_hours_window_and_deferral(jeans, admin_user):
    settings_service.update("push", {"provider": "sandbox", "quietHoursEnabled": True, "quietHoursStart": "21:00", "quietHoursEnd": "08:00"})
    at = lambda h, m=0: datetime(2026, 12, 11, h, m, tzinfo=DAR)  # noqa: E731
    assert quiet_until(at(12)) is None and quiet_until(at(20, 59)) is None
    assert quiet_until(at(22)) == datetime(2026, 12, 12, 8, 0, tzinfo=DAR)
    assert quiet_until(at(6, 30)) == datetime(2026, 12, 11, 8, 0, tzinfo=DAR)
    settings_service.update("push", {"quietHoursStart": "00:00", "quietHoursEnd": "23:59"})  # always quiet
    _fans(2)
    camp = Campaign.objects.create(name="Night", channel="push", body="Shh", audience={}, product_ids=[str(jeans.id)], created_by=admin_user)
    out = send_campaign(str(camp.id))
    camp.refresh_from_db()
    assert "deferredUntil" in out and camp.status == "SCHEDULED" and camp.stats["quietHoursDeferred"] is True
    assert not PushOutbox.objects.filter(source="campaign").exists()


def test_frequency_caps_skip_people_who_had_enough(push_rules, jeans, admin_user):
    a, b = _fans(2)
    earlier = Campaign.objects.create(name="Earlier", channel="push", body="x", audience={}, status="SENT", created_by=admin_user)
    CampaignDelivery.objects.create(campaign=earlier, user=a, devices=1, delivered=True)
    assert capped_user_ids([a.id, b.id]) == {a.id}
    camp = Campaign.objects.create(name="Today", channel="push", body="New jeans", audience={}, product_ids=[str(jeans.id)], created_by=admin_user)
    stats = send_campaign(str(camp.id))
    assert stats["capped"] == 1 and stats["audience"] == 2
    assert set(PushOutbox.objects.filter(source="campaign").values_list("user_id", flat=True)) == {b.id}
    # Weekly cap: three last week → capped even with no push today.
    settings_service.update("push", {"marketingMaxPerDay": 0, "marketingMaxPerWeek": 1})
    assert capped_user_ids([a.id, b.id], exclude_campaign=camp) == {a.id}


def test_opt_outs_and_region_by_nearest_store(push_rules, jeans, admin_user):
    from commerce.models import SavedPlace
    from inventory.models import Store
    from marketing.campaigns import audience_queryset

    near, far, out = _fans(3)
    out.notification_prefs = {"marketing": False}
    out.save(update_fields=["notification_prefs"])
    mlimani = Store.objects.create(code="mlimani-m8", name="Mlimani", address="Sam Nujoma Rd", location=Point(39.2295, -6.7735, srid=4326), serviceable_radius_m=5000)
    SavedPlace.objects.create(user=near, address="Mikocheni", location=Point(39.24, -6.77, srid=4326), is_default=True)
    SavedPlace.objects.create(user=far, address="Kigamboni", location=Point(39.35, -6.90, srid=4326), is_default=True)
    SavedPlace.objects.create(user=out, address="Mikocheni", location=Point(39.24, -6.77, srid=4326), is_default=True)
    ids = set(audience_queryset({"storeIds": [str(mlimani.id)]}, "push").values_list("id", flat=True))
    assert ids == {near.id}  # far is outside the radius, out opted out of marketing
