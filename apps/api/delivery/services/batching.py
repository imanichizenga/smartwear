"""
Maps §4 — batching: when a rider holds several orders, the best order of their store pickups and drop-offs
(core/integrations/route_optimization.py: Google Route Optimization when configured, else the local optimiser).

The plan lives on the rider (`Rider.route_plan`) and is re-optimised whenever their set of stops changes: a new
assignment, a pickup, a completion, a cancel or a hand-back (`schedule_replan`, after the transaction commits), or on
demand from Live Operations ("Optimise route"). One job — or none — clears it. Changes are pushed to the Rider app
(`rider.plan` on `rider.<id>`) and to Live Operations (`dispatch`).
"""
from __future__ import annotations

import logging
from typing import Any

from django.db import transaction
from django.utils import timezone

from core.integrations import route_optimization as ro
from notifications.realtime import broadcast

from .. import state
from ..models import DeliveryJob, Rider

logger = logging.getLogger(__name__)
TO_STORE = ("ACCEPTED", "STARTED", "AT_STORE")


def _shipments(jobs: list[DeliveryJob]) -> list[ro.Shipment]:
    out = []
    for j in jobs:
        o = j.order
        if o.destination is None:
            continue  # manual details with no pin: the rider calls the customer; nothing to route to
        out.append(ro.Shipment(
            id=str(j.id), dropoff=(j.dropoff.y, j.dropoff.x), pickup=(j.pickup.y, j.pickup.x) if j.status in TO_STORE else None,
            ready_at=o.ready_at, deliver_by=o.promised_by, label=o.number,
            meta={"orderId": str(o.id), "store": j.store.name, "area": o.destination_area or o.destination_label},
        ))
    return out


def plan_out(rider: Rider) -> dict[str, Any]:
    p = rider.route_plan or {}
    return {**p, "updatedAt": rider.route_plan_at.isoformat() if rider.route_plan_at else None} if p else {}


def replan(rider: Rider, *, force: bool = False) -> dict[str, Any]:
    jobs = list(DeliveryJob.objects.filter(rider=rider, status__in=state.RIDER_HOLDS).select_related("order", "store"))
    ships = _shipments(jobs)
    if len(ships) < 2 and not force:
        if rider.route_plan:
            Rider.objects.filter(pk=rider.pk).update(route_plan={}, route_plan_at=None)
            rider.route_plan, rider.route_plan_at = {}, None
            _announce(rider)
        return {}
    if not ships:
        return {}
    start = (rider.last_location.y, rider.last_location.x) if rider.last_location else (ships[0].pickup or ships[0].dropoff)
    plan = ro.optimize(start, ships, timezone.now())
    by_id = {s.id: s for s in ships}
    for st in plan["stops"]:
        st.update({k: v for k, v in by_id[st["shipment"]].meta.items()} | {"jobId": st["shipment"], "number": by_id[st["shipment"]].label})
    rider.route_plan, rider.route_plan_at = plan, timezone.now()
    Rider.objects.filter(pk=rider.pk).update(route_plan=plan, route_plan_at=rider.route_plan_at)
    _announce(rider)
    return plan_out(rider)


def _announce(rider: Rider) -> None:
    ev = {"type": "rider.plan", "riderId": str(rider.id), "plan": plan_out(rider)}
    broadcast(f"rider.{rider.id}", ev)
    broadcast("dispatch", ev)


def schedule_replan(rider_id) -> None:
    """After the current transaction: re-optimise in the background (the API call can take seconds)."""
    if not rider_id:
        return

    def go():
        from ..tasks import replan_rider

        try:
            replan_rider.delay(str(rider_id))
        except Exception as e:  # noqa: BLE001 — a broker hiccup must not fail the delivery step
            logger.warning("replan not queued: %s", e)

    transaction.on_commit(go)
