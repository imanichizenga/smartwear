"""
Dispatch engine.

Automatic dispatch assigns an approved rider using presence, outstanding jobs and distance
from the pickup. Riders work through those assignments in acceptance order. Hybrid dispatch
sends timed offers to nearby riders using Redis GEO and heartbeat data. Manual dispatch
waits for an administrator. All three modes use the delivery and order state machines.
"""
from __future__ import annotations

import logging
import time
from datetime import timedelta
from typing import Any

from django.contrib.gis.geos import Point
from django.db import transaction
from django.utils import timezone

from core import settings_service
from core.brand import brand_name
from core.exceptions import ApiError
from core.integrations import maps
from core.media_urls import media_out
from notifications.realtime import broadcast

from .. import state
from ..fees import rider_earning
from ..models import DeliveryJob, DeliveryOffer, Rider, RiderLocationPing

logger = logging.getLogger("smartwear.dispatch")
GEO_KEY = "sw:riders:geo"
RIDER_KEY = "sw:rider:{id}"
# Set when the watchdog takes a silent rider offline (not when the rider taps Offline): the next sign of life from
# the app (socket ping or a fix) puts them back online, instead of the app showing "Online" while dispatch skips them.
AUTO_OFFLINE_KEY = "sw:rider:autooff:{id}"
AUTO_OFFLINE_TTL_S = 12 * 3600
# NO_RIDER jobs whose order is still open are retried automatically once an eligible rider is around.
NO_RIDER_RETRY_HOURS = 3
PING_SAMPLE_SECONDS = 15
PING_SAMPLE_METERS = 40
NEARBY_SECONDS = 180
ETA_REFRESH_SECONDS = 20  # Routes call at most this often per job (or at once on a new leg)
MAX_ACCURACY_M = 150  # fixes rougher than this are not used (no broadcast, no arrival decision)
MAX_SPEED_MPS = 60  # 216 km/h: a jump faster than this from the last fix is a GPS glitch
MIN_BROADCAST_GAP_S = 0.8  # throttle: a burst of fixes still reaches clients at most ~1/s
ARRIVAL_ACCURACY_CREDIT_M = 30  # distance − min(accuracy, 30) ≤ radius
LEAVE_MARGIN_M = 150  # ARRIVED → EN_ROUTE again when this far outside the radius
START_FIX_MAX_AGE_S = 120


def _r():
    return settings_service.redis_client()


def _cfg():
    return settings_service.get("delivery.dispatch")


# ================================================================ presence
def active_job_count(rider: Rider) -> int:
    return DeliveryJob.objects.filter(rider=rider, status__in=state.RIDER_HOLDS).count()


def go_online(rider: Rider, lat: float, lng: float) -> Rider:
    if rider.status != "ACTIVE":
        raise ApiError.forbidden(f"Your rider account isn't approved yet. {brand_name()} will contact you." if rider.status == "PENDING" else "Your rider account is suspended. Contact support.")
    vehicle = rider.vehicles.filter(is_primary=True).first()
    if vehicle is None:
        raise ApiError.bad_request("Add your vehicle details before going online")
    now = timezone.now()
    rider.presence = "ASSIGNED" if active_job_count(rider) else "IDLE"
    rider.online_since = now
    _store_location(rider, lat, lng, None, now, persist=True)
    rider.save(update_fields=["presence", "online_since"])
    broadcast("dispatch", {"type": "rider.presence", "riderId": str(rider.id), "presence": rider.presence, "location": {"lat": lat, "lng": lng}})
    # Pick up anything waiting nearby straight away.
    from ..tasks import dispatch_waiting_jobs

    transaction.on_commit(lambda: dispatch_waiting_jobs.delay())
    return rider


def go_offline(rider: Rider) -> Rider:
    if active_job_count(rider):
        raise ApiError.conflict("active_job", "Finish your current delivery before going offline")
    try:
        _r().zrem(GEO_KEY, str(rider.id))
        _r().delete(RIDER_KEY.format(id=rider.id), AUTO_OFFLINE_KEY.format(id=rider.id))
    except Exception:  # noqa: BLE001, S110
        pass
    rider.presence = "OFFLINE"
    rider.online_since = None
    rider.save(update_fields=["presence", "online_since"])
    DeliveryOffer.objects.filter(rider=rider, status="PENDING").update(status="WITHDRAWN", responded_at=timezone.now())
    broadcast("dispatch", {"type": "rider.presence", "riderId": str(rider.id), "presence": "OFFLINE"})
    return rider


def _revive(rider: Rider) -> bool:
    """Back online after the watchdog took this rider offline for silence (their app never went Offline). False when
    the rider chose Offline themselves (or was never auto-offlined): they stay offline."""
    try:
        if not _r().delete(AUTO_OFFLINE_KEY.format(id=rider.id)):
            return False
    except Exception:  # noqa: BLE001
        return False
    if rider.status != "ACTIVE":
        return False
    rider.presence = "ASSIGNED" if active_job_count(rider) else "IDLE"
    rider.online_since = timezone.now()
    Rider.objects.filter(pk=rider.pk, presence="OFFLINE").update(presence=rider.presence, online_since=rider.online_since)
    broadcast("dispatch", {"type": "rider.presence", "riderId": str(rider.id), "presence": rider.presence})
    logger.info("rider %s back online (app alive after watchdog offline)", rider.id)
    from ..tasks import dispatch_waiting_jobs

    transaction.on_commit(lambda: dispatch_waiting_jobs.delay())
    return True


def heartbeat(rider: Rider) -> bool:
    """The Rider app's socket ping (every 25 s) while it is open. The OS only reports a fix after ~8 m of movement, so
    a rider waiting still at the store sends no location for minutes; without this they fell out of dispatch after
    `heartbeatTtlSeconds` and were taken offline after 5 min while their app still said Online. The ping keeps
    their last known position fresh. Returns whether the rider is offerable."""
    if rider.status != "ACTIVE" or rider.last_location is None:
        return False
    if rider.presence == "OFFLINE" and not _revive(rider):
        return False
    v = next((x for x in rider.vehicles.all() if x.is_primary), None)
    try:
        pipe = _r().pipeline()
        pipe.geoadd(GEO_KEY, (rider.last_location.x, rider.last_location.y, str(rider.id)))
        pipe.hset(RIDER_KEY.format(id=rider.id), mapping={"lastSeen": int(time.time()), "vehicle": v.type if v else "MOTORBIKE", "rating": rider.rating_avg})
        pipe.expire(RIDER_KEY.format(id=rider.id), 3600)
        pipe.execute()
    except Exception as e:  # noqa: BLE001
        logger.warning("rider heartbeat failed: %s", e)
        return False
    return True


def _store_location(rider: Rider, lat: float, lng: float, heading: float | None, at, *, persist: bool, extra: dict | None = None) -> None:
    v = rider.vehicles.filter(is_primary=True).first()
    try:
        pipe = _r().pipeline()
        pipe.geoadd(GEO_KEY, (lng, lat, str(rider.id)))
        pipe.hset(RIDER_KEY.format(id=rider.id), mapping={"lastSeen": int(time.time()), "vehicle": v.type if v else "MOTORBIKE", "rating": rider.rating_avg})
        pipe.expire(RIDER_KEY.format(id=rider.id), 3600)
        pipe.execute()
    except Exception as e:  # noqa: BLE001
        logger.warning("geo update failed: %s", e)
    rider.last_location = Point(lng, lat, srid=4326)
    rider.last_heading = heading
    rider.last_seen_at = at
    if persist:
        Rider.objects.filter(pk=rider.pk).update(last_location=rider.last_location, last_heading=heading, last_seen_at=at, **(extra or {}))


def update_location(rider: Rider, *, lat: float, lng: float, heading: float | None = None, speed: float | None = None, accuracy: float | None = None, battery: float | None = None, recorded_at=None, mocked: bool = False) -> dict[str, Any]:
    """One fix from the rider app (socket `rider.location`, or the HTTP batch fallback). Validates (accuracy cap,
    impossible speed), stores Redis GEO + a sampled ping, broadcasts to dispatch and — from Start on — to the
    customer's order room, refreshes the ETA (≤ every 20 s) and applies the arrival rule."""
    if rider.presence == "OFFLINE" and not _revive(rider):
        raise ApiError.conflict("offline", "Go online to share your location")
    if not (-90 <= lat <= 90 and -180 <= lng <= 180):
        raise ApiError.bad_request("Invalid coordinates")
    cfg = _cfg()
    now = timezone.now()
    at = recorded_at or now
    jobs = list(DeliveryJob.objects.filter(rider=rider, status__in=state.RIDER_HOLDS).select_related("order").order_by("accepted_at", "created_at", "pk"))
    lost = [j for j in jobs if j.location_lost_at]
    if lost:  # the phone is talking again
        DeliveryJob.objects.filter(pk__in=[j.pk for j in lost]).update(location_lost_at=None)
        for j in lost:
            j.location_lost_at = None
            broadcast("dispatch", {"type": "job.location_recovered", "jobId": str(j.id), "riderId": str(rider.id), "number": j.order.number})
    moving = speed is None or speed >= 1.0
    cadence = (cfg.locationIntervalMovingSeconds if (jobs and moving) else cfg.locationIntervalIdleSeconds, 8)
    if battery is not None and battery < 0.2:
        cadence = (cadence[0] * 2, cadence[1] * 2)
    hint = {"nextIntervalSeconds": cadence[0], "distanceFilterMeters": cadence[1], "activeJobs": [str(j.id) for j in jobs]}
    # Validation: a rough or impossible fix is acknowledged but not used.
    if accuracy is not None and accuracy > MAX_ACCURACY_M:
        return {"ok": True, "ignored": "inaccurate", **hint}
    prev, prev_at = rider.last_location, rider.last_seen_at
    gap = (at - prev_at).total_seconds() if prev_at else None
    if prev is not None and gap is not None and gap > 0:
        if maps.haversine_m((prev.y, prev.x), (lat, lng)) / gap > MAX_SPEED_MPS:
            return {"ok": True, "ignored": "impossible_speed", **hint}
    if gap is not None and gap < 0:
        return {"ok": True, "ignored": "out_of_order", **hint}
    _store_location(rider, lat, lng, heading, at, persist=True, extra={"last_speed_mps": speed, **({"last_battery": battery} if battery is not None else {})})
    # Sample against the last *saved* ping (not the previous update): riders report every 3–5 s and
    # ~20 m apart, so comparing consecutive updates would never cross the thresholds.
    last = RiderLocationPing.objects.filter(rider=rider).order_by("-recorded_at").only("recorded_at", "location", "job_id").first()
    current = next((j for j in jobs if j.status != "ACCEPTED"), jobs[0] if jobs else None)
    job_id = current.id if current else None
    moved = maps.haversine_m((last.location.y, last.location.x), (lat, lng)) if last else 1e9
    if mocked or last is None or last.job_id != job_id or abs((at - last.recorded_at).total_seconds()) >= PING_SAMPLE_SECONDS or moved >= PING_SAMPLE_METERS:
        # Mocked fixes are always kept (Maps §2): Live Operations and History can show where a fake location began.
        RiderLocationPing.objects.create(rider=rider, job=current, location=Point(lng, lat, srid=4326), heading=heading, speed_mps=speed, accuracy_m=accuracy, battery=battery, recorded_at=at, mocked=bool(mocked))
    throttled = gap is not None and gap < MIN_BROADCAST_GAP_S
    payload = {"type": "rider.location", "riderId": str(rider.id), "lat": lat, "lng": lng, "heading": heading, "speed": speed, "accuracy": accuracy, "at": at.isoformat()}
    if not throttled:
        # Dispatch also gets the battery and the mock-location flag (Live Operations → Rider); the customer never does.
        broadcast("dispatch", payload | {"battery": battery, **({"mocked": True} if mocked else {})})
    current_jobs = [j for j in jobs if j.status != "ACCEPTED"] or jobs[:1]
    for job in (current_jobs if cfg.mode == "auto" else jobs):
        _refresh_eta(job, lat, lng, at=at)
        if not mocked:  # a mock-location app must never be able to "arrive" a delivery
            _arrival_rule(job, lat, lng, accuracy, at)
        if not throttled and job.status in state.SHARES_LOCATION:
            broadcast(f"order.{job.order_id}", payload | {"orderId": str(job.order_id), "etaSeconds": job.eta_seconds, "routeLeg": job.route_leg})
    return {"ok": True, **hint}


def _arrival_rule(job: DeliveryJob, lat: float, lng: float, accuracy: float | None, at) -> None:
    """Server-decided arrival: within `arrivalRadiusMeters` (accuracy-adjusted, credit ≤ 30 m) for
    `arrivalDwellSeconds` → ARRIVED (+ `job.arrived` to rider, customer and dispatch). Any fix outside resets the
    dwell, so GPS jitter across the edge never arrives early. Leaving by more than 150 m returns to EN_ROUTE."""
    if job.order.destination is None or job.status not in ("EN_ROUTE", "ARRIVED"):
        return
    cfg = _cfg()
    dist = maps.haversine_m((lat, lng), (job.dropoff.y, job.dropoff.x))
    effective = dist - min(accuracy if accuracy is not None else ARRIVAL_ACCURACY_CREDIT_M, ARRIVAL_ACCURACY_CREDIT_M)
    if job.status == "ARRIVED":
        if dist > cfg.arrivalRadiusMeters + LEAVE_MARGIN_M:
            DeliveryJob.objects.filter(pk=job.pk).update(inside_since=None)
            advance(job, "EN_ROUTE", actor="system")
            job.refresh_from_db()
        return
    if effective > cfg.arrivalRadiusMeters:
        if job.inside_since is not None:
            job.inside_since = None
            DeliveryJob.objects.filter(pk=job.pk).update(inside_since=None)
        return
    if job.inside_since is None:
        job.inside_since = at
        DeliveryJob.objects.filter(pk=job.pk).update(inside_since=at)
    # The Navigation SDK's own arrival (Maps §5) is an extra signal: inside the radius, it halves the dwell.
    dwell = cfg.arrivalDwellSeconds // 2 if job.nav_arrived_at else cfg.arrivalDwellSeconds
    if (at - job.inside_since).total_seconds() >= dwell:
        advance(job, "ARRIVED", actor="system")
        job.refresh_from_db()


NAV_MODES = ("in_app", "external")


def navigation_event(job: DeliveryJob, event: str, mode: str) -> DeliveryJob:
    """Maps §5. `started`: the rider began navigating the current leg, in the app or in Google/Apple Maps.
    `arrived`: the Navigation SDK reached the customer. That alone never marks ARRIVED: the server rule still
    decides, from the rider's last fresh fix, with a shorter dwell."""
    if event not in ("started", "arrived") or mode not in NAV_MODES:
        raise ApiError.bad_request("event must be started|arrived and mode in_app|external")
    leg = "to_store" if job.status in ("ACCEPTED", "STARTED", "AT_STORE") else "to_client"
    if event == "started":
        nav = dict(job.navigation or {})
        # In-app wins: a rider who used in-app guidance and glanced at Google Maps still navigated in the app.
        if nav.get(leg) != "in_app":
            nav[leg] = mode
            job.navigation = nav
            DeliveryJob.objects.filter(pk=job.pk).update(navigation=nav)
        return job
    if leg != "to_client" or mode != "in_app" or job.status not in ("PICKED_UP", "EN_ROUTE"):
        return job
    now = timezone.now()
    if job.nav_arrived_at is None:
        job.nav_arrived_at = now
        DeliveryJob.objects.filter(pk=job.pk).update(nav_arrived_at=now)
    r = job.rider
    if job.status == "PICKED_UP":
        advance(job, "EN_ROUTE", actor="system")
        job.refresh_from_db()
    if r and r.last_location is not None and r.last_seen_at and (now - r.last_seen_at).total_seconds() <= 60:
        _arrival_rule(job, r.last_location.y, r.last_location.x, None, now)
    return job


def _refresh_eta(job: DeliveryJob, lat: float, lng: float, *, at=None) -> None:
    to_store = job.status in ("ACCEPTED", "STARTED", "AT_STORE")
    if not to_store and job.order.destination is None:
        # Manual details without GPS: there is no point to route to, so no live ETA/route for this leg.
        if job.eta_seconds is not None or job.route_polyline or job.route_leg != "to_client":
            job.eta_seconds, job.route_polyline, job.route_leg, job.route_traffic, job.route_steps, job.route_alternatives = None, "", "to_client", [], [], []
            job.save(update_fields=["eta_seconds", "route_polyline", "route_leg", "route_traffic", "route_steps", "route_alternatives"])
        return
    target = job.pickup if to_store else job.dropoff
    leg = "to_store" if to_store else "to_client"
    now = at or timezone.now()  # the fix's own time: the cadence follows the ride, not the request
    straight = maps.haversine_m((lat, lng), (target.y, target.x))
    stale = not job.eta_updated_at or (now - job.eta_updated_at).total_seconds() > ETA_REFRESH_SECONDS or job.route_leg != leg
    fields = ["eta_seconds", "route_polyline", "route_leg", "eta_updated_at"]
    if stale:
        # Maps §4: one traffic-aware call serves everyone — traffic on the polyline for the customer and Live
        # Operations, steps and alternatives for the rider.
        rt = maps.get().route((lat, lng), (target.y, target.x), purpose="rider")
        new_leg = job.route_leg != leg
        rerouted = rt["polyline"] != job.route_polyline
        if rerouted and not new_leg and job.route_polyline and rt.get("source") != "estimate":
            job.reroutes += 1
            fields.append("reroutes")
        job.eta_seconds, job.route_polyline = rt["durationSeconds"], rt["polyline"]
        job.route_traffic, job.route_steps, job.route_alternatives = rt.get("traffic") or [], rt.get("steps") or [], rt.get("alternatives") or []
        fields += ["route_traffic", "route_steps", "route_alternatives"]
        # The first prediction of each leg, kept to compare with the actual arrival (Maps quality, §8).
        if leg == "to_store" and job.predicted_store_at is None:
            job.predicted_store_at = now + timedelta(seconds=job.eta_seconds)
            fields.append("predicted_store_at")
        if leg == "to_client" and job.predicted_client_at is None:
            job.predicted_client_at = now + timedelta(seconds=job.eta_seconds)
            fields.append("predicted_client_at")
        if rerouted:
            ev = {"type": "job.route", "jobId": str(job.id), "orderId": str(job.order_id), "polyline": job.route_polyline, "routeLeg": leg, "etaSeconds": job.eta_seconds, "traffic": job.route_traffic}
            broadcast("dispatch", ev)
            if job.rider_id:
                broadcast(f"rider.{job.rider_id}", ev)
            if job.status in state.SHARES_LOCATION:
                broadcast(f"order.{job.order_id}", ev)
    else:
        # Between Routes calls, scale the last ETA by remaining straight-line distance.
        job.eta_seconds = max(30, int(straight * maps.DETOUR_FACTOR / 6.5)) if not job.eta_seconds else min(job.eta_seconds, max(30, int(straight * maps.DETOUR_FACTOR / 6.0)))
    job.route_leg = leg
    job.eta_updated_at = now if stale else job.eta_updated_at
    if leg == "to_client" and job.status == "EN_ROUTE" and job.eta_seconds <= NEARBY_SECONDS and not job.nearby_notified_at:
        from notifications.service import notify

        job.nearby_notified_at = now
        fields.append("nearby_notified_at")
        notify(job.order.user, "order.nearby", {"minutes": max(1, round(job.eta_seconds / 60))}, data={"orderId": str(job.order_id)})
    job.save(update_fields=fields)


def online_candidates(lat: float, lng: float, radius_m: int) -> list[tuple[str, float]]:
    try:
        rows = _r().geosearch(GEO_KEY, longitude=lng, latitude=lat, radius=radius_m, unit="m", sort="ASC", withdist=True, count=50)
    except Exception as e:  # noqa: BLE001
        logger.warning("geosearch failed: %s", e)
        return []
    return [(m, float(d)) for m, d in rows]


NO_STORE_TIER = 10_000  # riders with no (active) store: offered after every store's riders


def store_tiers(job: DeliveryJob) -> dict[str, int]:
    """Store id → search order for this job: the job's own store is 0, then the other active stores, closest first."""
    from inventory.models import Store

    others = [s for s in Store.objects.filter(is_active=True).exclude(pk=job.store_id).only("id", "location")]
    others.sort(key=lambda s: maps.haversine_m((s.location.y, s.location.x), (job.pickup.y, job.pickup.x)))
    return {str(job.store_id): 0, **{str(s.id): i for i, s in enumerate(others, 1)}}


def rider_tier(r: Rider, tiers: dict[str, int]) -> int:
    return min((tiers.get(str(s.id), NO_STORE_TIER) for s in r.stores.all()), default=NO_STORE_TIER)


def rank(job: DeliveryJob, found: list[tuple[str, float]], *, open_radius_m: float | None = None, with_tier: bool = False) -> list:
    """Eligible riders, in offer order: by store tier (riders of the job's store, then of the next closest store, …,
    then riders with no store), and within a tier by road travel time, rating and recency. `open_radius_m` limits
    riders with no store to the round's search radius (store riders are searched up to the max radius)."""
    cfg = _cfg()
    now = time.time()
    ids = [rid for rid, _ in found]
    riders = {str(r.id): r for r in Rider.objects.filter(id__in=ids, status="ACTIVE").exclude(presence="OFFLINE").prefetch_related("vehicles", "stores")}
    tiers = store_tiers(job)
    declined = set(DeliveryOffer.objects.filter(job=job, status__in=["DECLINED", "EXPIRED", "WITHDRAWN"]).values_list("rider_id", flat=True))
    pending = set(DeliveryOffer.objects.filter(status="PENDING", expires_at__gt=timezone.now()).values_list("rider_id", flat=True))
    out = []
    for rid, dist in found:
        r = riders.get(rid)
        if r is None or r.id in declined or r.id in pending:
            continue
        try:
            meta = _r().hgetall(RIDER_KEY.format(id=rid))
        except Exception:  # noqa: BLE001
            meta = {}
        last = int(meta.get("lastSeen") or 0)
        if now - last > cfg.heartbeatTtlSeconds:
            continue
        v = next((x for x in r.vehicles.all() if x.is_primary), None)
        if v is None or v.type not in cfg.eligibleVehicleTypes:
            continue
        tier = rider_tier(r, tiers)
        if tier == NO_STORE_TIER and open_radius_m is not None and dist > open_radius_m:
            continue
        out.append((r, dist, last, tier))
    # Maps §4: distance by road with traffic (Routes matrix, rider → store), not straight line. The weight stays per
    # "km": travel time is turned into km at a city pace of 6.5 m/s.
    travel = travel_to(job.pickup, [r for r, *_ in sorted(out, key=lambda x: (x[3], x[1]))])
    w = cfg.weights
    scored = []
    for r, dist, last, tier in out:
        km = (travel[r.id][0] * 6.5 / 1000) if r.id in travel else dist / 1000
        score = km * w.distance + (5 - min(5, max(0, r.rating_avg))) * w.rating + (now - last) / 10 * w.recency
        scored.append((r, dist, score, tier))
    scored.sort(key=lambda x: (x[3], x[2], x[1]))
    return [(r, d, t) if with_tier else (r, d) for r, d, _, t in scored]


def travel_to(target, riders: list[Rider]) -> dict[Any, tuple[int, int, bool]]:
    """Rider id → (seconds, meters, from Routes?) to `target` by road, one matrix call (≤ 25 riders)."""
    located = [r for r in riders if r.last_location is not None][:25]
    if not located:
        return {}
    try:
        els = maps.get().route_matrix([(r.last_location.y, r.last_location.x) for r in located], [(target.y, target.x)])
    except Exception as e:  # noqa: BLE001 — ranking must never fail on Routes
        logger.warning("route matrix for riders failed: %s", e)
        return {}
    return {located[e["o"]].id: (e["durationSeconds"], e["distanceMeters"], e["ok"]) for e in els}


def assignable_riders():
    return Rider.objects.filter(status="ACTIVE", user__is_blocked=False, user__deleted_at__isnull=True)


def candidates(job):
    from django.contrib.gis.db.models.functions import Distance
    from django.db.models import Case, Count, F, IntegerField, OuterRef, Subquery, When
    from django.db.models.functions import Coalesce

    held = (DeliveryJob.objects.filter(rider=OuterRef("pk"), status__in=state.RIDER_HOLDS)
            .values("rider").annotate(n=Count("pk")).values("n"))
    return (assignable_riders().exclude(pk=job.rider_id)
            .annotate(load=Coalesce(Subquery(held, output_field=IntegerField()), 0),
                      offline=Case(When(presence="OFFLINE", then=1), default=0),
                      distance=Distance("last_location", job.pickup))
            .order_by("offline", "load", F("distance").asc(nulls_last=True), "pk"))


def suggest_riders(job: DeliveryJob, limit: int = 8) -> list[dict[str, Any]]:
    riders = list(candidates(job).select_related("user")[:max(limit, 25)])
    travel = travel_to(job.pickup, riders)
    riders.sort(key=lambda r: (r.offline, r.load, travel.get(r.id, (float("inf"),))[0]))
    rows = []
    for r in riders[:limit]:
        sec, m, ok = travel.get(r.id, (None, None, False))
        rows.append({
            "riderId": str(r.id), "name": r.user.name, "presence": r.presence, "activeJobs": r.load,
            "travelSeconds": sec, "travelMeters": m, "source": "routes" if ok else "estimate",
            "straightMeters": round(r.distance.m) if r.distance is not None else None,
        })
    return rows


@transaction.atomic
def auto_assign(job_id, *, admin=None):
    job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order", "store").filter(pk=job_id).first()
    if job is None:
        return {"skipped": True, "status": None}
    if job.rider_id or job.status not in ("SEARCHING", "OFFERED", "NO_RIDER"):
        return {"skipped": True, "status": job.status, "riderId": str(job.rider_id) if job.rider_id else None}
    if job.status == "OFFERED":
        DeliveryOffer.objects.filter(job=job, status="PENDING").update(status="WITHDRAWN", responded_at=timezone.now())
    pool = candidates(job)
    rider = pool.select_for_update(of=("self",), skip_locked=True).first()
    if rider is None:
        # All candidates may be handling concurrent assignments. Wait before declaring the pool empty.
        rider = pool.select_for_update(of=("self",)).first()
    if rider is None:
        return _no_rider(job) if job.status != "NO_RIDER" else {"noRider": True}
    if admin is not None:
        job.manual_assigned_by = admin
        job.save(update_fields=["manual_assigned_by"])
    now = timezone.now()
    DeliveryOffer.objects.create(job=job, rider=rider, status="ACCEPTED", round=job.round,
                                 earning=job.earning, expires_at=now, responded_at=now)
    _assign(job, rider, actor="admin" if admin else "system", actor_id=str(admin.pk) if admin else "")
    return {"ok": True, "riderId": str(rider.pk)}


# ================================================================ jobs
@transaction.atomic
def create_job(order) -> DeliveryJob:
    existing = DeliveryJob.objects.filter(order=order).first()
    if existing:
        return existing
    pricing = settings_service.get("delivery.pricing")
    if order.destination is not None:
        dist = order.distance_m or int(maps.haversine_m((order.store.location.y, order.store.location.x), (order.destination.y, order.destination.x)) * maps.DETOUR_FACTOR)
        dropoff = order.destination
    else:
        # Manual delivery details without GPS: no coordinates to route to. The store stands in as the job's point
        # (the column is required) and riders get the written location + a call instead of a map pin.
        dist = order.distance_m or pricing.includedMeters
        dropoff = order.store.location
    job = DeliveryJob.objects.create(order=order, store=order.store, pickup=order.store.location, dropoff=dropoff, distance_m=dist, earning=rider_earning(pricing, dist, order.delivery_fee), currency=order.currency, status="SEARCHING", searching_since=timezone.now())
    if order.status == "CONFIRMED":
        from commerce.services.orders import transition

        transition(order, "PREPARING", actor="system", notify_customer=False)
    broadcast("dispatch", {"type": "job.created", "jobId": str(job.id), "orderId": str(order.id), "number": order.number})
    if _cfg().mode in ("auto", "hybrid"):
        from ..tasks import run_dispatch_round

        transaction.on_commit(lambda: run_dispatch_round.delay(str(job.id)))
    return job


def run_round(job_id: str) -> dict[str, Any]:
    cfg = _cfg()
    if cfg.mode == "auto":
        return auto_assign(job_id)
    with transaction.atomic():
        job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order", "store").filter(id=job_id).first()
        if job is None or job.status not in ("SEARCHING",):
            return {"skipped": True, "status": job.status if job else None}
        if cfg.mode == "manual":
            return {"skipped": True, "reason": "manual"}
        radius = min(cfg.maxRadiusMeters, cfg.initialRadiusMeters + job.round * cfg.radiusStepMeters)
        found = online_candidates(job.pickup.y, job.pickup.x, cfg.maxRadiusMeters)
        ranked = rank(job, found, open_radius_m=radius, with_tier=True)
        if not ranked:
            job.round += 1
            if job.round >= cfg.maxRounds:
                return _no_rider(job)
            job.save(update_fields=["round"])
            from ..tasks import run_dispatch_round

            transaction.on_commit(lambda: run_dispatch_round.apply_async((str(job.id),), countdown=8))
            broadcast(f"order.{job.order_id}", {"type": "job.searching", "radiusMeters": min(cfg.maxRadiusMeters, cfg.initialRadiusMeters + job.round * cfg.radiusStepMeters)})
            return {"offered": 0, "round": job.round, "radius": radius}
        # One store tier at a time: a batch never mixes riders of a closer store with riders of a farther one.
        take = [(r, d) for r, d, t in ranked if t == ranked[0][2]][: (cfg.batchSize if cfg.strategy == "batch" else 1)]
        expires = timezone.now() + timedelta(seconds=cfg.offerTimeoutSeconds)
        offers = []
        for rider, dist in take:
            offers.append(DeliveryOffer.objects.create(job=job, rider=rider, round=job.round, distance_to_store_m=int(dist), earning=job.earning, expires_at=expires))
        state.assert_delivery(job.status, "OFFERED", "system")
        job.status = "OFFERED"
        job.offered_rider_ids = list({*job.offered_rider_ids, *[str(o.rider_id) for o in offers]})
        job.save(update_fields=["status", "offered_rider_ids"])
        transaction.on_commit(lambda: _announce_offers(job, offers))
        from ..tasks import expire_offers

        transaction.on_commit(lambda: expire_offers.apply_async((str(job.id), [o.id for o in offers]), countdown=cfg.offerTimeoutSeconds + 1))
    return {"offered": len(offers), "round": job.round, "radius": radius}


def _announce_offers(job: DeliveryJob, offers: list[DeliveryOffer]) -> None:
    from notifications.service import notify

    for o in offers:
        payload = {"type": "job.offer", "offer": offer_out(o)}
        broadcast(f"rider.{o.rider_id}", payload)
        notify(o.rider.user, "rider.new_job", {"storeName": job.store.name, "distance": f"{job.distance_m / 1000:.1f} km", "earning": f"{job.currency} {job.earning:,}"}, data={"offerId": o.id, "jobId": str(job.id)}, inbox=False)


def _no_rider(job: DeliveryJob) -> dict[str, Any]:
    from notifications.service import notify

    state.assert_delivery(job.status, "NO_RIDER", "system")
    job.status = "NO_RIDER"
    job.no_rider_alerted_at = timezone.now()
    job.save(update_fields=["status", "round", "no_rider_alerted_at"])
    payload = {"type": "job.no_rider", "jobId": str(job.id), "orderId": str(job.order_id), "number": job.order.number}
    transaction.on_commit(lambda: (broadcast("dispatch", payload | {"alert": True}), broadcast(f"order.{job.order_id}", payload)))
    notify(job.order.user, "order.no_rider", {"orderNumber": job.order.number}, data={"orderId": str(job.order_id)})
    _alert_dispatchers(f"No rider for {job.order.number}", f"{job.store.name} → {job.order.destination_area or job.order.destination_label}")
    return {"offered": 0, "noRider": True}


def _alert_dispatchers(title: str, body: str) -> None:
    from accounts.models import AdminUser
    from notifications.push import send_to_admin

    for a in AdminUser.objects.filter(is_active=True, role__key__in=["SUPER_ADMIN", "MANAGER", "DISPATCHER"]):
        try:
            send_to_admin(a, title, body, {"kind": "dispatch_alert"})
        except Exception:  # noqa: BLE001, S110
            pass


def expire(job_id: str, offer_ids: list[int]) -> None:
    with transaction.atomic():
        job = DeliveryJob.objects.select_for_update().filter(id=job_id).first()
        n = DeliveryOffer.objects.filter(id__in=offer_ids, status="PENDING").update(status="EXPIRED", responded_at=timezone.now())
        for o in DeliveryOffer.objects.filter(id__in=offer_ids, status="EXPIRED"):
            broadcast(f"rider.{o.rider_id}", {"type": "job.offer_expired", "offerId": o.id})
        if job and job.status == "OFFERED" and not DeliveryOffer.objects.filter(job=job, status="PENDING").exists():
            job.status = "SEARCHING"
            job.save(update_fields=["status"])
            from ..tasks import run_dispatch_round

            transaction.on_commit(lambda: run_dispatch_round.delay(str(job.id)))
    logger.info("expired %s offers for %s", n, job_id)


@transaction.atomic
def accept(rider: Rider, offer_id: int) -> DeliveryJob:
    offer = DeliveryOffer.objects.select_for_update().filter(id=offer_id, rider=rider).first()
    if offer is None:
        raise ApiError.not_found("Offer")
    job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order").get(id=offer.job_id)
    if offer.status != "PENDING" or offer.expires_at < timezone.now():
        raise ApiError.conflict("offer_gone", "This request has expired")
    if job.status not in ("OFFERED", "SEARCHING") or job.rider_id:
        offer.status = "WITHDRAWN"
        offer.save(update_fields=["status"])
        raise ApiError.conflict("offer_taken", "Another rider accepted this delivery")
    if rider.status != "ACTIVE" or rider.presence == "OFFLINE":
        raise ApiError.forbidden("Go online to accept deliveries")
    now = timezone.now()
    offer.status, offer.responded_at = "ACCEPTED", now
    offer.save(update_fields=["status", "responded_at"])
    others = list(DeliveryOffer.objects.filter(job=job, status="PENDING").exclude(id=offer.id))
    DeliveryOffer.objects.filter(id__in=[o.id for o in others]).update(status="WITHDRAWN", responded_at=now)
    _assign(job, rider, actor="rider", actor_id=str(rider.user_id))
    for o in others:
        transaction.on_commit(lambda o=o: broadcast(f"rider.{o.rider_id}", {"type": "job.offer_taken", "offerId": o.id}))
    return job


def _assign(job: DeliveryJob, rider: Rider, *, actor: str, actor_id: str = "") -> None:
    from commerce.services.orders import transition

    state.assert_delivery(job.status, "ACCEPTED", actor)
    job.status, job.rider, job.accepted_at = "ACCEPTED", rider, timezone.now()
    job.route_leg, job.eta_updated_at = "", None
    job.save(update_fields=["status", "rider", "accepted_at", "route_leg", "eta_updated_at"])
    Rider.objects.filter(pk=rider.pk).exclude(presence__in=["OFFLINE", "EN_ROUTE"]).update(presence="ASSIGNED")
    order = job.order
    if order.status in ("PREPARING", "READY_FOR_PICKUP"):
        transition(order, "ASSIGNED", actor="admin" if actor == "admin" else "system", actor_id=actor_id)
    if rider.last_location and (actor != "system" or active_job_count(rider) == 1):
        try:
            _refresh_eta(job, rider.last_location.y, rider.last_location.x)
        except (TimeoutError, ConnectionError):
            logger.warning("Initial ETA unavailable for job %s", job.pk, exc_info=True)
    from notifications import order_chat

    order_chat.job_event(job, "ACCEPTED")  # the 3-party chat opens with the customer and the rider in it
    payload = {"type": "job.assigned", "jobId": str(job.id), "orderId": str(order.id), "riderId": str(rider.id)}
    transaction.on_commit(lambda: (broadcast("dispatch", payload), broadcast(f"order.{order.id}", payload), broadcast(f"rider.{rider.id}", payload | {"job": job_out(job, for_rider=True)})))
    if actor != "rider":  # an admin assigned it: wake the Rider app (an accepted offer needs no push)
        from notifications.service import notify

        notify(rider.user, "rider.assigned", {"orderNumber": order.number, "storeName": job.store.name}, data={"jobId": str(job.id), "orderId": str(order.id), "route": f"/jobs/{job.id}"}, inbox=False)
    from .batching import schedule_replan

    schedule_replan(rider.id)  # Maps §4: re-optimise on a new assignment


@transaction.atomic
def decline(rider: Rider, offer_id: int, reason: str = "") -> None:
    offer = DeliveryOffer.objects.select_for_update().filter(id=offer_id, rider=rider, status="PENDING").first()
    if offer is None:
        return
    offer.status, offer.responded_at, offer.decline_reason = "DECLINED", timezone.now(), reason[:60]
    offer.save(update_fields=["status", "responded_at", "decline_reason"])
    job = DeliveryJob.objects.select_for_update().get(id=offer.job_id)
    if job.status == "OFFERED" and not DeliveryOffer.objects.filter(job=job, status="PENDING").exists():
        job.status = "SEARCHING"
        job.save(update_fields=["status"])
        from ..tasks import run_dispatch_round

        transaction.on_commit(lambda: run_dispatch_round.delay(str(job.id)))


RIDER_STEPS = {"STARTED": "started_at", "AT_STORE": "at_store_at", "PICKED_UP": "picked_up_at", "EN_ROUTE": "en_route_at", "ARRIVED": "arrived_at", "COMPLETED": "completed_at"}


@transaction.atomic
def advance(job: DeliveryJob, to: str, *, actor: str, actor_id: str = "", pin: str | None = None, photo_id=None, lat: float | None = None, lng: float | None = None, cash_collected: bool = False, reason: str = "") -> DeliveryJob:
    from commerce.services.orders import reveal_pin, transition

    job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order", "rider__user").get(pk=job.pk)
    state.assert_delivery(job.status, to, actor)
    order = job.order
    cfg = _cfg()
    if to == "STARTED" and actor == "rider" and cfg.mode == "auto":
        held = DeliveryJob.objects.filter(rider_id=job.rider_id, status__in=state.RIDER_HOLDS)
        if held.exclude(status="ACCEPTED").exists() or held.order_by("accepted_at", "created_at", "pk").first().pk != job.pk:
            raise ApiError.conflict("queued", "Finish the earlier delivery before starting this one")
    if to == "STARTED" and actor == "rider" and cfg.startRequiresNearStore:
        _assert_near_store(job, lat, lng, cfg.startMaxDistanceFromStoreMeters)
    if to == "COMPLETED" and cash_collected:
        job.cash_collected_at = timezone.now()
    if to == "COMPLETED" and actor == "rider" and cfg.deliveryPinEnabled:
        expected = reveal_pin(order)
        if job.pin_attempts >= 5:
            raise ApiError("Too many wrong PINs. Call the customer or support.", status_code=429, code="pin_locked")
        if not pin or pin.strip() != expected:
            job.pin_attempts += 1
            job.save(update_fields=["pin_attempts"])
            raise ApiError("That PIN doesn't match. Ask the customer to check their app.", status_code=400, code="pin_invalid", details={"attemptsRemaining": max(0, 5 - job.pin_attempts)})
    # After the PIN (a wrong PIN is always reported as such): photo, then the cash for pay-on-delivery.
    if to == "COMPLETED" and actor == "rider":
        if cfg.proofPhotoRequired and not photo_id:
            raise ApiError("Take a photo at the door to complete this delivery", status_code=400, code="photo_required")
        if cfg.codRequiresCashConfirm and order.payment_method == "CASH_ON_DELIVERY" and order.payment_status != "PAID" and not cash_collected:
            raise ApiError("Confirm you collected the cash first", status_code=400, code="cash_not_confirmed", details={"amount": order.total, "currency": order.currency})
    # Proximity check only when the customer gave real coordinates (manual orders without GPS have none).
    if to == "ARRIVED" and lat is not None and lng is not None and job.order.destination is not None:
        dist = maps.haversine_m((lat, lng), (job.dropoff.y, job.dropoff.x))
        if dist > 600:
            raise ApiError.conflict("too_far", f"You're {dist / 1000:.1f} km from the drop-off. Get closer before marking arrived.")
    field = RIDER_STEPS.get(to)
    if field:
        setattr(job, field, timezone.now())
    if to == "PICKED_UP" and photo_id:
        job.pickup_photo_id = photo_id
    if to == "COMPLETED" and photo_id:
        job.proof_photo_id = photo_id
    if to == "COMPLETED" and actor == "rider":
        _record_handover(job, lat, lng)
    job.status = to
    job.save()
    order_to = state.DELIVERY_TO_ORDER.get(to)
    if order_to and order.status != order_to:
        if to == "PICKED_UP" and order.status in ("PREPARING", "READY_FOR_PICKUP"):
            transition(order, "ASSIGNED", actor="system", notify_customer=False)
        transition(order, order_to, actor=actor if actor in ("rider", "system") else ("system" if to == "EN_ROUTE" else "admin"), actor_id=actor_id, reason=reason)
    if to == "STARTED" and actor == "rider":
        Rider.objects.filter(pk=job.rider_id, presence="OFFLINE").update(presence="ASSIGNED", online_since=timezone.now())
    if to in ("PICKED_UP", "EN_ROUTE"):
        Rider.objects.filter(pk=job.rider_id).update(presence="EN_ROUTE")
    if to == "COMPLETED":
        from django.db.models import F

        Rider.objects.filter(pk=job.rider_id).update(deliveries_count=F("deliveries_count") + 1, presence="IDLE" if active_job_count(job.rider) == 0 else "ASSIGNED")
    if to != "ARRIVED":
        job.inside_since = None
        DeliveryJob.objects.filter(pk=job.pk).update(inside_since=None)
    from notifications import order_chat

    order_chat.job_event(job, to)
    # Named events for the steps clients react to specially (Start → live sharing; arrival banner; celebration).
    kind = {"STARTED": "job.started", "ARRIVED": "job.arrived", "COMPLETED": "job.completed"}.get(to, "job.status")
    payload = {"type": kind, "jobId": str(job.id), "orderId": str(order.id), "status": to, "by": actor}
    if to == "STARTED" and job.rider and job.rider.last_location:
        payload["riderLocation"] = {"lat": job.rider.last_location.y, "lng": job.rider.last_location.x, "heading": job.rider.last_heading}
    transaction.on_commit(lambda: (broadcast("dispatch", payload), broadcast(f"order.{order.id}", payload), broadcast(f"rider.{job.rider_id}", payload)))
    if to in ("PICKED_UP", "COMPLETED"):
        from .batching import schedule_replan

        schedule_replan(job.rider_id)  # Maps §4: the rider's remaining stops changed
    if to == "COMPLETED":
        _schedule_snap(job.id)
    return job


def _schedule_snap(job_id) -> None:
    def go():
        from ..tasks import snap_trip

        try:
            snap_trip.delay(str(job_id))
        except Exception as e:  # noqa: BLE001
            logger.warning("snap not queued: %s", e)

    transaction.on_commit(go)


HANDOVER_MAX_FIX_AGE_S = 120
HANDOVER_MAX_FROM_PIN_M = 300


def _record_handover(job: DeliveryJob, lat: float | None, lng: float | None) -> None:
    """Maps §2 "learn from deliveries": the rider's position at completion is where the order really changed hands.
    Kept on the job, and on the customer's saved place nearest the order's pin (within savedPlaceNearMeters) so
    checkout can offer it next time. Ignored when it is far from the pin (a rider completing later, elsewhere)."""
    from django.contrib.gis.db.models.functions import Distance
    from django.contrib.gis.measure import D

    from commerce.models import SavedPlace

    rider = job.rider
    if lat is None or lng is None:
        fresh = rider and rider.last_location and rider.last_seen_at and (timezone.now() - rider.last_seen_at).total_seconds() <= HANDOVER_MAX_FIX_AGE_S
        if not fresh:
            return
        lat, lng = rider.last_location.y, rider.last_location.x
    dest = job.order.destination
    if dest is None or maps.haversine_m((lat, lng), (dest.y, dest.x)) > HANDOVER_MAX_FROM_PIN_M:
        return
    at = Point(lng, lat, srid=4326)
    job.handover_location = at
    near_m = settings_service.get("checkout").savedPlaceNearMeters
    if job.order.user_id and near_m > 0:
        sp = (SavedPlace.objects.filter(user_id=job.order.user_id, kind__in=["home", "work", "other"], location__distance_lte=(dest, D(m=near_m)))
              .annotate(d=Distance("location", dest)).order_by("d").first())
        if sp is not None:
            SavedPlace.objects.filter(pk=sp.pk).update(last_handover=at, last_handover_at=timezone.now())


def _assert_near_store(job: DeliveryJob, lat: float | None, lng: float | None, max_m: int) -> None:
    """Start needs location permission (a fresh fix) and the rider within `startMaxDistanceFromStoreMeters`."""
    rider = job.rider
    if lat is None or lng is None:
        fresh = rider and rider.last_location and rider.last_seen_at and (timezone.now() - rider.last_seen_at).total_seconds() <= START_FIX_MAX_AGE_S
        if not fresh:
            raise ApiError.conflict("location_needed", "Turn on location to start — the customer follows you live from here")
        lat, lng = rider.last_location.y, rider.last_location.x
    dist = maps.haversine_m((lat, lng), (job.pickup.y, job.pickup.x))
    if dist > max_m:
        raise ApiError.conflict("too_far_from_store", f"You're {dist / 1000:.1f} km from {job.store.name}. Start when you're at the store.", {"distanceMeters": int(dist), "maxMeters": max_m})


@transaction.atomic
def rider_release(job: DeliveryJob, rider: Rider, reason: str) -> DeliveryJob:
    """Rider cancels before pickup → automatic re-dispatch."""
    from commerce.services.orders import add_event, transition

    job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order").get(pk=job.pk)
    if job.rider_id != rider.id or job.status not in ("ACCEPTED", "STARTED", "AT_STORE"):
        raise ApiError.conflict("cannot_release", "You can only hand back a delivery before pickup")
    state.assert_delivery(job.status, "SEARCHING", "rider")
    DeliveryOffer.objects.filter(job=job, rider=rider, status="ACCEPTED").update(status="DECLINED", decline_reason=f"released: {reason}"[:60])
    job.status, job.rider, job.accepted_at, job.started_at, job.at_store_at, job.searching_since, job.round = "SEARCHING", None, None, None, None, timezone.now(), 0
    job.route_polyline, job.eta_seconds, job.route_leg, job.route_traffic, job.route_steps, job.route_alternatives = "", None, "", [], [], []
    job.predicted_store_at = None
    job.save()
    Rider.objects.filter(pk=rider.pk).update(presence="IDLE")
    from .batching import schedule_replan

    schedule_replan(rider.id)
    if job.order.status == "ASSIGNED":
        transition(job.order, "PREPARING", actor="system", notify_customer=False)
    add_event(job.order, "rider_released", actor="rider", actor_id=str(rider.user_id), data={"reason": reason})
    from ..tasks import run_dispatch_round

    transaction.on_commit(lambda: (broadcast(f"order.{job.order_id}", {"type": "job.searching", "reason": "rider_released"}), run_dispatch_round.delay(str(job.id))))
    return job


@transaction.atomic
def manual_assign(job: DeliveryJob, rider: Rider, *, admin) -> DeliveryJob:
    job = DeliveryJob.objects.select_for_update(of=("self",)).select_related("order").get(pk=job.pk)
    if not assignable_riders().filter(pk=rider.pk).exists():
        raise ApiError.bad_request("That rider isn't active")
    if job.rider_id == rider.pk and job.status in state.RIDER_HOLDS:
        return job
    if job.rider_id and job.status in state.RIDER_HOLDS:
        if job.status not in ("ACCEPTED", "STARTED", "AT_STORE"):
            raise ApiError.conflict("picked_up", "The order is already picked up — reassigning isn't possible")
        old = job.rider
        job.status = "SEARCHING"
        job.rider = None
        job.save(update_fields=["status", "rider"])
        Rider.objects.filter(pk=old.pk).update(presence="IDLE")
        broadcast(f"rider.{old.id}", {"type": "job.reassigned", "jobId": str(job.id)})
        if job.order.status == "ASSIGNED":
            from commerce.services.orders import transition

            transition(job.order, "PREPARING", actor="system", notify_customer=False)
    DeliveryOffer.objects.filter(job=job, status="PENDING").update(status="WITHDRAWN", responded_at=timezone.now())
    if job.status in ("OFFERED",):
        job.status = "SEARCHING"
    job.manual_assigned_by = admin
    job.save(update_fields=["status", "manual_assigned_by"])
    DeliveryOffer.objects.create(job=job, rider=rider, status="ACCEPTED", round=job.round, earning=job.earning, expires_at=timezone.now(), responded_at=timezone.now())
    _assign(job, rider, actor="admin", actor_id=str(admin.id))
    return job


def cancel_job(job: DeliveryJob, *, actor: str, reason: str) -> None:
    if job.status in ("COMPLETED", "CANCELLED"):
        return
    state.assert_delivery(job.status, "CANCELLED", actor if actor in ("admin", "system") else "system")
    DeliveryOffer.objects.filter(job=job, status="PENDING").update(status="WITHDRAWN", responded_at=timezone.now())
    rider_id = job.rider_id
    job.status, job.cancelled_at, job.cancel_reason = "CANCELLED", timezone.now(), reason[:240]
    job.save(update_fields=["status", "cancelled_at", "cancel_reason"])
    from notifications import order_chat

    order_chat.job_event(job, "CANCELLED")
    if rider_id:
        r = Rider.objects.get(pk=rider_id)
        Rider.objects.filter(pk=rider_id).update(presence="IDLE" if active_job_count(r) == 0 else "ASSIGNED")
        transaction.on_commit(lambda: broadcast(f"rider.{rider_id}", {"type": "job.cancelled", "jobId": str(job.id), "reason": reason}))
        from .batching import schedule_replan

        schedule_replan(rider_id)
    ev = {"type": "job.cancelled", "jobId": str(job.id), "orderId": str(job.order_id), "status": "CANCELLED"}
    transaction.on_commit(lambda: (broadcast("dispatch", ev), broadcast(f"order.{job.order_id}", ev)))


@transaction.atomic
def keep_searching(job: DeliveryJob, actor: str = "customer") -> DeliveryJob:
    job = DeliveryJob.objects.select_for_update().get(pk=job.pk)
    state.assert_delivery(job.status, "SEARCHING", actor)
    job.status, job.round, job.searching_since, job.no_rider_alerted_at = "SEARCHING", 0, timezone.now(), None
    if actor != "system":  # a person asked: everyone gets a fresh chance (an automatic retry doesn't re-ask decliners)
        DeliveryOffer.objects.filter(job=job, status__in=["EXPIRED", "DECLINED"]).delete()
    job.save()
    from ..tasks import run_dispatch_round

    ev = {"type": "job.searching", "jobId": str(job.id), "orderId": str(job.order_id), "reason": "retry"}
    transaction.on_commit(lambda: (broadcast(f"order.{job.order_id}", ev), broadcast("dispatch", ev), run_dispatch_round.delay(str(job.id))))
    return job


def revive_no_rider_jobs(limit: int = 20) -> int:
    """NO_RIDER after a short search (≈ maxRounds × 8 s) used to be final until someone pressed Keep searching. Retry
    automatically (orders still open, from the last NO_RIDER_RETRY_HOURS) as soon as an eligible rider is around:
    one who just came online, finished a job or moved within range."""
    cfg = _cfg()
    if cfg.mode == "manual":
        return 0
    if cfg.mode == "auto":
        if not assignable_riders().exists():
            return 0
        waiting = (DeliveryJob.objects.filter(status="NO_RIDER", order__status__in=state.ORDER_ACTIVE)
                   .order_by("created_at").values_list("pk", flat=True)[:limit])
        return sum(bool(auto_assign(pk).get("ok")) for pk in list(waiting))
    since = timezone.now() - timedelta(hours=NO_RIDER_RETRY_HOURS)
    n = 0
    for job in DeliveryJob.objects.filter(status="NO_RIDER", order__status__in=state.ORDER_ACTIVE, created_at__gte=since).select_related("order", "store").order_by("created_at")[:limit]:
        found = online_candidates(job.pickup.y, job.pickup.x, cfg.maxRadiusMeters)
        if not found or not rank(job, found, open_radius_m=cfg.maxRadiusMeters):
            continue
        try:
            keep_searching(job, "system")
            n += 1
        except ApiError:
            continue
    return n


def watchdog() -> dict[str, int]:
    """Every 30s: retry waiting jobs, alert on stuck searches, drop stale riders from the GEO set."""
    cfg = _cfg()
    now = timezone.now()
    alerted = 0
    for job in DeliveryJob.objects.filter(status__in=["SEARCHING", "OFFERED"], searching_since__lt=now - timedelta(minutes=cfg.noRiderAlertMinutes), no_rider_alerted_at__isnull=True).select_related("order", "store"):
        DeliveryJob.objects.filter(pk=job.pk).update(no_rider_alerted_at=now)
        broadcast("dispatch", {"type": "job.stuck", "jobId": str(job.id), "orderId": str(job.order_id), "number": job.order.number, "alert": True})
        _alert_dispatchers(f"{job.order.number} waiting for a rider", f"Searching for {cfg.noRiderAlertMinutes}+ minutes from {job.store.name}")
        alerted += 1
    for job in DeliveryJob.objects.filter(status="OFFERED"):
        if not DeliveryOffer.objects.filter(job=job, status="PENDING", expires_at__gt=now - timedelta(seconds=5)).exists():
            expire(str(job.id), list(DeliveryOffer.objects.filter(job=job, status="PENDING").values_list("id", flat=True)))
    stale = 0
    try:
        members = _r().zrange(GEO_KEY, 0, -1)
        for rid in members:
            last = int(_r().hget(RIDER_KEY.format(id=rid), "lastSeen") or 0)
            if time.time() - last > max(cfg.heartbeatTtlSeconds * 4, 300):
                _r().zrem(GEO_KEY, rid)
                if Rider.objects.filter(id=rid, presence="IDLE").update(presence="OFFLINE", online_since=None):
                    # Their app may only be asleep: its next ping or fix brings them back (see _revive).
                    _r().set(AUTO_OFFLINE_KEY.format(id=rid), "1", ex=AUTO_OFFLINE_TTL_S)
                    broadcast("dispatch", {"type": "rider.presence", "riderId": str(rid), "presence": "OFFLINE"})
                stale += 1
    except Exception:  # noqa: BLE001, S110
        pass
    revived = 0
    if cfg.mode != "manual":
        for job in DeliveryJob.objects.filter(status="SEARCHING").values_list("id", flat=True)[:50]:
            run_round(str(job))
        try:
            revived = revive_no_rider_jobs()
        except Exception:  # noqa: BLE001 — the watchdog must keep running
            logger.warning("no-rider retry failed", exc_info=True)
    return {"alerted": alerted, "staleRiders": stale, "noRiderRetried": revived, "locationLost": location_watchdog(now)}


LOCATION_LOST_SECONDS = 60


def location_watchdog(now=None) -> int:
    """M10 §5: a rider holding a job whose last fix is older than 60 s (and who accepted more than 60 s ago) is
    "location lost": dispatch sees it on Live operations and the rider gets one push per episode. The app shows its
    own full-width warning from the same 60 s rule; the next fix clears both."""
    from notifications.service import notify

    now = now or timezone.now()
    cutoff = now - timedelta(seconds=LOCATION_LOST_SECONDS)
    n = 0
    jobs = DeliveryJob.objects.filter(status__in=state.RIDER_HOLDS, rider__isnull=False, location_lost_at__isnull=True, accepted_at__lt=cutoff).select_related("rider__user", "order")
    for job in jobs:
        seen = job.rider.last_seen_at
        if seen is not None and seen >= cutoff:
            continue
        if not DeliveryJob.objects.filter(pk=job.pk, location_lost_at__isnull=True).update(location_lost_at=now):
            continue  # another beat got there first
        n += 1
        payload = {"type": "job.location_lost", "jobId": str(job.id), "riderId": str(job.rider_id), "number": job.order.number, "lastSeenAt": seen.isoformat() if seen else None}
        broadcast("dispatch", payload | {"alert": True})
        broadcast(f"rider.{job.rider_id}", payload)
        try:
            notify(job.rider.user, "rider.location_lost", {"orderNumber": job.order.number}, data={"jobId": str(job.id)}, inbox=False)
        except Exception:  # noqa: BLE001
            logger.warning("location-lost push failed", exc_info=True)
    return n


# ================================================================ output
def offer_out(o: DeliveryOffer) -> dict[str, Any]:
    j = o.job
    order = j.order
    return {
        "id": o.id, "jobId": str(j.id), "expiresAt": o.expires_at.isoformat(), "timeoutSeconds": max(0, int((o.expires_at - timezone.now()).total_seconds())),
        "earning": o.earning, "currency": j.currency, "distanceToStoreMeters": o.distance_to_store_m, "tripDistanceMeters": j.distance_m,
        "store": {"name": j.store.name, "address": j.store.address, "location": {"lat": j.pickup.y, "lng": j.pickup.x}},
        # Drop-off is approximate (~300m grid) until accepted — protects the customer's exact location.
        # Manual orders without GPS have no drop-off point at all.
        "dropoffArea": {"label": order.destination_area or "Customer area", "approx": {"lat": round(j.dropoff.y, 3), "lng": round(j.dropoff.x, 3)} if order.destination is not None else None},
        "locationMode": order.location_mode,
        "items": order.items.count(),
    }


def _mask_phone(p: str | None) -> str | None:
    """+255 7•• ••• 678 — shown in the order card; the Call buttons still dial the full number."""
    if not p:
        return None
    digits = p.replace(" ", "")
    return f"{digits[:4]} {digits[4]}•• ••• {digits[-3:]}" if len(digits) >= 10 else digits


def job_out(j: DeliveryJob, *, for_rider: bool = False) -> dict[str, Any]:
    order = j.order
    show_exact = j.status in state.RIDER_HOLDS
    has_point = order.destination is not None
    nav_target = j.pickup if j.status in ("ACCEPTED", "STARTED", "AT_STORE") else (j.dropoff if has_point else None)
    out = {
        "id": str(j.id), "status": j.status, "orderId": str(order.id), "orderNumber": order.number, "earning": j.earning, "currency": j.currency, "distanceMeters": j.distance_m,
        "store": {"id": str(j.store_id), "name": j.store.name, "address": j.store.address, "phone": j.store.phone or None, "location": {"lat": j.pickup.y, "lng": j.pickup.x}},
        "dropoff": {
            "location": {"lat": j.dropoff.y, "lng": j.dropoff.x} if has_point else None, "label": order.destination_label, "area": order.destination_area, "landmark": order.landmark_note or None,
            # Manual mode: what the customer wrote. Riders without a pin call the customer.
            "locationMode": order.location_mode, "locationDetails": order.location_details or None, "deliveryNotes": order.delivery_notes or None,
        } if show_exact or not for_rider else None,
        "customer": {"firstName": (order.contact_name or "Customer").split(" ")[0], "name": order.contact_name or None, "phone": order.contact_phone, "maskedPhone": _mask_phone(order.contact_phone)} if show_exact else None,
        "payment": {"method": order.payment_method, "status": order.payment_status, "collect": order.total if order.payment_method == "CASH_ON_DELIVERY" and order.payment_status != "PAID" else 0},
        "items": [
            {"title": i.title, "options": i.options_label, "qty": i.qty, "unitPrice": i.unit_price, "lineTotal": i.line_total, "image": media_out(i.image) if i.image_id else None}
            for i in order.items.all()
        ],
        "totals": {"subtotal": order.subtotal, "discount": order.discount, "deliveryFee": order.delivery_fee, "total": order.total},
        "createdAt": j.created_at.isoformat(),
        "route": j.route_polyline or None, "routeLeg": j.route_leg or None, "routeTraffic": j.route_traffic or [], "etaSeconds": j.eta_seconds, "pinRequired": settings_service.get("delivery.dispatch").deliveryPinEnabled,
        "cashConfirmRequired": settings_service.get("delivery.dispatch").codRequiresCashConfirm and order.payment_method == "CASH_ON_DELIVERY" and order.payment_status != "PAID",
        "photoRequired": settings_service.get("delivery.dispatch").proofPhotoRequired,
        "nextStep": {"ACCEPTED": "STARTED", "STARTED": "AT_STORE", "AT_STORE": "PICKED_UP", "PICKED_UP": "EN_ROUTE", "EN_ROUTE": "ARRIVED", "ARRIVED": "COMPLETED"}.get(j.status),
        "timeline": {k: getattr(j, f"{k}_at").isoformat() if getattr(j, f"{k}_at") else None for k in ("accepted", "started", "at_store", "picked_up", "en_route", "arrived", "completed")},
        "navigationUrl": f"https://www.google.com/maps/dir/?api=1&destination={nav_target.y},{nav_target.x}&travelmode=driving" if show_exact and nav_target is not None else None,
    }
    if for_rider and show_exact:
        # Maps §4: turn-by-turn steps (fallback when the Navigation SDK isn't available) and alternatives.
        out["routeSteps"] = j.route_steps or []
        out["routeAlternatives"] = j.route_alternatives or []
    return out
