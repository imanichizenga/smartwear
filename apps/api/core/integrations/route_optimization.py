"""
Maps §4 — multi-drop batching: the best order of a rider's pickups and drop-offs, respecting each order's promised
time and pickups before their drop-offs.

* **Google Route Optimization API** (`projects/{id}:optimizeTours`) when a service account is configured in
  Settings → Google Maps (the API takes OAuth only, never an API key). The token comes from a JWT signed with the
  service account's key and exchanged at Google's token endpoint (scope cloud-platform), cached until it expires.
* **Local optimiser** otherwise (simulation, no service account, or Google failing): exact search over every
  pickup-before-drop-off order for up to 4 orders, cheapest insertion above, on a travel-time matrix from the active
  maps provider. Cost = total travel time + 3 × minutes late.

Both return the same shape: {"stops": [{"shipment", "kind": pickup|dropoff, "location", "etaAt"}], "source",
"totalSeconds", "lateSeconds", "skipped": [shipment ids]}.
"""
from __future__ import annotations

import itertools
import json
import logging
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any

import httpx

from core import settings_service
from core.exceptions import ApiError

from . import maps

logger = logging.getLogger(__name__)

ENDPOINT = "https://routeoptimization.googleapis.com/v1/projects/{project}:optimizeTours"
TOKEN_URL = "https://oauth2.googleapis.com/token"
SCOPE = "https://www.googleapis.com/auth/cloud-platform"
LATE_WEIGHT = 3
_token: dict[str, Any] = {}


@dataclass
class Shipment:
    id: str
    dropoff: tuple[float, float]
    pickup: tuple[float, float] | None = None  # None: already picked up
    ready_at: datetime | None = None  # earliest pickup (the store marked it ready, or now)
    deliver_by: datetime | None = None  # the promised time
    pickup_seconds: int = 180
    dropoff_seconds: int = 240
    label: str = ""
    meta: dict[str, Any] = field(default_factory=dict)


def _cfg():
    return settings_service.get("maps.google")


def google_configured() -> bool:
    c = _cfg()
    return c.provider == "google" and bool(c.routeOptimizationProjectId and c.routeOptimizationServiceAccountJson)


def _access_token() -> str:
    import jwt

    now = int(time.time())
    if _token.get("value") and _token.get("exp", 0) - 60 > now:
        return _token["value"]
    try:
        sa = json.loads(_cfg().routeOptimizationServiceAccountJson)
        assertion = jwt.encode({"iss": sa["client_email"], "scope": SCOPE, "aud": TOKEN_URL, "iat": now, "exp": now + 3600}, sa["private_key"], algorithm="RS256",
                               headers={"kid": sa.get("private_key_id", "")})
    except (ValueError, KeyError, TypeError) as e:
        raise ApiError.upstream("Google Route Optimization", "The service account JSON is not valid — download a new key in Google Cloud → IAM → Service accounts.") from e
    try:
        r = maps.google_maps._send("oauth", "POST", TOKEN_URL, data={"grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": assertion}, timeout=8)
    except (httpx.HTTPError, maps.google_maps.CircuitOpen) as e:
        raise ApiError.upstream("Google Route Optimization", maps.google_maps.explain("routeopt", status="NETWORK")) from e
    d = r.json() if r.content else {}
    if not r.is_success or "access_token" not in d:
        raise ApiError.upstream("Google Route Optimization", f"Google refused the service account: {d.get('error_description') or d.get('error') or r.status_code}")
    _token.update(value=d["access_token"], exp=now + int(d.get("expires_in", 3600)))
    return _token["value"]


def _ts(t: datetime) -> str:
    return t.astimezone().isoformat()


def _latlng(p: tuple[float, float]) -> dict[str, float]:
    return {"latitude": p[0], "longitude": p[1]}


def request_body(start: tuple[float, float], shipments: list[Shipment], now: datetime, horizon_h: int = 4) -> dict[str, Any]:
    end = now + timedelta(hours=horizon_h)
    model_shipments = []
    for s in shipments:
        delivery: dict[str, Any] = {"arrivalLocation": _latlng(s.dropoff), "duration": f"{s.dropoff_seconds}s"}
        if s.deliver_by and s.deliver_by > now:
            # Soft deadline: late is allowed but costs (a hard window would drop the order instead).
            delivery["timeWindows"] = [{"softEndTime": _ts(s.deliver_by), "costPerHourAfterSoftEndTime": 600}]
        sh: dict[str, Any] = {"label": s.id, "deliveries": [delivery]}
        if s.pickup is not None:
            pickup: dict[str, Any] = {"arrivalLocation": _latlng(s.pickup), "duration": f"{s.pickup_seconds}s"}
            if s.ready_at and s.ready_at > now:
                pickup["timeWindows"] = [{"startTime": _ts(s.ready_at)}]
            sh["pickups"] = [pickup]
        model_shipments.append(sh)
    return {
        "timeout": "5s",
        "model": {
            "globalStartTime": _ts(now), "globalEndTime": _ts(end), "shipments": model_shipments,
            "vehicles": [{"startLocation": _latlng(start), "costPerHour": 60, "travelMode": "DRIVING", "label": "rider"}],
        },
    }


def parse_response(d: dict, shipments: list[Shipment], now: datetime) -> dict[str, Any]:
    stops = []
    route = (d.get("routes") or [{}])[0]
    for v in route.get("visits") or []:
        s = shipments[int(v.get("shipmentIndex", 0))]
        pickup = bool(v.get("isPickup"))
        at = v.get("startTime")
        stops.append({"shipment": s.id, "kind": "pickup" if pickup else "dropoff", "location": {"lat": (s.pickup if pickup else s.dropoff)[0], "lng": (s.pickup if pickup else s.dropoff)[1]},
                      "etaAt": at, "label": s.label})
    skipped = [shipments[int(x.get("index", 0))].id for x in d.get("skippedShipments") or []]
    late = 0
    for st in stops:
        s = next(x for x in shipments if x.id == st["shipment"])
        if st["kind"] == "dropoff" and s.deliver_by and st["etaAt"]:
            late += max(0, int((datetime.fromisoformat(st["etaAt"].replace("Z", "+00:00")) - s.deliver_by).total_seconds()))
    metrics = route.get("metrics") or {}
    total = int(float(str(metrics.get("totalDuration") or "0s").rstrip("s") or 0))
    return {"stops": stops, "source": "google", "totalSeconds": total, "lateSeconds": late, "skipped": skipped}


def optimize_google(start: tuple[float, float], shipments: list[Shipment], now: datetime) -> dict[str, Any]:
    token = _access_token()
    try:
        r = maps.google_maps._send("routeopt", "POST", ENDPOINT.format(project=_cfg().routeOptimizationProjectId), json=request_body(start, shipments, now), timeout=15,
                       headers={"Authorization": f"Bearer {token}", "X-Goog-User-Project": _cfg().routeOptimizationProjectId})
    except (httpx.HTTPError, maps.google_maps.CircuitOpen) as e:
        raise ApiError.upstream("Google Route Optimization", maps.google_maps.explain("routeopt", status="NETWORK")) from e
    d = r.json() if r.content else {}
    if not r.is_success:
        err = d.get("error") or {}
        raise ApiError.upstream("Google Route Optimization", maps.google_maps.explain("routeopt", status=err.get("status") or r.status_code, message=err.get("message", "")))
    return parse_response(d, shipments, now)


# ------------------------------------------------------------------ local optimiser


def _sequence_cost(seq: list[tuple[int, str]], shipments: list[Shipment], idx: dict[tuple[int, str], int], mx: list[list[int]], now: datetime) -> tuple[float, int, int, list[datetime]]:
    t = now
    pos = 0  # matrix index 0 = the rider
    travel = late = 0
    etas = []
    for si, kind in seq:
        s = shipments[si]
        j = idx[(si, kind)]
        leg = mx[pos][j]
        travel += leg
        t += timedelta(seconds=leg)
        if kind == "pickup" and s.ready_at and s.ready_at > t:
            t = s.ready_at  # wait at the counter
        etas.append(t)
        if kind == "dropoff" and s.deliver_by and t > s.deliver_by:
            late += int((t - s.deliver_by).total_seconds())
        t += timedelta(seconds=s.pickup_seconds if kind == "pickup" else s.dropoff_seconds)
        pos = j
    total = int((t - now).total_seconds())
    return total + LATE_WEIGHT * late, total, late, etas


def _valid_orders(shipments: list[Shipment]):
    visits = [(i, "pickup") for i, s in enumerate(shipments) if s.pickup is not None] + [(i, "dropoff") for i in range(len(shipments))]
    for perm in itertools.permutations(visits):
        seen = set()
        ok = True
        for si, kind in perm:
            if kind == "dropoff" and shipments[si].pickup is not None and si not in seen:
                ok = False
                break
            if kind == "pickup":
                seen.add(si)
        if ok:
            yield list(perm)


def _insertion(shipments: list[Shipment], cost) -> list[tuple[int, str]]:
    seq: list[tuple[int, str]] = []
    for i, s in sorted(enumerate(shipments), key=lambda x: x[1].deliver_by.timestamp() if x[1].deliver_by else float("inf")):
        best = None
        if s.pickup is None:
            for b in range(len(seq) + 1):
                cand = seq[:b] + [(i, "dropoff")] + seq[b:]
                c = cost(cand)
                if best is None or c < best[0]:
                    best = (c, cand)
        else:
            for a in range(len(seq) + 1):
                for b in range(a + 1, len(seq) + 2):
                    cand = seq[:a] + [(i, "pickup")] + seq[a:]
                    cand = cand[:b] + [(i, "dropoff")] + cand[b:]
                    c = cost(cand)
                    if best is None or c < best[0]:
                        best = (c, cand)
        seq = best[1]  # type: ignore[index]
    return seq


def optimize_local(start: tuple[float, float], shipments: list[Shipment], now: datetime) -> dict[str, Any]:
    points = [start]
    idx: dict[tuple[int, str], int] = {}
    for i, s in enumerate(shipments):
        if s.pickup is not None:
            idx[(i, "pickup")] = len(points)
            points.append(s.pickup)
        idx[(i, "dropoff")] = len(points)
        points.append(s.dropoff)
    n = len(points)
    mx = [[0] * n for _ in range(n)]
    for el in maps.get().route_matrix(points, points):
        mx[el["o"]][el["d"]] = 0 if el["o"] == el["d"] else el["durationSeconds"]
    cost = lambda seq: _sequence_cost(seq, shipments, idx, mx, now)[0]  # noqa: E731
    if len(shipments) <= 4:
        best = min(_valid_orders(shipments), key=cost)
    else:
        best = _insertion(shipments, cost)
    _, total, late, etas = _sequence_cost(best, shipments, idx, mx, now)
    stops = []
    for (si, kind), at in zip(best, etas, strict=True):
        s = shipments[si]
        p = s.pickup if kind == "pickup" else s.dropoff
        stops.append({"shipment": s.id, "kind": kind, "location": {"lat": p[0], "lng": p[1]}, "etaAt": at.isoformat(), "label": s.label})  # type: ignore[index]
    return {"stops": stops, "source": "local", "totalSeconds": total, "lateSeconds": late, "skipped": []}


def optimize(start: tuple[float, float], shipments: list[Shipment], now: datetime) -> dict[str, Any]:
    if not shipments:
        return {"stops": [], "source": "local", "totalSeconds": 0, "lateSeconds": 0, "skipped": []}
    if google_configured():
        try:
            return optimize_google(start, shipments, now)
        except ApiError as e:
            logger.warning("route optimization fell back to local: %s", e.message)
    return optimize_local(start, shipments, now)
