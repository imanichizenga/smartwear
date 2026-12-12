"""
Maps §4 — Roads API on finished trips: the rider's recorded pings snapped to the roads they followed (Snap to Roads,
interpolated), giving clean History / Live Operations replays and the distance actually travelled
(`DeliveryJob.travelled_m`, shown with the replay and in the Done list). Mocked fixes are left out. Without Google
(simulation, or the API failing) the raw path is used, minus GPS jitter.
"""
from __future__ import annotations

import logging
from typing import Any

from django.db.models import Q

from core import settings_service
from core.exceptions import ApiError
from core.integrations import maps, polyline
from core.integrations.google_maps import path_length_m

from ..models import DeliveryJob, RiderLocationPing

logger = logging.getLogger(__name__)
MAX_POINTS = 2000


def trip_points(j: DeliveryJob) -> list[tuple[float, float]]:
    q = Q(job=j)
    if j.rider_id and j.accepted_at:
        window = Q(rider_id=j.rider_id, recorded_at__gte=j.accepted_at)
        end = j.completed_at or j.cancelled_at
        q |= window & Q(recorded_at__lte=end) if end else window
    pts = [(p.y, p.x) for p in RiderLocationPing.objects.filter(q, mocked=False).order_by("recorded_at").values_list("location", flat=True)[:MAX_POINTS * 3]]
    if len(pts) > MAX_POINTS:
        step = len(pts) / MAX_POINTS
        pts = [pts[int(k * step)] for k in range(MAX_POINTS)] + [pts[-1]]
    return pts


def snap_job(job_id: str) -> dict[str, Any]:
    j = DeliveryJob.objects.filter(id=job_id).first()
    if j is None:
        return {}
    pts = trip_points(j)
    if len(pts) < 2:
        return {"points": len(pts)}
    snapped, source = pts, "raw"
    if settings_service.get("maps.google").snapToRoads:
        try:
            snapped = maps.get().snap_to_roads(pts)
            source = "roads" if not maps.is_simulation() else "simulation"
        except ApiError as e:
            logger.warning("snap to roads failed for %s: %s", job_id, e.message)
    j.snapped_polyline = polyline.encode(snapped)
    j.travelled_m = path_length_m(snapped)
    j.save(update_fields=["snapped_polyline", "travelled_m"])
    return {"points": len(pts), "snapped": len(snapped), "travelledMeters": j.travelled_m, "source": source}
