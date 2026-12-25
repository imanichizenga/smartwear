"""Stock is only ever changed here, always with a StockMovement row (who, why, how much)."""
from __future__ import annotations

import logging

from django.contrib.gis.db.models.functions import Distance
from django.contrib.gis.geos import Point
from django.db import transaction
from django.db.models import F, Sum
from django.utils import timezone

from core.audit import audit
from core.exceptions import ApiError

from .models import InventoryLevel, StockMovement, StockTransfer, Store

logger = logging.getLogger(__name__)


def _level(store: Store, variant, lock: bool = True) -> InventoryLevel:
    qs = InventoryLevel.objects.select_for_update() if lock else InventoryLevel.objects
    lvl = qs.filter(store=store, variant=variant).first()
    if lvl is None:
        if not Store.objects.select_for_update().filter(pk=store.pk).exists():
            raise ApiError.conflict("store_deleted", "The store has been deleted. Refresh and try again.")
        lvl, _ = InventoryLevel.objects.get_or_create(store=store, variant=variant)
        if lock:
            lvl = InventoryLevel.objects.select_for_update().get(pk=lvl.pk)
    return lvl


@transaction.atomic
def set_stock(store: Store, variant, quantity: int, *, low_threshold: int | None = None, admin=None, reason: str = "count", note: str = "") -> InventoryLevel:
    if quantity < 0:
        raise ApiError.bad_request("Stock can't be negative")
    lvl = _level(store, variant)
    if quantity < lvl.reserved:
        raise ApiError.conflict("below_reserved", f"{lvl.reserved} units are reserved for open orders at {store.name}")
    delta = quantity - lvl.on_hand
    lvl.on_hand = quantity
    if low_threshold is not None:
        lvl.low_stock_threshold = low_threshold
    lvl.save()
    if delta:
        StockMovement.objects.create(store=store, variant=variant, delta_on_hand=delta, reason=reason, note=note[:240], actor=admin)
    _touch_product(variant)
    return lvl


@transaction.atomic
def adjust(store: Store, variant, delta: int, *, reason: str, note: str = "", admin=None, request=None) -> InventoryLevel:
    if reason not in dict(StockMovement.REASONS):
        raise ApiError.bad_request("Unknown adjustment reason")
    if not note and reason in ("adjust", "damage"):
        raise ApiError.bad_request("Add a short note explaining the adjustment")
    lvl = _level(store, variant)
    if lvl.on_hand + delta < lvl.reserved:
        raise ApiError.conflict("insufficient_stock", f"Only {lvl.on_hand - lvl.reserved} unreserved units at {store.name}")
    lvl.on_hand += delta
    lvl.save(update_fields=["on_hand", "updated_at"])
    StockMovement.objects.create(store=store, variant=variant, delta_on_hand=delta, reason=reason, note=note[:240], actor=admin)
    audit("inventory.adjust", "variant", variant.id, request=request, admin=admin, meta={"store": store.code, "delta": delta, "reason": reason})
    _touch_product(variant)
    return lvl


@transaction.atomic
def reserve_for_order(order, lines: list[tuple]) -> list[dict]:
    """Reserve locally first, then source any delivery shortfall from nearby branches."""
    stores = [order.store]
    if order.fulfilment == "delivery":
        point = order.destination
        others = _candidates(point.y if point else None, point.x if point else None, pickup=False)
        stores.extend(s for s in others if s.pk != order.store_id)
    # Lock in the same order regardless of which branch dispatches the order.
    locked = (
        InventoryLevel.objects.select_for_update()
        .filter(store__in=stores, variant__in=[v for v, _ in lines])
        .order_by("variant_id", "store_id")
    )
    levels = {(level.store_id, level.variant_id): level for level in locked}
    sourcing = []
    for variant, qty in lines:
        remaining = qty
        for store in stores:
            lvl = levels.get((store.id, variant.id))
            if not lvl or lvl.on_hand <= lvl.reserved:
                continue
            take = min(remaining, lvl.on_hand - lvl.reserved)
            lvl.reserved += take
            lvl.save(update_fields=["reserved", "updated_at"])
            StockMovement.objects.create(store=store, variant=variant, delta_reserved=take, reason="reserve", order=order)
            if store.id != order.store_id:
                sourcing.append({"storeCode": store.code, "sku": variant.sku, "qty": take})
            remaining -= take
            if not remaining:
                break
        if remaining:
            short = {"variantId": str(variant.id), "sku": variant.sku, "available": qty - remaining, "requested": qty}
            raise ApiError.conflict("out_of_stock", "Some items just sold out", details={"lines": [short]})
    return sourcing


@transaction.atomic
def _settle_reservations(order, *, sold: bool) -> None:
    """Apply only this order's outstanding reservations at their original branches."""
    balances = (
        StockMovement.objects.filter(order=order)
        .values("variant_id", "store_id")
        .annotate(qty=Sum("delta_reserved"))
        .filter(qty__gt=0)
        .order_by("variant_id", "store_id")
    )
    for row in balances:
        lvl = InventoryLevel.objects.select_for_update().get(store_id=row["store_id"], variant_id=row["variant_id"])
        qty = row["qty"]
        lvl.reserved -= qty
        if sold:
            lvl.on_hand -= qty
        lvl.save(update_fields=["reserved", "on_hand", "updated_at"])
        StockMovement.objects.create(store_id=lvl.store_id, variant_id=lvl.variant_id, delta_on_hand=-qty if sold else 0,
                                     delta_reserved=-qty, reason="sale" if sold else "release", order=order)
        _touch_product(lvl.variant)


def release_for_order(order) -> None:
    _settle_reservations(order, sold=False)


def commit_sale(order) -> None:
    _settle_reservations(order, sold=True)


def _touch_product(variant) -> None:
    from catalog.models import Product, ProductVariant
    from catalog.services.products import stock_by_variant

    ids = list(ProductVariant.objects.filter(product_id=variant.product_id, is_active=True).values_list("id", flat=True))
    in_stock = any(n > 0 for n in stock_by_variant(ids).values())
    Product.objects.filter(id=variant.product_id).exclude(in_stock=in_stock).update(in_stock=in_stock)


def _candidates(lat: float | None, lng: float | None, *, pickup: bool) -> list[Store]:
    qs = Store.objects.filter(is_active=True, **({"allows_pickup": True} if pickup else {"fulfils_delivery": True}))
    if lat is None or lng is None:
        stores = list(qs.order_by("sort_order", "name"))
        for s in stores:
            s.dist = None
        return stores
    return list(qs.annotate(dist=Distance("location", Point(lng, lat, srid=4326))).order_by("dist", "sort_order", "name", "pk"))


def _availability(stores: list[Store], lines: list[tuple]) -> dict:
    avail: dict = {}
    for lvl in InventoryLevel.objects.filter(variant_id__in=[v.id for v, _ in lines], store__in=stores).values("store_id", "variant_id").annotate(a=F("on_hand") - F("reserved")):
        avail[(lvl["store_id"], lvl["variant_id"])] = lvl["a"]
    return avail


def by_travel_time(stores: list[Store], lat: float | None, lng: float | None) -> list[Store]:
    """Maps §4: order candidate stores by traffic-aware travel time to the customer (Routes computeRouteMatrix,
    cached per store × ~100 m customer cell). Each store gets `travel_seconds` / `travel_meters`. Without a point,
    with one store, or when Routes fails (estimates only), the straight-line order is kept."""
    for s in stores:
        s.travel_seconds = s.travel_meters = None
    if lat is None or lng is None or len(stores) < 2:
        return stores
    from core.integrations import maps

    try:
        els = maps.get().route_matrix([(s.location.y, s.location.x) for s in stores], [(lat, lng)])
    except Exception as e:  # noqa: BLE001 — store choice must never fail on Routes
        logger.warning("route matrix for store choice failed: %s", e)
        return stores
    if not any(e["ok"] for e in els):
        return stores
    for e in els:
        stores[e["o"]].travel_seconds, stores[e["o"]].travel_meters = (e["durationSeconds"], e["distanceMeters"]) if e["ok"] else (None, None)
    straight = {s.id: k for k, s in enumerate(stores)}
    return sorted(stores, key=lambda s: (s.travel_seconds is None, s.travel_seconds or 0, straight[s.id]))


def nearest_store_with_stock(lat: float | None, lng: float | None, lines: list[tuple], *, pickup: bool = False) -> tuple[Store | None, float | None, list[Store]]:
    """Pickup needs a single branch. Delivery can consolidate stock from several."""
    stores = _candidates(lat, lng, pickup=pickup)
    avail = _availability(stores, lines) if lines else {}
    # With a destination, dispatch from the closest branch. Stock determines
    # whether delivery is possible, never which branch is closest.
    if not pickup and stores and stores[0].dist is not None:
        if all(sum(max(0, avail.get((s.id, v.id), 0)) for s in stores) >= q for v, q in lines):
            return stores[0], stores[0].dist.m, stores
        return None, None, stores

    # Pickup needs one fully stocked store. Without coordinates, retain the
    # configured branch order and prefer a store that can fill the cart.
    for store in stores:
        if all(avail.get((store.id, v.id), 0) >= q for v, q in lines):
            return store, store.dist.m if store.dist is not None else None, stores
    if not pickup and stores and all(sum(avail.get((s.id, v.id), 0) for s in stores) >= q for v, q in lines):
        # Use the first contributor for manual delivery with split stock.
        for store in stores:
            if any(avail.get((store.id, v.id), 0) > 0 for v, _ in lines):
                return store, store.dist.m if store.dist is not None else None, stores
    return None, None, stores


def store_choice(lat: float | None, lng: float | None, lines: list[tuple]) -> dict:
    store, distance, stores = nearest_store_with_stock(lat, lng, lines)
    return {
        "store": store,
        "distanceMeters": distance,
        "coverage": "full" if store else None,
        "reason": None if store else ("out_of_stock" if stores else "no_store"),
    }


@transaction.atomic
def ship_transfer(t: StockTransfer, *, admin=None) -> None:
    if t.status != "DRAFT":
        raise ApiError.conflict("bad_status", "Only draft transfers can be shipped")
    from catalog.models import ProductVariant

    for line in t.lines:
        v = ProductVariant.objects.get(id=line["variantId"])
        lvl = _level(t.from_store, v)
        if lvl.on_hand - lvl.reserved < line["qty"]:
            raise ApiError.conflict("insufficient_stock", f"{v.sku}: only {lvl.on_hand - lvl.reserved} available at {t.from_store.name}")
        lvl.on_hand -= line["qty"]
        lvl.save(update_fields=["on_hand", "updated_at"])
        StockMovement.objects.create(store=t.from_store, variant=v, delta_on_hand=-line["qty"], reason="transfer_out", transfer=t, actor=admin)
        _touch_product(v)
    t.status, t.shipped_at = "IN_TRANSIT", timezone.now()
    t.save(update_fields=["status", "shipped_at"])


@transaction.atomic
def receive_transfer(t: StockTransfer, *, admin=None) -> None:
    if t.status != "IN_TRANSIT":
        raise ApiError.conflict("bad_status", "Only shipped transfers can be received")
    from catalog.models import ProductVariant

    for line in t.lines:
        v = ProductVariant.objects.get(id=line["variantId"])
        lvl = _level(t.to_store, v)
        lvl.on_hand += line["qty"]
        lvl.save(update_fields=["on_hand", "updated_at"])
        StockMovement.objects.create(store=t.to_store, variant=v, delta_on_hand=line["qty"], reason="transfer_in", transfer=t, actor=admin)
        _touch_product(v)
    t.status, t.received_at = "RECEIVED", timezone.now()
    t.save(update_fields=["status", "received_at"])
