"""Maps §8 — Admin → Reports → Maps quality: is location, search, routing and Google reliability getting better?

Every metric is computed for the last 7 and 30 days, with the window before each for the trend, plus a daily series
(30 days) for the sparkline. Sources:
- Location: `Order.location_meta` (how the delivery point was found) and the rider's hand-over point.
- Search: `PlaceSearchSession` (one per Places session token).
- Routes / ETA: `DeliveryJob` predictions (first prediction per leg, never moved) vs actual arrival, reroutes,
  and how each leg was navigated (Maps §5).
- Reliability: per-API counters kept by `google_maps._send` (Maps §7).
"""
from __future__ import annotations

import statistics
from collections import defaultdict
from collections.abc import Callable
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from typing import Any

from django.utils import timezone

from core.integrations import google_maps

PIN_EDITED_M = 3  # a pin dragged less than this is a nudge, not an edit


def _median(xs: list[float]) -> float | None:
    return round(statistics.median(xs), 1) if xs else None


def _pct(n: int, d: int) -> float | None:
    return round(100 * n / d, 1) if d else None


def _p90(xs: list[float]) -> float | None:
    if not xs:
        return None
    s = sorted(xs)
    return round(s[min(len(s) - 1, int(round(0.9 * (len(s) - 1))))], 1)


@dataclass
class Metric:
    key: str
    group: str
    label: str
    unit: str  # "%", "m", "min", "s", "ms", ""
    better: str  # "up" | "down"
    source: str  # loc | search | job | api
    fn: Callable[[list[Any]], float | None]
    hint: str = ""


# ------------------------------------------------------------------ row builders


def _loc_rows(start: date, end: date) -> list[dict]:
    from commerce.models import Order

    out = []
    qs = (
        Order.objects.filter(placed_at__date__gte=start, placed_at__date__lte=end, location_mode="automatic", destination__isnull=False)
        .exclude(status__in=["PENDING_PAYMENT", "FAILED"])
        .select_related("delivery")
        .only("placed_at", "location_meta", "location_accuracy_m", "destination", "delivery__handover_location")
    )
    for o in qs.iterator():
        m = o.location_meta or {}
        job = getattr(o, "delivery", None)
        hand = getattr(job, "handover_location", None) if job else None
        out.append({
            "day": timezone.localtime(o.placed_at).date(),
            "meta": m,
            "accuracy": m.get("accuracy", o.location_accuracy_m),
            "handover_m": google_maps.haversine_m((o.destination.y, o.destination.x), (hand.y, hand.x)) if hand is not None else None,
        })
    return out


def _search_rows(start: date, end: date) -> list[dict]:
    from commerce.models import PlaceSearchSession

    return [
        {"day": timezone.localtime(s.started_at).date(), "queries": s.queries, "zero": s.zero_result_queries, "selected": s.selected_at is not None,
         "seconds": (s.selected_at - s.started_at).total_seconds() if s.selected_at else None, "position": s.position}
        for s in PlaceSearchSession.objects.filter(started_at__date__gte=start, started_at__date__lte=end).iterator()
        if s.queries or s.selected_at
    ]


def _job_rows(start: date, end: date) -> list[dict]:
    from delivery.models import DeliveryJob

    out = []
    qs = DeliveryJob.objects.filter(completed_at__date__gte=start, completed_at__date__lte=end).only(
        "completed_at", "predicted_store_at", "at_store_at", "predicted_client_at", "arrived_at", "reroutes", "navigation"
    )
    for j in qs.iterator():
        out.append({
            "day": timezone.localtime(j.completed_at).date(),
            "store_err": abs((j.at_store_at - j.predicted_store_at).total_seconds()) / 60 if j.at_store_at and j.predicted_store_at else None,
            "client_err": abs((j.arrived_at - j.predicted_client_at).total_seconds()) / 60 if j.arrived_at and j.predicted_client_at else None,
            "rerouted": (j.reroutes or 0) > 0,
            "legs": [v for v in (j.navigation or {}).values() if v in ("in_app", "external")],
        })
    return out


def _api_rows(start: date, end: date) -> list[dict]:
    out = []
    d = start
    while d <= end:
        for api, s in google_maps.day_stats(d.isoformat()).items():
            out.append({"day": d, "api": api, **s})
        d += timedelta(days=1)
    return out


def _latency(rows: list[dict], q: float) -> float | None:
    buckets: dict[str, int] = defaultdict(int)
    for r in rows:
        for k, v in r.items():
            if isinstance(k, str) and k.startswith("ms:"):
                buckets[k[3:]] += v
    total = sum(buckets.values())
    if not total:
        return None
    seen = 0
    for b in [*map(str, google_maps.LATENCY_BUCKETS_MS), "inf"]:
        seen += buckets.get(b, 0)
        if seen >= q * total:
            return float(b) if b != "inf" else float(google_maps.LATENCY_BUCKETS_MS[-1] * 2)
    return None


# ------------------------------------------------------------------ metrics


def _meta(r: dict, k: str) -> Any:
    return r["meta"].get(k)


METRICS: list[Metric] = [
    Metric("autoConfirmed", "location", "Checkouts auto-confirmed", "%", "up", "loc", lambda rs: _pct(sum(1 for r in rs if _meta(r, "autoConfirmed")), len(rs)), "GPS precise enough that the shopper didn't need the confirm-pin step"),
    Metric("fixAccuracy", "location", "Median fix accuracy", "m", "down", "loc", lambda rs: _median([float(r["accuracy"]) for r in rs if isinstance(r["accuracy"], int | float)])),
    Metric("pinEdited", "location", "Pins edited", "%", "down", "loc", lambda rs: _pct(sum(1 for r in rs if (_meta(r, "pinMovedMeters") or 0) >= PIN_EDITED_M), len(rs)), f"Moved {PIN_EDITED_M} m or more on the confirm-pin map"),
    Metric("pinMoved", "location", "Median distance a pin was moved", "m", "down", "loc", lambda rs: _median([float(_meta(r, "pinMovedMeters")) for r in rs if (_meta(r, "pinMovedMeters") or 0) >= PIN_EDITED_M])),
    Metric("approximate", "location", "Approximate location permission", "%", "down", "loc", lambda rs: _pct(sum(1 for r in rs if _meta(r, "approximate") or _meta(r, "permission") == "approximate"), len(rs))),
    Metric("handoverGap", "location", "Confirmed pin → actual hand-over", "m", "down", "loc", lambda rs: _median([r["handover_m"] for r in rs if r["handover_m"] is not None]), "Where the rider actually handed the order over"),
    Metric("searchSelected", "search", "Searches ending in a selection", "%", "up", "search", lambda rs: _pct(sum(1 for r in rs if r["selected"]), len(rs))),
    Metric("zeroResult", "search", "Searches with a zero-result query", "%", "down", "search", lambda rs: _pct(sum(1 for r in rs if r["zero"]), len(rs))),
    Metric("timeToSelect", "search", "Median time to select", "s", "down", "search", lambda rs: _median([r["seconds"] for r in rs if r["seconds"] is not None])),
    Metric("position", "search", "Median result position chosen", "", "down", "search", lambda rs: _median([float(r["position"]) for r in rs if r["position"]])),
    Metric("etaStore", "routes", "ETA error to the store (median)", "min", "down", "job", lambda rs: _median([r["store_err"] for r in rs if r["store_err"] is not None])),
    Metric("etaStoreP90", "routes", "ETA error to the store (P90)", "min", "down", "job", lambda rs: _p90([r["store_err"] for r in rs if r["store_err"] is not None])),
    Metric("etaClient", "routes", "ETA error to the customer (median)", "min", "down", "job", lambda rs: _median([r["client_err"] for r in rs if r["client_err"] is not None])),
    Metric("etaClientP90", "routes", "ETA error to the customer (P90)", "min", "down", "job", lambda rs: _p90([r["client_err"] for r in rs if r["client_err"] is not None])),
    Metric("reroutes", "routes", "Trips with a re-route", "%", "down", "job", lambda rs: _pct(sum(1 for r in rs if r["rerouted"]), len(rs))),
    Metric("inAppNav", "routes", "Legs navigated in the app", "%", "up", "job", lambda rs: _pct(sum(r["legs"].count("in_app") for r in rs), sum(len(r["legs"]) for r in rs)), "In-app guidance vs Google Maps / Apple Maps"),
    Metric("apiErrors", "reliability", "Google API error rate", "%", "down", "api", lambda rs: _pct(sum(r.get("errors", 0) for r in rs), sum(r.get("calls", 0) for r in rs))),
    Metric("apiP50", "reliability", "Google latency P50", "ms", "down", "api", lambda rs: _latency(rs, 0.5)),
    Metric("apiP95", "reliability", "Google latency P95", "ms", "down", "api", lambda rs: _latency(rs, 0.95)),
    Metric("breakerTrips", "reliability", "Circuit-breaker trips", "", "down", "api", lambda rs: float(sum(r.get("trips", 0) for r in rs)) if rs else 0.0),
]


def report(today: date | None = None) -> dict[str, Any]:
    today = today or timezone.localdate()
    start = today - timedelta(days=59)
    rows = {"loc": _loc_rows(start, today), "search": _search_rows(start, today), "job": _job_rows(start, today), "api": _api_rows(start, today)}

    def window(rs: list[dict], days: int, back: int = 0) -> list[dict]:
        hi = today - timedelta(days=back * days)
        lo = hi - timedelta(days=days - 1)
        return [r for r in rs if lo <= r["day"] <= hi]

    def samples(rs: list[dict]) -> int:
        return len(rs)

    days30 = [today - timedelta(days=i) for i in range(29, -1, -1)]
    metrics = []
    for m in METRICS:
        rs = rows[m.source]
        by_day: dict[date, list[dict]] = defaultdict(list)
        for r in rs:
            by_day[r["day"]].append(r)
        metrics.append({
            "key": m.key, "group": m.group, "label": m.label, "unit": m.unit, "better": m.better, "hint": m.hint,
            "d7": m.fn(window(rs, 7)), "prev7": m.fn(window(rs, 7, 1)), "d30": m.fn(window(rs, 30)), "prev30": m.fn(window(rs, 30, 1)),
            "n7": samples(window(rs, 7)), "n30": samples(window(rs, 30)),
            "series": [{"date": d.isoformat(), "value": m.fn(by_day.get(d, [])) if by_day.get(d) else None} for d in days30],
        })
    apis = []
    last30 = window(rows["api"], 30)
    for api in google_maps.TIMEOUTS:
        rs = [r for r in last30 if r["api"] == api]
        calls = sum(r.get("calls", 0) for r in rs)
        if not calls and not any(r.get("trips") for r in rs):
            continue
        rs7 = [r for r in window(rows["api"], 7) if r["api"] == api]
        apis.append({
            "api": api, "name": google_maps.API_NAMES.get(api, api), "open": google_maps.breaker_open(api),
            "calls7": sum(r.get("calls", 0) for r in rs7), "calls30": calls,
            "errorRate30": _pct(sum(r.get("errors", 0) for r in rs), calls), "p50": _latency(rs, 0.5), "p95": _latency(rs, 0.95), "trips30": sum(r.get("trips", 0) for r in rs),
        })
    from commerce.models import PlaceSearchSession

    since = datetime.combine(today - timedelta(days=29), time.min, tzinfo=timezone.get_current_timezone())
    zero = list(
        PlaceSearchSession.objects.filter(started_at__gte=since, zero_result_queries__gt=0).exclude(last_zero_query="")
        .values_list("last_zero_query", flat=True).order_by("-started_at")[:200]
    )
    counts: dict[str, int] = defaultdict(int)
    shown: dict[str, str] = {}  # the newest spelling shoppers used, grouped case-insensitively
    for q in zero:
        counts[q.lower()] += 1
        shown.setdefault(q.lower(), q)
    return {
        "today": today.isoformat(),
        "metrics": metrics,
        "apis": apis,
        "zeroResultQueries": [{"q": shown[q], "count": n} for q, n in sorted(counts.items(), key=lambda kv: -kv[1])[:15]],
    }


def csv_rows(rep: dict[str, Any]) -> list[dict[str, Any]]:
    return [{k: m[k] for k in ("group", "label", "unit", "d7", "prev7", "d30", "prev30", "n7", "n30")} for m in rep["metrics"]]
