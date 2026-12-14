"""Admin → Live Operations (M5): the board (every active job with its problems), the job drawer (order, client,
rider), reasoned admin steps (arrived / complete), finished jobs and their route replay.

Everything here is read by `dispatch.view`; changing a job needs `dispatch.assign`. The board is the snapshot the
admin takes on every socket (re)connect — after that it only moves from `dispatch` room events (no polling)."""

from __future__ import annotations

from datetime import datetime, timedelta
from typing import Any

from django.db import transaction
from django.db.models import Count, Q
from django.db.models.functions import Coalesce
from django.utils import timezone
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import AdminPerm
from core import settings_service
from core.audit import audit
from core.exceptions import ApiError

from . import state
from .models import DeliveryJob, Rider, RiderLocationPing
from .services import dispatch

# The latest step a job took, in order: "stuck" is measured from it.
_STEP_FIELDS = ("searching_since", "accepted_at", "started_at", "at_store_at", "picked_up_at", "en_route_at", "arrived_at")
HOLDING = set(state.RIDER_HOLDS)
WAITING = {"SEARCHING", "OFFERED", "NO_RIDER"}


def last_step_at(j: DeliveryJob) -> datetime | None:
    times = [t for t in (getattr(j, f) for f in _STEP_FIELDS) if t]
    return max(times) if times else None


def job_problems(j: DeliveryJob, *, now: datetime | None = None, cfg=None) -> list[str]:
    """Why a job needs a dispatcher: `no_rider` (nobody took it within the alert time, or NO_RIDER), `stuck` (no step
    for `problemStuckMinutes`), `rider_offline` (the rider holding it went offline / silent), `eta_blown` (past the
    promised time + grace). Ordered by urgency."""
    now = now or timezone.now()
    cfg = cfg or settings_service.get("delivery.dispatch")
    o = j.order
    out: list[str] = []
    if j.status == "NO_RIDER" or (j.status in WAITING and j.searching_since and now - j.searching_since >= timedelta(minutes=cfg.noRiderAlertMinutes)):
        out.append("no_rider")
    r = j.rider if j.rider_id else None
    if j.status in HOLDING and r is not None:
        silent = r.last_seen_at is None or now - r.last_seen_at >= timedelta(minutes=cfg.problemRiderSilentMinutes)
        if r.presence == "OFFLINE" or silent:
            out.append("rider_offline")
        elif j.location_lost_at:
            out.append("location_lost")
    step = last_step_at(j)
    if j.status in HOLDING and step and now - step >= timedelta(minutes=cfg.problemStuckMinutes):
        out.append("stuck")
    if o.promised_by and o.status in state.ORDER_ACTIVE and now > o.promised_by + timedelta(minutes=cfg.problemEtaGraceMinutes):
        out.append("eta_blown")
    return out


def board_job(j: DeliveryJob, *, now: datetime, cfg) -> dict[str, Any]:
    from commerce.services.orders import sla

    o = j.order
    eta_at = j.eta_updated_at + timedelta(seconds=j.eta_seconds) if (j.eta_seconds is not None and j.eta_updated_at) else None
    return {
        "jobId": str(j.id), "orderId": str(o.id), "number": o.number, "status": j.status, "orderStatus": o.status, "placedAt": o.placed_at.isoformat(),
        "store": {"id": str(j.store_id), "name": j.store.name, "location": {"lat": j.pickup.y, "lng": j.pickup.x}},
        "dropoff": {"lat": j.dropoff.y, "lng": j.dropoff.x, "area": o.destination_area or o.destination_label},
        "customer": {"name": o.user.display_name if o.user_id else (o.contact_name or "")},
        "rider": {"id": str(j.rider_id), "name": j.rider.user.name, "presence": j.rider.presence} if j.rider_id else None,
        "etaSeconds": j.eta_seconds, "etaAt": eta_at.isoformat() if eta_at else None, "route": j.route_polyline or None, "routeLeg": j.route_leg or None, "routeTraffic": j.route_traffic or [],
        "searchingSince": j.searching_since.isoformat() if j.searching_since else None, "ready": o.ready_at is not None,
        "lastStepAt": (last_step_at(j) or o.placed_at).isoformat(), "promisedBy": o.promised_by.isoformat() if o.promised_by else None,
        "sla": sla(o), "problems": job_problems(j, now=now, cfg=cfg), "total": o.total, "currency": o.currency, "paymentMethod": o.payment_method, "paid": o.payment_status == "PAID",
        "items": getattr(j, "n_items", None) if getattr(j, "n_items", None) is not None else o.items.count(),
        "pendingOffers": getattr(j, "n_offers", 0) or 0,
    }


def board() -> dict[str, Any]:
    from inventory.models import Store

    from .models import DeliveryZone
    from .views import rider_admin_out, zone_out

    now = timezone.now()
    cfg = settings_service.get("delivery.dispatch")
    stores = [{"id": str(s.id), "name": s.name, "code": s.code, "location": {"lat": s.location.y, "lng": s.location.x}, "kind": s.kind} for s in Store.objects.filter(is_active=True)]
    riders = [rider_admin_out(r) for r in Rider.objects.filter(status="ACTIVE").exclude(presence="OFFLINE").select_related("user", "photo", "zone", "home_store").prefetch_related("vehicles", "stores", "documents")]
    jobs = (
        DeliveryJob.objects.filter(status__in=state.DELIVERY_ACTIVE + ["NO_RIDER"])
        .select_related("order__user", "store", "rider__user")
        .annotate(n_items=Count("order__items", distinct=True), n_offers=Count("offers", filter=Q(offers__status="PENDING"), distinct=True))
    )
    rows = [board_job(j, now=now, cfg=cfg) for j in jobs]
    # A rider holding a job who went offline is no longer in `riders` (online only) — keep them on the map.
    held = {r["rider"]["id"] for r in rows if r["rider"]} - {r["id"] for r in riders}
    if held:
        riders += [rider_admin_out(r) for r in Rider.objects.filter(id__in=held).select_related("user", "photo", "zone", "home_store").prefetch_related("vehicles", "stores", "documents")]
    # Maps §4: each batching rider's optimised stops, drawn on the map.
    plans = {str(r.id): r.route_plan for r in Rider.objects.filter(id__in=[x["id"] for x in riders]).exclude(route_plan={}).only("id", "route_plan")}
    for x in riders:
        x["plan"] = plans.get(x["id"]) or None
    return {
        "mode": cfg.mode, "stores": stores, "riders": riders, "jobs": rows, "zones": [zone_out(z) for z in DeliveryZone.objects.filter(is_active=True)], "serverTime": now.isoformat(),
        "problemSettings": {"stuckMinutes": cfg.problemStuckMinutes, "riderSilentMinutes": cfg.problemRiderSilentMinutes, "etaGraceMinutes": cfg.problemEtaGraceMinutes, "noRiderAlertMinutes": cfg.noRiderAlertMinutes},
    }


def _job(jid) -> DeliveryJob:
    j = DeliveryJob.objects.filter(id=jid).select_related("order__user", "store", "rider__user", "rider__photo").first()
    if j is None:
        raise ApiError.not_found("Delivery")
    return j


def _today_bounds(day: str | None = None) -> tuple[datetime, datetime]:
    d = timezone.localdate()
    if day:
        try:
            d = datetime.strptime(day, "%Y-%m-%d").date()
        except ValueError as e:
            raise ApiError.bad_request("day must be YYYY-MM-DD") from e
    start = timezone.make_aware(datetime.combine(d, datetime.min.time()))
    return start, start + timedelta(days=1)


def drawer(j: DeliveryJob) -> dict[str, Any]:
    """Everything the drawer's Order / Client / Rider tabs show, in one call."""
    from commerce.models import Order
    from commerce.services.orders import order_out, order_queryset

    from .views import rider_admin_out

    now = timezone.now()
    cfg = settings_service.get("delivery.dispatch")
    o = order_queryset().get(pk=j.order_id)
    od = order_out(o, viewer="admin")
    dest = od.get("destination") or {}
    client = {
        "id": str(o.user_id) if o.user_id else None, "name": o.user.display_name if o.user_id else (o.contact_name or ""), "phone": (o.user.phone if o.user_id else "") or o.contact_phone or "",
        "address": dest.get("address") or dest.get("label") or o.destination_label or "", "area": o.destination_area or "", "landmark": dest.get("landmark") or "",
        "location": {"lat": j.dropoff.y, "lng": j.dropoff.x},
        "pastOrders": Order.objects.filter(user_id=o.user_id).exclude(pk=o.pk).exclude(status__in=["CANCELLED", "FAILED"]).count() if o.user_id else 0,
    }
    rider = None
    if j.rider_id:
        r = Rider.objects.select_related("user", "photo", "zone", "home_store").prefetch_related("vehicles", "stores", "documents").get(pk=j.rider_id)
        start, end = _today_bounds()
        today = DeliveryJob.objects.filter(rider=r).filter(Q(accepted_at__gte=start, accepted_at__lt=end) | Q(status__in=state.RIDER_HOLDS)).select_related("order").order_by("-accepted_at")[:20]
        rider = rider_admin_out(r) | {
            "speedMps": r.last_speed_mps, "battery": r.last_battery, "lastSeenAt": r.last_seen_at.isoformat() if r.last_seen_at else None,
            "today": [{"jobId": str(x.id), "orderId": str(x.order_id), "number": x.order.number, "status": x.status, "earning": x.earning, "at": (x.completed_at or x.accepted_at or x.searching_since or now).isoformat()} for x in today],
        }
    return {
        "job": board_job(j, now=now, cfg=cfg) | {
            "steps": {f.removesuffix("_at"): (getattr(j, f).isoformat() if getattr(j, f) else None) for f in ("accepted_at", "started_at", "at_store_at", "picked_up_at", "en_route_at", "arrived_at", "completed_at", "cancelled_at")},
            "cancelReason": j.cancel_reason or None, "distanceMeters": j.distance_m, "earning": j.earning,
            "allowed": [t for t, actors in state.DELIVERY_TRANSITIONS.get(j.status, {}).items() if "admin" in actors],
        },
        "order": od, "client": client, "rider": rider,
    }


class AdminLiveBoardView(APIView):
    permission_classes = [AdminPerm("dispatch.view")]

    def get(self, request):
        return Response(board())


class AdminLiveJobView(APIView):
    permission_classes = [AdminPerm("dispatch.view")]

    def get(self, request, jid):
        return Response(drawer(_job(jid)))


class AdminLiveAdvanceView(APIView):
    """POST {to: ARRIVED|COMPLETED, reason, cashCollected?} — the dispatcher marks a step for the rider (phone dead,
    no GPS…). A reason is required and goes on the order timeline. COMPLETED from EN_ROUTE passes through ARRIVED."""

    permission_classes = [AdminPerm("dispatch.assign")]

    def post(self, request, jid):
        d = request.data or {}
        to = d.get("to")
        reason = (d.get("reason") or "").strip()[:240]
        if to not in ("ARRIVED", "COMPLETED"):
            raise ApiError.bad_request("to must be ARRIVED or COMPLETED")
        if len(reason) < 3:
            raise ApiError.bad_request("Say why (at least 3 characters) — it goes on the order timeline")
        admin = request.user.admin
        with transaction.atomic():
            j = _job(jid)
            o = j.order
            if to == "COMPLETED" and o.payment_method == "CASH_ON_DELIVERY" and o.payment_status != "PAID" and not d.get("cashCollected"):
                raise ApiError("Confirm the rider collected the cash first", status_code=400, code="cash_not_confirmed", details={"amount": o.total, "currency": o.currency})
            if to == "COMPLETED" and j.status == "EN_ROUTE":
                j = dispatch.advance(j, "ARRIVED", actor="admin", actor_id=str(admin.id), reason=reason)
            j = dispatch.advance(j, to, actor="admin", actor_id=str(admin.id), reason=reason, cash_collected=bool(d.get("cashCollected")))
        audit(f"delivery.admin_{to.lower()}", "delivery", j.id, request=request, meta={"reason": reason, "orderId": str(j.order_id)})
        return Response(drawer(_job(jid)))


class AdminLiveFinishedView(APIView):
    """Finished jobs of a day (completed or cancelled), newest first — Live Operations → Done → replay."""

    permission_classes = [AdminPerm("dispatch.view")]

    def get(self, request):
        start, end = _today_bounds(request.query_params.get("day"))
        qs = (
            DeliveryJob.objects.filter(Q(completed_at__gte=start, completed_at__lt=end) | Q(cancelled_at__gte=start, cancelled_at__lt=end))
            .select_related("order", "store", "rider__user")
            .annotate(n_pings=Count("pings"))
            # Newest finish first, completed or cancelled alike (a plain "-completed_at" puts every NULL first).
            .order_by(Coalesce("completed_at", "cancelled_at").desc())[:200]
        )
        return Response({"items": [{
            "jobId": str(j.id), "orderId": str(j.order_id), "number": j.order.number, "status": j.status, "store": {"id": str(j.store_id), "name": j.store.name},
            "dropoff": {"lat": j.dropoff.y, "lng": j.dropoff.x, "area": j.order.destination_area or j.order.destination_label},
            "rider": {"id": str(j.rider_id), "name": j.rider.user.name} if j.rider_id else None,
            "finishedAt": (j.completed_at or j.cancelled_at).isoformat(), "acceptedAt": j.accepted_at.isoformat() if j.accepted_at else None,
            "minutes": int(((j.completed_at or j.cancelled_at) - (j.accepted_at or j.searching_since or j.order.placed_at)).total_seconds() // 60),
            "distanceMeters": j.distance_m, "travelledMeters": j.travelled_m, "total": j.order.total, "points": j.n_pings,
        } for j in qs]})


class AdminLiveReplayView(APIView):
    """A job's recorded trip: the sampled pings in time order, plus store, drop-off and the step times."""

    permission_classes = [AdminPerm("dispatch.view")]

    def get(self, request, jid):
        j = _job(jid)
        # The rider's pings over the job's window, not only those tagged with this job: a rider carrying two jobs tags
        # each ping with just the first, and the second job's trip is still the same road.
        q = Q(job=j)
        if j.rider_id and j.accepted_at:
            window = Q(rider_id=j.rider_id, recorded_at__gte=j.accepted_at)
            end = j.completed_at or j.cancelled_at
            q |= window & Q(recorded_at__lte=end) if end else window
        pts = list(RiderLocationPing.objects.filter(q).order_by("recorded_at").values_list("location", "heading", "speed_mps", "recorded_at")[:5000])
        steps = {f.removesuffix("_at"): getattr(j, f).isoformat() for f in ("accepted_at", "started_at", "at_store_at", "picked_up_at", "en_route_at", "arrived_at", "completed_at", "cancelled_at") if getattr(j, f)}
        return Response({
            "jobId": str(j.id), "number": j.order.number, "status": j.status, "rider": {"id": str(j.rider_id), "name": j.rider.user.name} if j.rider_id else None,
            "store": {"name": j.store.name, "location": {"lat": j.pickup.y, "lng": j.pickup.x}}, "dropoff": {"lat": j.dropoff.y, "lng": j.dropoff.x},
            "steps": steps, "points": [{"lat": p.y, "lng": p.x, "heading": h, "speed": s, "at": t.isoformat()} for p, h, s, t in pts],
            # Maps §4: the trip snapped to roads (encoded polyline) and the distance actually travelled.
            "snapped": j.snapped_polyline or None, "travelledMeters": j.travelled_m,
        })
