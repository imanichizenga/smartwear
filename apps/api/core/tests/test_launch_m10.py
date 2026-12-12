"""M10 §6 — launch switches: demo commands refuse production, "Clean demo data" (once), the soft-launch service area
with a waitlist, the order throttle, maintenance (shopping pauses, riders and webhooks keep working) and the
privacy-respecting funnel."""
from __future__ import annotations

import pytest
from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import override_settings
from rest_framework.test import APIClient

from accounts.models import User
from catalog.models import Product
from commerce.models import Order
from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import admin_client, user_client
from core import funnel, launch, settings_service
from core.models import AreaWaitlist, FunnelDaily
from delivery.models import Rider
from delivery.tests.test_dispatch_m3 import _assigned, _order

pytestmark = pytest.mark.django_db


# ------------------------------------------------------------------ demo guard
def test_every_demo_command_carries_the_production_guard():
    from core.management.commands import seed, seed_extra, seed_more
    from delivery.management.commands import demo_ops, simulate_delivery, simulate_rider
    from social.management.commands import simulate_social

    for mod in (seed, seed_extra, seed_more, demo_ops, simulate_delivery, simulate_rider, simulate_social):
        assert issubclass(mod.Command, launch.DemoCommand), mod.__name__


@override_settings(APP_ENV="production")
def test_demo_commands_refuse_production_without_the_flag():
    with pytest.raises(CommandError, match="--i-know-this-is-production"):
        call_command("demo_ops")


@override_settings(APP_ENV="staging")
def test_staging_runs_demo_commands():
    assert not launch.is_production()


# ------------------------------------------------------------------ clean demo data
def test_clean_demo_data_removes_demo_people_and_their_orders_once(world, admin_user):  # noqa: F811
    world["customer"].phone = "+255713000999"
    world["customer"].save(update_fields=["phone"])
    world["riderUser"].phone = "+255754000101"
    world["riderUser"].save(update_fields=["phone"])
    _order(world)
    real = User.objects.create(phone="+255754999888", name="Real Shopper")
    assert launch.demo_data_summary()["orders"] == 1 and launch.demo_data_summary()["riders"] == 1
    c = admin_client(admin_user)
    assert c.post("/v1/admin/launch/clean-demo", {"confirm": "yes"}, format="json").status_code == 400
    r = c.post("/v1/admin/launch/clean-demo", {"confirm": "CLEAN DEMO DATA"}, format="json")
    assert r.status_code == 200 and r.json()["removed"]["orders"] == 1
    assert not Order.objects.exists() and not Rider.objects.exists()
    assert User.objects.filter(pk=real.pk).exists() and Product.objects.exists()  # the catalog and real people stay
    assert settings_service.get("launch").demoCleanedAt
    again = c.post("/v1/admin/launch/clean-demo", {"confirm": "CLEAN DEMO DATA"}, format="json")
    assert again.status_code == 409 and again.json()["code"] == "already_cleaned"


# ------------------------------------------------------------------ service area + waitlist
def test_outside_the_launch_zones_checkout_offers_the_waitlist(world):  # noqa: F811
    settings_service.update("launch", {"serviceAreaZoneIds": ["00000000-0000-0000-0000-000000000000"]})
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    q = c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard"}, format="json").json()
    assert any(x["reason"] == "outside_service_area" for x in q["problems"])
    assert q["store"] is None and q["route"] is None  # no "Delivering from…" card
    deliveries = [o for o in q["options"] if o["kind"] != "pickup"]
    assert deliveries and all(not o["available"] and o["reason"] == "outside_service_area" for o in deliveries)
    assert q["selectedOptionId"] in (None, *[o["id"] for o in q["options"] if o["kind"] == "pickup"])
    r = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard", "paymentMethod": "CASH_ON_DELIVERY"}, format="json")
    assert r.status_code in (400, 409)
    assert not Order.objects.exists()
    # "Tell me when you deliver here": signed in, the account's phone is used.
    assert c.post("/v1/launch/notify", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "area": "Mikocheni"}, format="json").status_code == 200
    assert c.post("/v1/launch/notify", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "area": "Mikocheni"}, format="json").status_code == 200
    assert AreaWaitlist.objects.filter(phone=world["customer"].phone, area="Mikocheni").count() == 1


def test_inside_the_launch_zones_nothing_changes(world):  # noqa: F811
    from django.contrib.gis.geos import Polygon

    from delivery.models import DeliveryZone

    lat, lng = MIKOCHENI
    z = DeliveryZone.objects.create(name="Launch", polygon=Polygon(((lng - .05, lat - .05), (lng + .05, lat - .05), (lng + .05, lat + .05), (lng - .05, lat + .05), (lng - .05, lat - .05)), srid=4326))
    settings_service.update("launch", {"serviceAreaZoneIds": [str(z.id)]})
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    q = c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").json()
    assert not any(x["reason"] == "outside_service_area" for x in q["problems"])


def test_waitlist_needs_a_valid_phone_when_signed_out():
    c = APIClient()
    assert c.post("/v1/launch/notify", {"lat": -6.7, "lng": 39.2}, format="json").status_code == 400
    assert c.post("/v1/launch/notify", {"phone": "12", "lat": -6.7, "lng": 39.2}, format="json").status_code == 400
    assert c.post("/v1/launch/notify", {"phone": "0754 123 456", "lat": -6.7, "lng": 39.2, "area": "Goba"}, format="json").status_code == 200
    assert AreaWaitlist.objects.get().phone == "+255754123456"


def test_admin_sees_the_launch_panel_and_exports_the_waitlist(admin_user):
    AreaWaitlist.objects.create(phone="+255754123456", lat=-6.7, lng=39.2, area="Goba")
    c = admin_client(admin_user)
    d = c.get("/v1/admin/launch").json()
    assert d["appEnv"] in ("development", "staging", "production") and d["waitlist"]["count"] == 1 and "orders" in d["demo"]
    csv = c.get("/v1/admin/launch/waitlist", {"format": "csv"})
    assert csv.status_code == 200 and "+255754123456" in csv.content.decode()


# ------------------------------------------------------------------ order throttle
def test_busy_when_the_active_order_cap_is_reached(world):  # noqa: F811
    _order(world)
    settings_service.update("launch", {"maxActiveOrders": 1})
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    q = c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").json()
    assert any(x["reason"] == "busy" and x["blocking"] for x in q["problems"])
    settings_service.update("launch", {"maxActiveOrders": 0})
    q = c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").json()
    assert not any(x["reason"] == "busy" for x in q["problems"])


# ------------------------------------------------------------------ maintenance
def test_maintenance_pauses_shopping_but_riders_and_browsing_keep_working(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _assigned(world, admin_user)
    settings_service.update("features", {"maintenanceMode": True, "maintenanceMessage": "Back at 10:00", "maintenanceMessageSw": "Tutarudi saa 4:00"})
    c = user_client(world["customer"])
    r = c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    assert r.status_code == 503 and r.json() == {"code": "maintenance", "message": "Back at 10:00"} and r["Retry-After"] == "300"
    sw = c.post("/v1/orders", {}, format="json", HTTP_ACCEPT_LANGUAGE="sw")
    assert sw.status_code == 503 and sw.json()["message"] == "Tutarudi saa 4:00"
    assert c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").status_code == 503
    assert c.get("/v1/cart").status_code == 200  # reading the bag still works
    assert c.get("/v1/me/orders").status_code == 200  # and tracking
    assert APIClient().get("/v1/config/public").json()["features"]["maintenanceMode"] is True
    # The rider finishes the job in hand.
    with django_capture_on_commit_callbacks(execute=True):
        assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json").status_code == 200
    settings_service.update("features", {"maintenanceMode": False})
    assert c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json").status_code in (200, 201)


# ------------------------------------------------------------------ funnel
def test_funnel_counts_without_people(world, admin_user):  # noqa: F811
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard"}, format="json")
    anon = APIClient()
    r = anon.post("/v1/analytics/events", {"events": [{"name": "product_view", "platform": "app"}, {"name": "product_view", "platform": "web"}, {"name": "order_paid", "platform": "web"}, {"name": "nope", "platform": "app"}]}, format="json")
    assert r.json() == {"accepted": 2}  # clients can't claim server-side events
    counts = {(f.event, f.platform): f.count for f in FunnelDaily.objects.all()}
    assert counts[("add_to_bag", "server")] == 1 and counts[("order_placed", "server")] == 1
    assert counts[("product_view", "app")] == 1 and counts[("product_view", "web")] == 1
    assert {f.name for f in FunnelDaily._meta.get_fields()} == {"id", "day", "event", "platform", "count"}  # nothing personal
    rep = admin_client(admin_user).get("/v1/admin/reports/funnel").json()
    steps = {s["event"]: s for s in rep["steps"]}
    assert steps["product_view"]["count"] == 2 and steps["add_to_bag"]["fromPrevious"] == 50.0
    settings_service.update("launch", {"funnelAnalytics": False})
    funnel.record("add_to_bag")
    assert FunnelDaily.objects.get(event="add_to_bag").count == 1
    assert APIClient().get("/v1/config/public").json()["launch"] == {"funnelAnalytics": False}
