"""Milestone 2: the nearest delivering store is chosen and named, the
address is auto-confirmed only from a good GPS fix, and stores can be registered on site from the admin."""
from __future__ import annotations

import pytest
from django.contrib.gis.geos import Point

from catalog.models import ProductVariant
from catalog.services.products import upsert_product
from catalog.tests.test_products import dress_payload, ready_image, store
from commerce.models import Order
from commerce.services.checkout import location_confirmation
from conftest import admin_client, user_client
from core import settings_service
from inventory.models import InventoryLevel, Store
from inventory.services import commit_sale, release_for_order, reserve_for_order, set_stock, store_choice

pytestmark = pytest.mark.django_db

MIKOCHENI = (-6.7700, 39.2420)  # ~4.5 km from Masaki, ~3 km from Mlimani
BAGAMOYO = (-6.4420, 38.9040)  # ~50 km away


@pytest.fixture
def two_stores(admin_user, customer):
    masaki = store()
    mlimani = Store.objects.create(code="mlimani", name="Room Of Jeans · Mlimani City", address="Mlimani City Mall", location=Point(39.2213, -6.7722, srid=4326))
    upsert_product(dress_payload(), admin=admin_user)  # ZURI-* in stock at Masaki only
    second = upsert_product(dress_payload(title="Kitenge shirt", variants=[{"sku": "KIT-1", "retailPrice": 40000, "stock": []}], optionTypes=[], media=[{"mediaId": str(ready_image().id), "role": "gallery", "alt": "x"}]), admin=admin_user)
    kit = ProductVariant.objects.get(product=second, sku="KIT-1")
    zuri = ProductVariant.objects.get(sku="ZURI-IVO-M")
    customer.phone_verified_at = "2026-01-01T00:00:00Z"
    customer.save()
    return {"masaki": masaki, "mlimani": mlimani, "zuri": zuri, "kit": kit, "customer": customer}


def test_nearest_delivery_branch_stays_the_same_when_local_stock_runs_out(two_stores):
    w = two_stores
    set_stock(w["mlimani"], w["zuri"], 3)
    c = store_choice(*MIKOCHENI, [(w["zuri"], 1)])
    assert c["coverage"] == "full" and c["store"] == w["mlimani"]  # Mlimani is closer to Mikocheni
    InventoryLevel.objects.filter(store=w["mlimani"]).update(on_hand=0)
    c = store_choice(*MIKOCHENI, [(w["zuri"], 1)])
    assert c["store"] == w["mlimani"] and 2200 < c["distanceMeters"] < 2500


def test_one_delivery_store_serves_distant_addresses(two_stores):
    w = two_stores
    Store.objects.filter(pk=w["masaki"].pk).update(serviceable_radius_m=2000)
    Store.objects.filter(pk=w["mlimani"].pk).update(fulfils_delivery=False)
    for point in (MIKOCHENI, BAGAMOYO):
        assert store_choice(*point, [(w["zuri"], 1)])["store"] == w["masaki"]
    assert store_choice(*BAGAMOYO, [(w["zuri"], 99)])["reason"] == "out_of_stock"


def _quote(client, at):
    return client.post("/v1/checkout/quote", {"lat": at[0], "lng": at[1]}, format="json").json()


def test_quote_names_the_store_with_distance_and_eta(two_stores):
    c = user_client(two_stores["customer"])
    c.post("/v1/cart/items", {"variantId": str(two_stores["zuri"].id), "qty": 1}, format="json")
    q = _quote(c, MIKOCHENI)
    assert q["canPlace"], q["problems"]
    st = q["store"]
    assert st["name"] == two_stores["mlimani"].name and st["coverage"] == "full"
    assert st["distanceMeters"] > 0 and st["etaMinMinutes"] and st["etaMaxMinutes"] >= st["etaMinMinutes"]


def test_same_cart_follows_the_delivery_point(two_stores):
    w = two_stores
    set_stock(w["mlimani"], w["zuri"], 1)
    c = user_client(w["customer"])
    c.post("/v1/cart/items", {"variantId": str(w["zuri"].id), "qty": 1}, format="json")
    for branch in (w["mlimani"], w["masaki"], w["mlimani"]):
        q = _quote(c, (branch.location.y + 0.0002, branch.location.x))
        assert q["canPlace"], q["problems"]
        assert q["store"]["name"] == branch.name


@pytest.mark.parametrize("client_fields", [{}, {"preferNearestStore": True}], ids=["mobile", "web"])
def test_checkout_consolidates_at_the_nearest_branch(two_stores, client_fields):
    w = two_stores
    near, far = w["mlimani"], w["masaki"]
    set_stock(near, w["zuri"], 1)
    set_stock(far, w["zuri"], 2)
    client = user_client(w["customer"])
    client.post("/v1/cart/items", {"variantId": str(w["zuri"].id), "qty": 2}, format="json")
    assert _quote(client, MIKOCHENI)["store"]["id"] == str(near.pk)
    data = {**client_fields, "deliveryOptionId": "standard"}
    for branch in (far, near):
        data.update(lat=branch.location.y + 0.0002, lng=branch.location.x)
        q = client.post("/v1/checkout/quote", data, format="json").json()
        assert q["canPlace"] and q["store"]["id"] == str(branch.pk)
        assert next(o for o in q["options"] if o["kind"] == "pickup")["store"]["id"] == str(far.pk)
    data.update(paymentMethod="CASH_ON_DELIVERY", expectedTotal=q["cart"]["total"])
    result = client.post("/v1/orders", data, format="json")
    assert result.status_code == 201, result.json()
    assert Order.objects.get(pk=result.json()["id"]).store_id == near.pk
    assert set(InventoryLevel.objects.filter(variant=w["zuri"]).values_list("store_id", "reserved")) == {(near.pk, 1), (far.pk, 1)}


def test_nearest_dispatch_still_requires_stock(two_stores):
    line = [(two_stores["zuri"], 999)]
    assert store_choice(*MIKOCHENI, line)["reason"] == "out_of_stock"


def test_long_distance_delivery_with_pickup_still_optional(two_stores):
    c = user_client(two_stores["customer"])
    c.post("/v1/cart/items", {"variantId": str(two_stores["zuri"].id), "qty": 1}, format="json")
    q = _quote(c, BAGAMOYO)
    assert q["canPlace"] and not q["problems"]
    assert q["selectedOptionId"] in ("express", "standard")
    assert all(o["available"] for o in q["options"])
    assert q["store"]["distanceMeters"] > 35000


@pytest.mark.parametrize("sold", [False, True])
def test_delivery_combines_stock_and_settles_each_branch(two_stores, sold):
    w = two_stores
    set_stock(w["mlimani"], w["kit"], 2)
    set_stock(w["mlimani"], w["zuri"], 1)
    c = user_client(w["customer"])
    for key, qty in (("zuri", 2), ("kit", 1)):
        c.post("/v1/cart/items", {"variantId": str(w[key].id), "qty": qty}, format="json")
    q = _quote(c, MIKOCHENI)
    assert q["canPlace"] and not q["problems"]
    assert q["store"]["id"] == str(w["mlimani"].id)
    assert not next(o for o in q["options"] if o["kind"] == "pickup")["available"]
    r = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard"}, format="json")
    assert r.status_code == 201, r.json()
    order = Order.objects.get(id=r.json()["id"])
    levels = list(InventoryLevel.objects.filter(reserved__gt=0))
    assert {(level.store_id, level.variant_id, level.reserved) for level in levels} == {
        (w["mlimani"].id, w["kit"].id, 1), (w["mlimani"].id, w["zuri"].id, 1), (w["masaki"].id, w["zuri"].id, 1),
    }
    (commit_sale if sold else release_for_order)(order)
    for level in levels:
        before = level.on_hand
        level.refresh_from_db()
        assert level.reserved == 0 and level.on_hand == before - int(sold)


def test_shortage_rolls_back_other_reservations(two_stores):
    from core.exceptions import ApiError

    w = two_stores
    order = Order.objects.create(store=w["masaki"], number="stock-race", user=w["customer"], total=100,
                                 subtotal=100, payment_method="CASH_ON_DELIVERY", fulfilment="delivery")
    with pytest.raises(ApiError, match="sold out"):
        reserve_for_order(order, [(w["zuri"], 1), (w["kit"], 1)])
    assert not InventoryLevel.objects.filter(reserved__gt=0).exists()


# ------------------------------------------------------------------ auto-confirm thresholds


@pytest.mark.parametrize(("accuracy", "expected"), [(5, "auto"), (50, "auto"), (50.1, "pin"), (400, "pin"), (None, "pin"), (-1, "pin")])
def test_auto_confirm_threshold(db, accuracy, expected):
    assert location_confirmation(*MIKOCHENI, accuracy)["confirm"] == expected


def test_auto_confirm_threshold_is_a_setting(db):
    settings_service.update("checkout", {"autoConfirmAccuracyMeters": 20})
    assert location_confirmation(*MIKOCHENI, 30)["confirm"] == "pin"
    assert location_confirmation(*MIKOCHENI, 20)["confirm"] == "auto"


def test_reverse_geocode_returns_confirmation_and_a_nearby_saved_place(customer):
    c = user_client(customer)
    c.post("/v1/me/places", {"kind": "home", "lat": MIKOCHENI[0] + 0.0005, "lng": MIKOCHENI[1], "address": "Plot 12, Mikocheni B", "area": "Mikocheni"}, format="json")
    r = c.get("/v1/maps/reverse", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "accuracy": 18}).json()
    assert r["confirm"] == "auto" and r["nearSaved"]["kind"] == "home" and 40 < r["nearSaved"]["distanceMeters"] < 70
    far = c.get("/v1/maps/reverse", {"lat": MIKOCHENI[0] + 0.01, "lng": MIKOCHENI[1], "accuracy": 120}).json()
    assert far["confirm"] == "pin" and far["nearSaved"] is None
    assert "confirm" not in c.get("/v1/maps/reverse", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}).json()  # old clients unchanged


def test_public_config_exposes_location_thresholds(api, db):
    ck = api.get("/v1/config/public").json()["checkout"]
    # Maps §2: refine until 15 m or 10 s; "high" confidence = ≤ 15 m from ≥ 2 agreeing fixes, never older than 10 s.
    assert (ck["autoConfirmAccuracyMeters"], ck["locateTargetAccuracyMeters"], ck["locateTimeoutSeconds"], ck["savedPlaceNearMeters"]) == (50, 15, 10, 150)
    assert (ck["highConfidenceAccuracyMeters"], ck["highConfidenceMinSamples"], ck["maxFixAgeSeconds"], ck["geolocationFallback"], ck["streetViewPreview"]) == (15, 2, 10, True, True)


# ------------------------------------------------------------------ on-site registration (admin)


def test_register_this_location_records_gps_accuracy_and_who(admin_user):
    a = admin_client(admin_user)
    r = a.post("/v1/admin/stores", {"name": "Room Of Jeans · Sinza", "address": "Shekilango Rd", "area": "Sinza", "location": {"lat": -6.7801, "lng": 39.2235},
                                    "registration": {"accuracyMeters": 12.4}, "serviceableRadiusMeters": 8000, "fulfilsDelivery": True, "allowsPickup": True}, format="json")
    assert r.status_code == 201, r.json()
    s = r.json()
    assert s["registration"]["accuracyMeters"] == 12.4 and s["registration"]["by"] == "Owner" and s["registration"]["at"]
    sid = s["id"]
    # Editing other fields keeps the registration; dragging the pin by hand clears it.
    assert a.patch(f"/v1/admin/stores/{sid}", {"phone": "+255754100009", "location": {"lat": -6.7801, "lng": 39.2235}}, format="json").json()["registration"]["accuracyMeters"] == 12.4
    assert a.patch(f"/v1/admin/stores/{sid}", {"location": {"lat": -6.7810, "lng": 39.2240}}, format="json").json()["registration"] is None


def test_delete_stocked_store_is_blocked(admin_user, two_stores):
    shop = two_stores["masaki"]
    response = admin_client(admin_user).delete(f"/v1/admin/stores/{shop.pk}")
    assert response.status_code == 409
    assert shop.inventory.filter(on_hand__gt=0).exists()


def test_delete_unused_store(admin_user):
    client = admin_client(admin_user)
    created = client.post("/v1/admin/stores", {"name": "Remote", "address": "Sinza", "location": {"lat": -6.78, "lng": 39.22}}, format="json")
    assert created.status_code == 201 and created.json()["registration"] is None
    path = f"/v1/admin/stores/{created.json()['id']}"
    impact = client.get(path).json()
    assert client.delete(path, {"confirmation": "wrong", "impact": impact}, format="json").status_code == 409
    assert client.delete(path, {"confirmation": impact["confirmation"], "impact": impact}, format="json").status_code == 200
    assert client.delete(path).status_code == 404


def test_register_rejects_nonsense(admin_user):
    a = admin_client(admin_user)
    r = a.post("/v1/admin/stores", {"name": "X", "address": "Y", "location": {"lat": -6.78, "lng": 39.22}, "registration": {"accuracyMeters": -3}}, format="json")
    assert r.status_code == 400 and "accuracy" in r.json()["message"]
    r = a.post("/v1/admin/stores", {"name": "X", "address": "Y", "location": {"lat": -6.78, "lng": 39.22}, "serviceableRadiusMeters": 50}, format="json")
    assert r.status_code == 400 and r.json()["details"]["field"] == "serviceableRadiusMeters"


def test_confirm_deletes_only_store_data(admin_user, two_stores):
    from catalog.models import Product, ProductMedia
    from media.models import Media

    client = admin_client(admin_user)
    store = two_stores["masaki"]
    path = f"/v1/admin/stores/{store.pk}"
    impact = client.get(path).json()
    assert impact["units"] > 0
    data = {"confirmation": impact["confirmation"], "impact": impact}
    set_stock(store, two_stores["zuri"], 123)
    assert client.delete(path, data, format="json").status_code == 409
    data["impact"] = client.get(path).json()
    counts = [model.objects.count() for model in (Product, ProductVariant, ProductMedia, Media)]
    assert client.delete(path, data, format="json").status_code == 200
    assert not Store.objects.filter(pk=store.pk).exists()
    assert not InventoryLevel.objects.filter(store_id=store.id).exists()
    assert counts == [model.objects.count() for model in (Product, ProductVariant, ProductMedia, Media)]


def test_reserved_store_is_blocked(admin_user, two_stores):
    client = admin_client(admin_user)
    store = two_stores["masaki"]
    store.inventory.filter(on_hand__gt=0).update(reserved=1)
    path = f"/v1/admin/stores/{store.pk}"
    impact = client.get(path).json()
    assert impact["blocked"]
    assert client.delete(path, {"confirmation": impact["confirmation"], "impact": impact}, format="json").status_code == 409


def test_completed_orders_retain_store_history(admin_user, two_stores):
    client = admin_client(admin_user)
    shop = two_stores["masaki"]
    order = Order.objects.create(store=shop, number="shop-history", user=two_stores["customer"], total=100, subtotal=100, payment_method="CASH_ON_DELIVERY")
    path = f"/v1/admin/stores/{shop.pk}"
    assert client.get(path).json()["blocked"]
    order.status = "DELIVERED"
    order.save()
    impact = client.get(path).json()
    assert not impact["blocked"]
    assert client.delete(path, {"confirmation": impact["confirmation"], "impact": impact}, format="json").status_code == 200
    assert not Store.objects.filter(pk=shop.pk).exists()
    assert Order.objects.get(pk=order.pk).store.name == shop.name


def test_media_used_by_variant_cannot_be_deleted(admin_user, two_stores):
    m = ready_image()
    two_stores["zuri"].media.add(m)
    assert admin_client(admin_user).delete(f"/v1/media/{m.pk}").status_code == 409
