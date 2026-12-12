"""
Google Maps Platform — server-side only (the mobile binary holds just a display-restricted key).
Places Autocomplete (New) with session tokens + location bias, Place Details (closes the session),
reverse geocoding, Plus Code lookup, Routes API (cached, throttled; falls back to a geodesic estimate).
"""
from __future__ import annotations

import hashlib
import json
import logging
import math
import random
import re
import threading
import time
from concurrent.futures import Future
from datetime import UTC, datetime
from typing import Any

import httpx

from core import settings_service
from core.exceptions import ApiError

logger = logging.getLogger("smartwear.maps")
PLACES = "https://places.googleapis.com/v1"
GEOCODE = "https://maps.googleapis.com/maps/api/geocode/json"
ROUTES = "https://routes.googleapis.com/directions/v2:computeRoutes"
ROUTE_MATRIX = "https://routes.googleapis.com/distanceMatrix/v2:computeRouteMatrix"
ROADS = "https://roads.googleapis.com/v1"
GEOLOCATE = "https://www.googleapis.com/geolocation/v1/geolocate"
STREETVIEW = "https://maps.googleapis.com/maps/api/streetview"
STATICMAP = "https://maps.googleapis.com/maps/api/staticmap"
PLUS_CODE_RE = re.compile(r"^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{0,3}(\s.+)?$", re.I)
DETOUR_FACTOR = 1.32  # urban road distance vs straight line, Dar es Salaam average


def _cfg():
    return settings_service.get("maps.google")


def configured() -> bool:
    return bool(_cfg().serverApiKey)


def _require():
    if not configured():
        raise ApiError.not_configured("Google Maps", "Enter the server API key in Settings → Google Maps.")


# Admin-facing names of each Google API (as they appear in Google Cloud → APIs & Services).
API_NAMES = {"geocode": "Geocoding API", "places": "Places API (New)", "routes": "Routes API", "geolocation": "Geolocation API", "streetview": "Street View Static API", "roads": "Roads API", "routeopt": "Route Optimization API", "staticmap": "Maps Static API"}


def explain(api: str, *, status: str | int | None = None, message: str = "", reason: str = "") -> str:
    """One human sentence for any Google Maps failure — shown in Admin, never a stack trace.
    `status` is the Geocoding `status` ("REQUEST_DENIED"…) or the HTTP code / google.rpc status of the newer APIs;
    `reason` is the google.rpc.ErrorInfo reason (API_KEY_INVALID, SERVICE_DISABLED…) when there is one."""
    name = API_NAMES.get(api, api)
    m = (message or "").lower()
    st = str(status or "").upper()
    r = (reason or "").upper()
    if r == "API_KEY_INVALID" or "api key not valid" in m or "provided api key is invalid" in m:
        return "The server API key is not valid — copy it again from Google Cloud → APIs & Services → Credentials."
    if r in ("API_KEY_HTTP_REFERRER_BLOCKED", "API_KEY_IP_ADDRESS_BLOCKED", "API_KEY_ANDROID_APP_BLOCKED", "API_KEY_IOS_APP_BLOCKED") or "referer restrictions" in m or "ip address" in m and "not authorized" in m:
        return f"This key is restricted to other apps, websites or IP addresses — allow this server for the {name} in Google Cloud → Credentials (a server key needs no website restriction)."
    if r == "API_KEY_SERVICE_BLOCKED" or "requests to this api" in m and "are blocked" in m:
        return f"This key is not allowed to call the {name} — add it under API restrictions in Google Cloud → Credentials."
    if r == "SERVICE_DISABLED" or "has not been used in project" in m or "it is disabled" in m or "not authorized to use this api" in m or "api is not enabled" in m:
        return f"{name} is not enabled for this key — enable it in Google Cloud → APIs & Services."
    if r == "BILLING_DISABLED" or "billing" in m:
        return "Billing is not enabled on the Google Cloud project — add a billing account in Google Cloud → Billing."
    if st in ("OVER_QUERY_LIMIT", "OVER_DAILY_LIMIT", "RESOURCE_EXHAUSTED", "429") or r == "RATE_LIMIT_EXCEEDED":
        return f"{name} quota is used up for now — raise the quota in Google Cloud → APIs & Services → Quotas, or try again later."
    if st in ("INVALID_REQUEST", "INVALID_ARGUMENT", "400"):
        return f"{name} rejected the request: {message or 'invalid request'}"
    if st in ("REQUEST_DENIED", "PERMISSION_DENIED", "403"):
        return f"{name} refused this key: {message or 'request denied'} — check the key in Google Cloud → Credentials."
    if st in ("UNKNOWN_ERROR", "UNAVAILABLE", "INTERNAL", "500", "502", "503", "504"):
        return f"{name} is having trouble right now — try again in a minute."
    if st == "NETWORK":
        return f"{name} could not be reached — check this server's internet connection."
    return f"{name}: {message or st or 'unknown error'}"


# ------------------------------------------------------------------ reliability (Maps §7)
# Every Google call goes through `_send`: a timeout per API, retries with jitter on 429/5xx and network errors, a
# per-API circuit breaker (repeated transient failures → open for a cooldown; the dispatcher in maps.py then serves
# the simulation provider so customers can still pin and order), identical concurrent calls coalesced, and per-API
# counters (calls, errors, latency, breaker trips) for Admin → Reports → Maps quality.

TIMEOUTS = {"places": 6.0, "geocode": 6.0, "routes": 6.0, "matrix": 8.0, "roads": 8.0, "geolocation": 6.0, "streetview": 6.0, "staticmap": 8.0, "routeopt": 20.0, "oauth": 8.0}
RETRIES = 2  # after the first try
BREAKER_FAILURES = 5  # transient failures …
BREAKER_WINDOW_S = 60  # … within this window open the breaker …
BREAKER_COOLDOWN_S = 60  # … for this long; the next call after it is the trial
LATENCY_BUCKETS_MS = (100, 200, 400, 800, 1600, 3200, 6400, 12800)
STATS_TTL_S = 40 * 86400
_TRANSIENT = {429, 500, 502, 503, 504}


class CircuitOpen(Exception):  # noqa: N818 — reads better at call sites than CircuitOpenError
    """Raised instead of calling Google while an API's breaker is open."""

    def __init__(self, api: str) -> None:
        super().__init__(f"{API_NAMES.get(api, api)} is paused after repeated failures")
        self.api = api


def _redis():
    return settings_service.redis_client()


def breaker_open(api: str) -> bool:
    try:
        return bool(_redis().exists(f"sw:maps:cb:{api}"))
    except Exception:  # noqa: BLE001 — Redis down must not stop maps
        return False


def open_breakers() -> list[str]:
    return [a for a in TIMEOUTS if breaker_open(a)]


def _stat(api: str, *, ok: bool, ms: float, trip: bool = False) -> None:
    try:
        day = datetime.now(UTC).strftime("%Y-%m-%d")
        k = f"sw:maps:stat:{day}:{api}"
        bucket = next((b for b in LATENCY_BUCKETS_MS if ms <= b), "inf")
        p = _redis().pipeline()
        p.hincrby(k, "calls", 0 if trip else 1)
        if not ok and not trip:
            p.hincrby(k, "errors", 1)
        if trip:
            p.hincrby(k, "trips", 1)
        else:
            p.hincrby(k, f"ms:{bucket}", 1)
        p.expire(k, STATS_TTL_S)
        p.execute()
        if not trip:
            from monitoring import metrics

            metrics.incr(f"maps_calls:{api}")  # per minute, for the usage-spike alert
    except Exception:  # noqa: BLE001, S110 — metrics never break the call
        pass


def day_stats(day: str) -> dict[str, dict[str, int]]:
    """{api: {calls, errors, trips, ms:<bucket>…}} for one UTC day (YYYY-MM-DD)."""
    out: dict[str, dict[str, int]] = {}
    try:
        r = _redis()
        for api in TIMEOUTS:
            h = r.hgetall(f"sw:maps:stat:{day}:{api}")
            if h:
                out[api] = {(k.decode() if isinstance(k, bytes) else k): int(v) for k, v in h.items()}
    except Exception:  # noqa: BLE001, S110 — no Redis, no stats
        pass
    return out


def _failure(api: str) -> None:
    try:
        r = _redis()
        k = f"sw:maps:cbf:{api}"
        n = r.incr(k)
        if n == 1:
            r.expire(k, BREAKER_WINDOW_S)
        if n >= BREAKER_FAILURES and r.set(f"sw:maps:cb:{api}", "1", ex=BREAKER_COOLDOWN_S, nx=True):
            logger.warning("Maps circuit breaker opened for %s", api)
            _stat(api, ok=False, ms=0, trip=True)
            try:
                from monitoring import metrics

                metrics.incr(f"maps_breaker:{api}")
            except Exception:  # noqa: BLE001, S110
                pass
    except Exception:  # noqa: BLE001, S110
        pass


def _success(api: str) -> None:
    try:
        _redis().delete(f"sw:maps:cbf:{api}")
    except Exception:  # noqa: BLE001, S110
        pass


_inflight: dict[str, Future] = {}
_inflight_lock = threading.Lock()


def _flight_key(method: str, url: str, kw: dict) -> str:
    h = kw.get("headers") or {}
    raw = json.dumps([method, url, kw.get("params"), kw.get("json"), kw.get("data"), h.get("X-Goog-FieldMask")], sort_keys=True, default=str)
    return hashlib.sha1(raw.encode()).hexdigest()  # noqa: S324 — a dedupe key, not security


def _sleep(attempt: int, r: httpx.Response | None) -> None:
    ra = r.headers.get("Retry-After") if r is not None else None
    try:
        wait = min(float(ra), 2.0) if ra else 0.0
    except ValueError:
        wait = 0.0
    time.sleep(wait or (0.2 * 2**attempt + random.uniform(0, 0.2)))  # noqa: S311 — jitter


def _attempts(api: str, method: str, url: str, kw: dict) -> httpx.Response:
    kw.setdefault("timeout", TIMEOUTS.get(api, 6.0))
    t0 = time.monotonic()
    last_exc: Exception | None = None
    r: httpx.Response | None = None
    for attempt in range(RETRIES + 1):
        try:
            r = httpx.request(method, url, **kw)
            last_exc = None
            if r.status_code not in _TRANSIENT:
                break
        except httpx.TransportError as e:  # timeouts, DNS, connection resets
            last_exc, r = e, None
        if attempt < RETRIES:
            _sleep(attempt, r)
    ms = (time.monotonic() - t0) * 1000
    if last_exc is not None or (r is not None and r.status_code in _TRANSIENT):
        _failure(api)
        _stat(api, ok=False, ms=ms)
        if last_exc is not None:
            raise last_exc
    else:
        _success(api)
        _stat(api, ok=r is not None and r.status_code < 400, ms=ms)
    assert r is not None
    return r


def _send(api: str, method: str, url: str, **kw: Any) -> httpx.Response:
    """The one door to Google. Raises CircuitOpen while the API's breaker is open, httpx.TransportError after the
    last retry; otherwise returns the response (status checks stay with the caller)."""
    if breaker_open(api):
        raise CircuitOpen(api)
    key = _flight_key(method, url, kw)
    with _inflight_lock:
        fut = _inflight.get(key)
        leader = fut is None
        if leader:
            fut = _inflight[key] = Future()
    if not leader:
        return fut.result(timeout=kw.get("timeout", TIMEOUTS.get(api, 6.0)) * (RETRIES + 2))
    try:
        r = _attempts(api, method, url, kw)
        fut.set_result(r)
        return r
    except BaseException as e:
        fut.set_exception(e)
        raise
    finally:
        with _inflight_lock:
            _inflight.pop(key, None)


def _rpc_error(r: httpx.Response, d: dict) -> tuple[str, str, str]:
    """(status, message, reason) from a google.rpc error body ({"error": {code, message, status, details[]}})."""
    e = d.get("error") or {}
    reason = next((x.get("reason", "") for x in e.get("details") or [] if isinstance(x, dict) and x.get("reason")), "")
    return str(e.get("status") or r.status_code), e.get("message", f"HTTP {r.status_code}"), reason


def _json(r: httpx.Response) -> dict:
    try:
        d = r.json() if r.content else {}
    except ValueError:
        d = {}
    return d if isinstance(d, dict) else {}


def haversine_m(a: tuple[float, float], b: tuple[float, float]) -> float:
    lat1, lng1, lat2, lng2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lng2 - lng1) / 2) ** 2
    return 2 * 6371000 * math.asin(math.sqrt(h))


def _cache_get(key: str):
    try:
        v = settings_service.redis_client().get(key)
        return json.loads(v) if v else None
    except Exception:  # noqa: BLE001
        return None


def _cache_set(key: str, value: Any, ttl: int) -> None:
    try:
        settings_service.redis_client().set(key, json.dumps(value), ex=ttl)
    except Exception:  # noqa: BLE001, S110
        pass


def autocomplete(text: str, *, session_token: str, lat: float | None, lng: float | None, language: str = "en") -> list[dict[str, Any]]:
    _require()
    cfg = _cfg()
    text = text.strip()[:120]
    if len(text) < 2:
        return []
    body: dict[str, Any] = {"input": text, "sessionToken": session_token, "languageCode": language or cfg.language, "includedRegionCodes": [cfg.regionCode]}
    if lat is not None and lng is not None:
        body["locationBias"] = {"circle": {"center": {"latitude": lat, "longitude": lng}, "radius": float(cfg.autocompleteRadiusMeters)}}
        body["origin"] = {"latitude": lat, "longitude": lng}
    try:
        r = _send("places", "POST", f"{PLACES}/places:autocomplete", json=body, headers={
            "X-Goog-Api-Key": cfg.serverApiKey,
            "X-Goog-FieldMask": "suggestions.placePrediction.placeId,suggestions.placePrediction.text,suggestions.placePrediction.structuredFormat,suggestions.placePrediction.distanceMeters,suggestions.placePrediction.types",
        })
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Places", explain("places", status="NETWORK")) from e
    d = _json(r)
    if not r.is_success:
        st, msg, reason = _rpc_error(r, d)
        logger.warning("places autocomplete %s: %s", st, msg)
        raise ApiError.upstream("Google Places", explain("places", status=st, message=msg, reason=reason))
    out = []
    for s in d.get("suggestions", []):
        p = s.get("placePrediction")
        if not p:
            continue
        sf = p.get("structuredFormat") or {}
        main = sf.get("mainText") or p.get("text") or {}
        out.append({
            "placeId": p["placeId"], "primary": main.get("text", ""), "secondary": (sf.get("secondaryText") or {}).get("text", ""),
            "matches": [{"start": m.get("startOffset", 0), "end": m["endOffset"]} for m in main.get("matches", []) if "endOffset" in m],
            "distanceMeters": p.get("distanceMeters") or None, "types": p.get("types", [])[:3],
        })
    return out


DETAILS_FIELDS = ",".join([
    "id", "displayName", "formattedAddress", "shortFormattedAddress", "location", "viewport", "plusCode", "addressComponents", "types",
    "primaryType", "addressDescriptor", "photos", "entrances", "googleMapsUri",
])


def place_details(place_id: str, *, session_token: str | None, language: str = "en") -> dict[str, Any]:
    """Place Details (New). With the session token it closes the Autocomplete session (one billed session).
    Not cached: the Places terms allow storing place IDs only (and coordinates ≤ 30 days), never names or
    addresses. Entrances (public places only) give the rider a door instead of the building's centre."""
    _require()
    cfg = _cfg()
    params = {"languageCode": language, "regionCode": cfg.regionCode}
    if session_token:
        params["sessionToken"] = session_token
    try:
        r = _send("places", "GET", f"{PLACES}/places/{place_id}", params=params, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": DETAILS_FIELDS})
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Places", explain("places", status="NETWORK")) from e
    d = _json(r)
    if not r.is_success:
        st, msg, reason = _rpc_error(r, d)
        logger.warning("place details %s: %s", st, msg)
        raise ApiError.upstream("Google Places", explain("places", status=st, message=msg, reason=reason))
    return _place_out(d, place_id, language)


def _latlng(v: dict | None) -> dict[str, float] | None:
    v = v or {}
    return {"lat": v["latitude"], "lng": v["longitude"]} if "latitude" in v and "longitude" in v else None


def _place_out(d: dict, place_id: str = "", language: str = "en") -> dict[str, Any]:
    loc = _latlng(d.get("location")) or {}
    vp = d.get("viewport") or {}
    entrances = [
        {**e, "preferred": "PREFERRED" in (x.get("tags") or [])}
        for x in d.get("entrances") or []
        if (e := _latlng(x.get("location")))
    ]
    entrances.sort(key=lambda e: not e["preferred"])
    photo = next(({"name": ph["name"], "width": ph.get("widthPx"), "height": ph.get("heightPx"),
                   "attributions": [{"name": a.get("displayName", ""), "uri": a.get("uri")} for a in ph.get("authorAttributions") or []]}
                  for ph in d.get("photos") or [] if ph.get("name")), None)
    desc = address_descriptor(d.get("addressDescriptor"), language) if d.get("addressDescriptor") else {"landmarks": [], "areas": [], "landmarkHint": None}
    return {
        "placeId": d.get("id", place_id), "name": (d.get("displayName") or {}).get("text", ""), "address": d.get("shortFormattedAddress") or d.get("formattedAddress", ""),
        "lat": loc.get("lat"), "lng": loc.get("lng"), "plusCode": (d.get("plusCode") or {}).get("globalCode", ""), "area": _area(d.get("addressComponents") or [], new_api=True),
        "types": (d.get("types") or [])[:5], "primaryType": d.get("primaryType"),
        "viewport": {"low": _latlng(vp.get("low")), "high": _latlng(vp.get("high"))} if vp else None,
        "entrances": entrances[:5], "photo": photo, "googleMapsUri": d.get("googleMapsUri"), **desc,
    }


SEARCH_FIELDS = ",".join(f"places.{f}" for f in ("id", "displayName", "formattedAddress", "shortFormattedAddress", "location", "types", "primaryType", "googleMapsUri"))


def _places_post(path: str, body: dict, fields: str, what: str) -> dict:
    cfg = _cfg()
    try:
        r = _send("places", "POST", f"{PLACES}/{path}", json=body, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": fields})
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Places", explain("places", status="NETWORK")) from e
    d = _json(r)
    if not r.is_success:
        st, msg, reason = _rpc_error(r, d)
        logger.warning("places %s %s: %s", what, st, msg)
        raise ApiError.upstream("Google Places", explain("places", status=st, message=msg, reason=reason))
    return d


def _hit(p: dict, lat: float | None, lng: float | None) -> dict[str, Any] | None:
    loc = _latlng(p.get("location"))
    if not loc:
        return None
    return {
        "placeId": p.get("id", ""), "primary": (p.get("displayName") or {}).get("text", ""), "secondary": p.get("shortFormattedAddress") or p.get("formattedAddress", ""),
        "location": loc, "types": (p.get("types") or [])[:3], "primaryType": p.get("primaryType"), "googleMapsUri": p.get("googleMapsUri"),
        "distanceMeters": round(haversine_m((lat, lng), (loc["lat"], loc["lng"]))) if lat is not None and lng is not None else None,
    }


def text_search(text: str, *, lat: float | None, lng: float | None, language: str = "en", limit: int = 8) -> list[dict[str, Any]]:
    """Text Search (New) for free text and landmark phrases ("opposite Total station Mikocheni"), biased to the
    shopper. Results carry their location, so picking one needs no Place Details call."""
    _require()
    cfg = _cfg()
    text = text.strip()[:160]
    if len(text) < 2:
        return []
    body: dict[str, Any] = {"textQuery": text, "languageCode": language or cfg.language, "regionCode": cfg.regionCode, "pageSize": max(1, min(limit, 20))}
    if lat is not None and lng is not None:
        body["locationBias"] = {"circle": {"center": {"latitude": lat, "longitude": lng}, "radius": float(min(cfg.autocompleteRadiusMeters, 50000))}}
    d = _places_post("places:searchText", body, SEARCH_FIELDS, "text search")
    return [h for p in d.get("places") or [] if (h := _hit(p, lat, lng))]


def nearby(lat: float, lng: float, *, radius: int = 150, language: str = "en", limit: int = 5) -> list[dict[str, Any]]:
    """Nearby Search (New), nearest first: "You're near Shoppers Plaza" around a dropped pin."""
    _require()
    body = {
        "locationRestriction": {"circle": {"center": {"latitude": lat, "longitude": lng}, "radius": float(max(1, min(radius, 1000)))}},
        "rankPreference": "DISTANCE", "maxResultCount": max(1, min(limit, 20)), "languageCode": language or _cfg().language,
        "excludedPrimaryTypes": ["route", "street_address", "premise", "subpremise"],
    }
    d = _places_post("places:searchNearby", body, SEARCH_FIELDS, "nearby")
    return [h for p in d.get("places") or [] if (h := _hit(p, lat, lng))]


def place_photo(name: str, *, max_px: int = 400) -> tuple[bytes, str] | None:
    """The photo bytes for our signed proxy. Photo names expire and may not be cached: they only live inside a
    short-lived signed link. None when the name has expired (400) or the photo is gone (404)."""
    _require()
    if not re.fullmatch(r"places/[A-Za-z0-9_-]+/photos/[A-Za-z0-9_-]+", name):
        return None
    try:
        r = _send("places", "GET", f"{PLACES}/{name}/media", params={"maxWidthPx": max(1, min(max_px, 1600)), "key": _cfg().serverApiKey}, timeout=8, follow_redirects=True)
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Places", explain("places", status="NETWORK")) from e
    if r.status_code in (400, 404):
        return None
    if not r.is_success:
        raise ApiError.upstream("Google Places", explain("places", status=r.status_code, message=r.text[:200]))
    return r.content, r.headers.get("content-type", "image/jpeg")


def _area(components: list[dict], new_api: bool = False) -> str:
    for want in ("sublocality_level_1", "sublocality", "neighborhood", "locality", "administrative_area_level_2"):
        for c in components:
            if want in c.get("types", []):
                return c.get("shortText" if new_api else "short_name") or c.get("longText" if new_api else "long_name", "")
    return ""


def reverse_geocode(lat: float, lng: float, language: str = "en") -> dict[str, Any]:
    """Readable label for a dropped pin. Not cached: the Geocoding terms allow keeping place IDs (and coordinates
    for ≤ 30 days) only, never the address text; the apps ask once per settled pin."""
    _require()
    descriptors = _cfg().addressDescriptors
    params = {"latlng": f"{lat},{lng}", "key": _cfg().serverApiKey, "language": language, "result_type": "street_address|premise|point_of_interest|route|sublocality|neighborhood"}
    if descriptors:
        params["extra_computations"] = "ADDRESS_DESCRIPTORS"
    try:
        r = _send("geocode", "GET", GEOCODE, params=params)
        d = r.json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") == "ZERO_RESULTS":
        try:
            d = _send("geocode", "GET", GEOCODE, params={k: v for k, v in params.items() if k != "result_type"}).json()
        except (httpx.HTTPError, ValueError) as e:
            raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") not in ("OK", "ZERO_RESULTS"):
        logger.warning("reverse geocode %s: %s", d.get("status"), d.get("error_message"))
        raise ApiError.upstream("Google Geocoding", explain("geocode", status=d.get("status"), message=d.get("error_message", "")))
    results = d.get("results") or []
    best = results[0] if results else {}
    area = _area(best.get("address_components", []))
    label = best.get("formatted_address", "")
    if label:
        parts = [p.strip() for p in label.split(",")]
        label = ", ".join(p for p in parts[:2] if p and not p.isdigit())
    out = {"lat": lat, "lng": lng, "address": label or (d.get("plus_code") or {}).get("compound_code", "Dropped pin"), "area": area, "plusCode": (d.get("plus_code") or {}).get("global_code", ""), "placeId": best.get("place_id", "")}
    out.update(address_descriptor(d.get("address_descriptor"), language))
    return out


# Address descriptors (Geocoding `extra_computations=ADDRESS_DESCRIPTORS`): how a landmark relates to the point.
_RELATION = {
    "en": {"NEAR": "Near {x}", "WITHIN": "Inside {x}", "BESIDE": "Next to {x}", "ACROSS_THE_ROAD": "Across the road from {x}", "DOWN_THE_ROAD": "Down the road from {x}", "AROUND_THE_CORNER": "Around the corner from {x}", "BEHIND": "Behind {x}"},
    "sw": {"NEAR": "Karibu na {x}", "WITHIN": "Ndani ya {x}", "BESIDE": "Kando ya {x}", "ACROSS_THE_ROAD": "Ng'ambo ya barabara kutoka {x}", "DOWN_THE_ROAD": "Mbele kidogo ya {x}", "AROUND_THE_CORNER": "Kona ya karibu na {x}", "BEHIND": "Nyuma ya {x}"},
}


def _snake(v: Any) -> Any:
    """Places API (New) returns camelCase (`displayName`, `spatialRelationship`); Geocoding returns snake_case."""
    if isinstance(v, list):
        return [_snake(x) for x in v]
    if isinstance(v, dict):
        return {re.sub(r"(?<!^)([A-Z])", r"_\1", k).lower(): _snake(x) for k, x in v.items()}
    return v


def landmark_hint(name: str, relation: str, language: str) -> str:
    phrases = _RELATION.get(language, _RELATION["en"])
    return phrases.get(relation, phrases["NEAR"]).format(x=name)


def address_descriptor(desc: dict | None, language: str) -> dict[str, Any]:
    """Landmarks (≤5) and areas (≤3) around a point, plus one ready-made hint for the landmark note. Empty in
    sparse areas and outside Google's coverage; callers treat every field as optional."""
    desc = _snake(desc or {})
    landmarks = [
        {"placeId": lm.get("place_id", ""), "name": (lm.get("display_name") or {}).get("text", ""), "relation": lm.get("spatial_relationship") or "NEAR",
         "distanceMeters": round(lm["straight_line_distance_meters"]) if lm.get("straight_line_distance_meters") is not None else None,
         "travelMeters": round(lm["travel_distance_meters"]) if lm.get("travel_distance_meters") is not None else None, "types": (lm.get("types") or [])[:3]}
        for lm in desc.get("landmarks") or []
        if (lm.get("display_name") or {}).get("text")
    ][:5]
    areas = [{"placeId": a.get("place_id", ""), "name": (a.get("display_name") or {}).get("text", ""), "containment": a.get("containment") or "NEAR"} for a in desc.get("areas") or [] if (a.get("display_name") or {}).get("text")][:3]
    hint = landmark_hint(landmarks[0]["name"], landmarks[0]["relation"], language) if landmarks else None
    return {"landmarks": landmarks, "areas": areas, "landmarkHint": hint}


def is_plus_code(text: str) -> bool:
    return bool(PLUS_CODE_RE.match(text.strip()))


def geocode_text(text: str, *, lat: float | None = None, lng: float | None = None, language: str = "en") -> dict[str, Any] | None:
    """Plus Codes ('6R2V+X5 Dar es Salaam') and free-text landmarks."""
    _require()
    params = {"address": text.strip(), "key": _cfg().serverApiKey, "language": language, "region": _cfg().regionCode}
    if lat is not None and lng is not None:
        params["bounds"] = f"{lat - 0.2},{lng - 0.2}|{lat + 0.2},{lng + 0.2}"
    try:
        d = _send("geocode", "GET", GEOCODE, params=params).json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") not in ("OK", "ZERO_RESULTS"):
        raise ApiError.upstream("Google Geocoding", explain("geocode", status=d.get("status"), message=d.get("error_message", "")))
    res = (d.get("results") or [None])[0]
    if not res:
        return None
    loc = res["geometry"]["location"]
    return {"placeId": res.get("place_id", ""), "name": text.strip(), "address": res.get("formatted_address", ""), "lat": loc["lat"], "lng": loc["lng"], "area": _area(res.get("address_components", [])), "plusCode": (res.get("plus_code") or {}).get("global_code", "")}


# Field masks per use (Maps §4): explicit and minimal, never `*`.
_ROUTE_BASE = ["routes.duration", "routes.distanceMeters", "routes.polyline.encodedPolyline"]
_ROUTE_TRAFFIC = ["routes.staticDuration", "routes.legs.travelAdvisory.speedReadingIntervals"]
_ROUTE_STEPS = [
    "routes.legs.steps.navigationInstruction.maneuver", "routes.legs.steps.navigationInstruction.instructions", "routes.legs.steps.distanceMeters",
    "routes.legs.steps.staticDuration", "routes.legs.steps.startLocation", "routes.routeLabels",
]
ROUTE_PURPOSES = ("eta", "tracking", "rider")
TRAFFIC_MODES = ("DRIVE", "TWO_WHEELER")


def route_fields(purpose: str) -> str:
    """`eta`: duration, distance and polyline (checkout quotes). `tracking`: + traffic on the polyline (customer
    tracking, Live Operations). `rider`: + turn-by-turn steps and up to two alternatives (the rider app)."""
    f = list(_ROUTE_BASE)
    if purpose in ("tracking", "rider"):
        f += _ROUTE_TRAFFIC
    if purpose == "rider":
        f += _ROUTE_STEPS
    return ",".join(f)


def route_body(origin: tuple[float, float], dest: tuple[float, float], mode: str, purpose: str) -> dict[str, Any]:
    """computeRoutes request. TRAFFIC_AWARE_OPTIMAL (DRIVE / TWO_WHEELER only) for every customer-facing ETA;
    departureTime is left out, which Google takes as "now"."""
    body: dict[str, Any] = {
        "origin": {"location": {"latLng": {"latitude": origin[0], "longitude": origin[1]}}},
        "destination": {"location": {"latLng": {"latitude": dest[0], "longitude": dest[1]}}},
        "travelMode": mode, "polylineQuality": "HIGH_QUALITY" if purpose != "eta" else "OVERVIEW",
    }
    if mode in TRAFFIC_MODES:
        body["routingPreference"] = "TRAFFIC_AWARE_OPTIMAL"
        if purpose != "eta":
            body["extraComputations"] = ["TRAFFIC_ON_POLYLINE"]
    if purpose == "rider":
        body["computeAlternativeRoutes"] = True
    return body


def _secs(v: Any) -> int:
    try:
        return int(float(str(v or "0s").rstrip("s") or 0))
    except ValueError:
        return 0


def _traffic(rt: dict) -> list[dict[str, Any]]:
    """Speed reading intervals of every leg, as polyline point ranges [from, to) — NORMAL, SLOW or TRAFFIC_JAM. Our
    routes have one leg, so the indices are those of the route's polyline."""
    out = []
    for leg in rt.get("legs") or []:
        for iv in (leg.get("travelAdvisory") or {}).get("speedReadingIntervals") or []:
            a, b = int(iv.get("startPolylinePointIndex", 0)), int(iv.get("endPolylinePointIndex", 0))
            if b > a:
                out.append({"from": a, "to": b, "speed": iv.get("speed") or "NORMAL"})
    return out


def _steps(rt: dict) -> list[dict[str, Any]]:
    out = []
    for leg in rt.get("legs") or []:
        for st in leg.get("steps") or []:
            ni = st.get("navigationInstruction") or {}
            loc = _latlng((st.get("startLocation") or {}).get("latLng"))
            out.append({"instruction": ni.get("instructions", ""), "maneuver": ni.get("maneuver") or "STRAIGHT", "distanceMeters": int(st.get("distanceMeters") or 0),
                        "durationSeconds": _secs(st.get("staticDuration")), "location": loc})
    return out


def parse_route(rt: dict, mode: str, purpose: str) -> dict[str, Any]:
    out: dict[str, Any] = {
        "distanceMeters": int(rt.get("distanceMeters", 0)), "durationSeconds": _secs(rt.get("duration")), "polyline": (rt.get("polyline") or {}).get("encodedPolyline", ""),
        "source": "routes", "mode": mode,
    }
    if purpose != "eta":
        static = _secs(rt.get("staticDuration"))
        out["traffic"] = _traffic(rt)
        out["delaySeconds"] = max(0, out["durationSeconds"] - static) if static else 0
    if purpose == "rider":
        out["steps"] = _steps(rt)
    return out


def route(origin: tuple[float, float], dest: tuple[float, float], *, mode: str | None = None, cache: bool = True, purpose: str = "eta") -> dict[str, Any]:
    """Distance, duration and polyline (+ traffic, steps and alternatives by `purpose`, see route_fields). Cached per
    ~100 m grid cell for `routeCacheSeconds`. TWO_WHEELER falls back to DRIVE where Google doesn't offer it."""
    cfg = _cfg()
    mode = mode or cfg.routesTravelMode
    grid = lambda p: f"{round(p[0], 3)},{round(p[1], 3)}"  # noqa: E731
    key = "sw:maps:route2:" + hashlib.sha1(f"{grid(origin)}>{grid(dest)}:{mode}:{purpose}".encode(), usedforsecurity=False).hexdigest()
    if cache:
        hit = _cache_get(key)
        if hit:
            return hit
    straight = haversine_m(origin, dest)
    fallback: dict[str, Any] = {"distanceMeters": int(straight * DETOUR_FACTOR), "durationSeconds": int(straight * DETOUR_FACTOR / 6.5), "polyline": "", "source": "estimate"}
    if purpose != "eta":
        fallback |= {"traffic": [], "delaySeconds": 0}
    if purpose == "rider":
        fallback |= {"steps": [], "alternatives": []}
    if not configured():
        return fallback
    for m in ([mode, "DRIVE"] if mode != "DRIVE" else ["DRIVE"]):
        try:
            r = _send("routes", "POST", ROUTES, json=route_body(origin, dest, m, purpose), headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": route_fields(purpose)})
            d = _json(r)
            if r.is_success and d.get("routes"):
                routes = d["routes"]
                out = parse_route(routes[0], m, purpose)
                if purpose == "rider":
                    out["alternatives"] = [{k: v for k, v in parse_route(a, m, "tracking").items() if k in ("polyline", "durationSeconds", "distanceMeters", "traffic")} for a in routes[1:3]]
                _cache_set(key, out, cfg.routeCacheSeconds)
                return out
            if not r.is_success:
                st, msg, reason = _rpc_error(r, d)
                logger.warning("routes %s: %s", m, explain("routes", status=st, message=msg, reason=reason))
        except (httpx.HTTPError, ValueError) as e:
            logger.warning("routes error: %s", e)
    return fallback


def route_matrix(origins: list[tuple[float, float]], destinations: list[tuple[float, float]], *, mode: str | None = None) -> list[dict[str, Any]]:
    """computeRouteMatrix: traffic-aware duration and distance for every origin × destination. Elements are
    {o, d, durationSeconds, distanceMeters, ok}; a pair Google can't route (or the whole call failing) comes back
    ok=False with a straight-line estimate, so callers keep working. Each element is cached for `routeCacheSeconds`
    per ~100 m cell. TRAFFIC_AWARE_OPTIMAL allows ≤ 100 elements; bigger matrices use TRAFFIC_AWARE (≤ 625)."""
    cfg = _cfg()
    mode = mode or cfg.routesTravelMode
    if mode not in TRAFFIC_MODES and mode not in ("WALK", "BICYCLE"):
        mode = "DRIVE"
    cell = lambda p: f"{round(p[0], 3)},{round(p[1], 3)}"  # noqa: E731
    out: dict[tuple[int, int], dict[str, Any]] = {}
    todo: list[tuple[int, int]] = []
    for i, o in enumerate(origins):
        for j, de in enumerate(destinations):
            hit = _cache_get(f"sw:maps:mx:{cell(o)}>{cell(de)}:{mode}")
            if hit:
                out[(i, j)] = {"o": i, "d": j, **hit}
            else:
                todo.append((i, j))
    if todo and configured():
        oi = sorted({i for i, _ in todo})
        di = sorted({j for _, j in todo})
        if len(oi) * len(di) <= 625:
            pref = "TRAFFIC_AWARE_OPTIMAL" if len(oi) * len(di) <= 100 else "TRAFFIC_AWARE"
            body: dict[str, Any] = {
                "origins": [{"waypoint": {"location": {"latLng": {"latitude": origins[i][0], "longitude": origins[i][1]}}}} for i in oi],
                "destinations": [{"waypoint": {"location": {"latLng": {"latitude": destinations[j][0], "longitude": destinations[j][1]}}}} for j in di],
                "travelMode": mode,
            }
            if mode in TRAFFIC_MODES:
                body["routingPreference"] = pref
            try:
                r = _send("matrix", "POST", ROUTE_MATRIX, json=body, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": "originIndex,destinationIndex,status,condition,distanceMeters,duration"})
                rows = r.json() if r.content else []
                if not r.is_success:
                    st, msg, reason = _rpc_error(r, rows if isinstance(rows, dict) else {})
                    logger.warning("route matrix: %s", explain("routes", status=st, message=msg, reason=reason))
                    rows = []
                for el in rows if isinstance(rows, list) else []:
                    i, j = oi[int(el.get("originIndex", 0))], di[int(el.get("destinationIndex", 0))]
                    if (el.get("status") or {}).get("code", 0) or el.get("condition") != "ROUTE_EXISTS":
                        continue
                    v = {"durationSeconds": _secs(el.get("duration")), "distanceMeters": int(el.get("distanceMeters") or 0), "ok": True, "source": "routes"}
                    out[(i, j)] = {"o": i, "d": j, **v}
                    _cache_set(f"sw:maps:mx:{cell(origins[i])}>{cell(destinations[j])}:{mode}", v, cfg.routeCacheSeconds)
            except (httpx.HTTPError, ValueError) as e:
                logger.warning("route matrix error: %s", e)
    for i, o in enumerate(origins):
        for j, de in enumerate(destinations):
            if (i, j) not in out:
                straight = haversine_m(o, de) * DETOUR_FACTOR
                out[(i, j)] = {"o": i, "d": j, "durationSeconds": int(straight / 6.5), "distanceMeters": int(straight), "ok": False, "source": "estimate"}
    return [out[(i, j)] for i in range(len(origins)) for j in range(len(destinations))]


# ------------------------------------------------------------------ Roads API


def _roads_get(path: str, params: dict[str, Any]) -> dict:
    try:
        r = _send("roads", "GET", f"{ROADS}/{path}", params={**params, "key": _cfg().serverApiKey})
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Roads", explain("roads", status="NETWORK")) from e
    d = _json(r)
    if not r.is_success:
        st, msg, reason = _rpc_error(r, d)
        logger.warning("roads %s %s: %s", path, st, msg)
        raise ApiError.upstream("Google Roads", explain("roads", status=st, message=msg, reason=reason))
    return d


def snap_to_roads(points: list[tuple[float, float]], *, interpolate: bool = True) -> list[tuple[float, float]]:
    """Snap a recorded trip to the roads it most likely followed (≤ 100 points per call, so longer trips go in
    windows overlapping by one point). Interpolated points fill bends; the result is for replays and distance."""
    _require()
    if len(points) < 2:
        return list(points)
    out: list[tuple[float, float]] = []
    i = 0
    while i < len(points) - 1:
        chunk = points[i:i + 100]
        d = _roads_get("snapToRoads", {"path": "|".join(f"{a:.6f},{b:.6f}" for a, b in chunk), "interpolate": str(interpolate).lower()})
        snapped = [(p["location"]["latitude"], p["location"]["longitude"]) for p in d.get("snappedPoints") or [] if p.get("location")]
        if out and snapped and snapped[0] == out[-1]:
            snapped = snapped[1:]
        out += snapped
        i += 99
    return out or list(points)


def nearest_road(lat: float, lng: float) -> dict[str, Any] | None:
    """Nearest Roads: the closest point on a road to (lat, lng), with its distance; None when there's none."""
    _require()
    d = _roads_get("nearestRoads", {"points": f"{lat:.6f},{lng:.6f}"})
    p = next((x for x in d.get("snappedPoints") or [] if x.get("location")), None)
    if p is None:
        return None
    loc = (p["location"]["latitude"], p["location"]["longitude"])
    return {"lat": loc[0], "lng": loc[1], "distanceMeters": round(haversine_m((lat, lng), loc)), "placeId": p.get("placeId", "")}


def path_length_m(points: list[tuple[float, float]]) -> int:
    return int(sum(haversine_m(points[k - 1], points[k]) for k in range(1, len(points))))


# ------------------------------------------------------------------ Geolocation API (Wi-Fi / cell estimate)

_MAC_RE = re.compile(r"^[0-9a-f]{2}(:[0-9a-f]{2}){5}$")


def clean_wifi(aps: list[dict] | None) -> list[dict[str, Any]]:
    """Access points the Geolocation API can use: valid, universally administered MACs (the locally administered
    bit set means a randomised / phone-hotspot MAC), never Google's ignored 00:00:5E range, one entry per MAC,
    strongest first, at most 20."""
    seen: dict[str, dict[str, Any]] = {}
    for ap in aps or []:
        if not isinstance(ap, dict):
            continue
        mac = str(ap.get("macAddress") or "").strip().lower().replace("-", ":")
        if not _MAC_RE.match(mac) or mac.startswith("00:00:5e") or mac == "ff:ff:ff:ff:ff:ff" or int(mac[1], 16) & 0x2:
            continue
        item: dict[str, Any] = {"macAddress": mac}
        for k in ("signalStrength", "channel", "age"):
            if isinstance(ap.get(k), (int, float)):
                item[k] = int(ap[k])
        if mac not in seen or item.get("signalStrength", -200) > seen[mac].get("signalStrength", -200):
            seen[mac] = item
    return sorted(seen.values(), key=lambda a: -a.get("signalStrength", -200))[:20]


def clean_cells(cells: list[dict] | None) -> list[dict[str, Any]]:
    keep = ("cellId", "newRadioCellId", "locationAreaCode", "mobileCountryCode", "mobileNetworkCode", "age", "signalStrength", "timingAdvance")
    out = []
    for c in cells or []:
        if isinstance(c, dict) and (isinstance(c.get("cellId"), int) or isinstance(c.get("newRadioCellId"), int)):
            out.append({k: int(c[k]) for k in keep if isinstance(c.get(k), (int, float))})
    return out[:10]


def geolocate(wifi: list[dict] | None, cells: list[dict] | None = None, *, radio_type: str | None = None, mcc: int | None = None, mnc: int | None = None) -> dict[str, Any] | None:
    """Approximate position from nearby Wi-Fi access points / cell towers, for phones with weak GPS indoors.
    `considerIp` is off: the server's own IP says nothing about the phone. None when Google finds nothing.
    Never cached and never logged: access point MACs are personal data."""
    _require()
    aps, towers = clean_wifi(wifi), clean_cells(cells)
    if len(aps) < 2 and not towers:
        return None  # Google needs two or more distinct access points (or a cell tower)
    body: dict[str, Any] = {"considerIp": False}
    if len(aps) >= 2:
        body["wifiAccessPoints"] = aps
    if towers:
        body["cellTowers"] = towers
        if radio_type in ("gsm", "cdma", "wcdma", "lte", "nr"):
            body["radioType"] = radio_type
        if mcc is not None:
            body["homeMobileCountryCode"] = int(mcc)
        if mnc is not None:
            body["homeMobileNetworkCode"] = int(mnc)
    try:
        r = _send("geolocation", "POST", GEOLOCATE, params={"key": _cfg().serverApiKey}, json=body)
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Geolocation", explain("geolocation", status="NETWORK")) from e
    d = _json(r)
    if r.is_success and d.get("location"):
        return {"lat": d["location"]["lat"], "lng": d["location"]["lng"], "accuracy": float(d.get("accuracy") or 0), "source": "geolocation"}
    err = d.get("error") or {}
    reason = next((x.get("reason", "") for x in err.get("errors") or [] if isinstance(x, dict)), "")
    if reason == "notFound" or r.status_code == 404:
        return None
    rpc = {"keyInvalid": "API_KEY_INVALID", "dailyLimitExceeded": "RATE_LIMIT_EXCEEDED", "userRateLimitExceeded": "RATE_LIMIT_EXCEEDED"}.get(reason, "")
    logger.warning("geolocate %s: %s", r.status_code, reason or err.get("message"))
    raise ApiError.upstream("Google Geolocation", explain("geolocation", status=r.status_code, message=err.get("message", ""), reason=rpc))


# ------------------------------------------------------------------ Street View Static API


def sign_url(path_and_query: str, secret: str) -> str:
    """Google's URL signing for the static APIs: HMAC-SHA1 over path + query with the url-safe base64 secret."""
    import base64
    import hmac

    key = base64.urlsafe_b64decode(secret + "=" * (-len(secret) % 4))
    sig = base64.urlsafe_b64encode(hmac.new(key, path_and_query.encode(), hashlib.sha1).digest()).decode()
    return f"{path_and_query}&signature={sig}"


def _static_get(path: str, params: dict[str, Any] | list[tuple[str, Any]], *, base_url: str = STREETVIEW) -> httpx.Response:
    from urllib.parse import urlencode, urlparse

    cfg = _cfg()
    base = urlparse(base_url)
    pairs = list(params.items()) if isinstance(params, dict) else list(params)
    qs = urlencode([*pairs, ("key", cfg.serverApiKey)])
    pq = f"{base.path}{path}?{qs}"
    if cfg.urlSigningSecret:
        pq = sign_url(pq, cfg.urlSigningSecret)
    return _send("staticmap" if base_url == STATICMAP else "streetview", "GET", f"{base.scheme}://{base.netloc}{pq}")


def bearing_deg(a: tuple[float, float], b: tuple[float, float]) -> float:
    lat1, lat2 = math.radians(a[0]), math.radians(b[0])
    dl = math.radians(b[1] - a[1])
    y = math.sin(dl) * math.cos(lat2)
    x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dl)
    return (math.degrees(math.atan2(y, x)) + 360) % 360


def streetview_metadata(lat: float, lng: float, *, radius: int = 50) -> dict[str, Any]:
    """Is there outdoor Street View imagery within `radius` m of the pin? Metadata requests are free. The camera
    heading points from the panorama to the pin, so the thumbnail shows the place, not the road. Not cached
    (Google Maps content; metadata requests are free)."""
    _require()
    try:
        r = _static_get("/metadata", {"location": f"{lat},{lng}", "radius": radius, "source": "outdoor"})
        d = r.json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Street View", explain("streetview", status="NETWORK")) from e
    st = d.get("status")
    if st in ("ZERO_RESULTS", "NOT_FOUND"):
        out: dict[str, Any] = {"available": False}
    elif st == "OK":
        loc = d.get("location") or {}
        plat, plng = loc.get("lat", lat), loc.get("lng", lng)
        out = {"available": True, "panoId": d.get("pano_id", ""), "lat": plat, "lng": plng, "date": d.get("date"), "copyright": d.get("copyright", ""),
               "heading": round(bearing_deg((plat, plng), (lat, lng))), "distanceMeters": round(haversine_m((plat, plng), (lat, lng)))}
    else:
        logger.warning("streetview metadata %s: %s", st, d.get("error_message"))
        raise ApiError.upstream("Google Street View", explain("streetview", status=st, message=d.get("error_message", "")))
    return out


def streetview_image(pano_id: str, *, heading: int, width: int = 640, height: int = 400, fov: int = 80) -> tuple[bytes, str] | None:
    """The thumbnail bytes for our image proxy (keys and signatures never reach the apps). None when Google has no
    image (`return_error_code=true` makes that a 404 instead of a grey placeholder)."""
    _require()
    try:
        r = _static_get("", {"pano": pano_id, "size": f"{min(width, 640)}x{min(height, 640)}", "heading": heading % 360, "fov": fov, "pitch": 0, "return_error_code": "true", "source": "outdoor"})
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Street View", explain("streetview", status="NETWORK")) from e
    if r.status_code == 404:
        return None
    if not r.is_success:
        raise ApiError.upstream("Google Street View", explain("streetview", status=r.status_code, message=r.text[:200]))
    return r.content, r.headers.get("content-type", "image/jpeg")


# ------------------------------------------------------------------ Maps Static API (Maps §6)

# Our pins, as colours for the default markers when the icons can't be fetched by Google (no public HTTPS URL).
STATIC_PIN_COLOR = {"store": "0xB8955A", "client": "0x000000", "rider": "0x1E6BFF"}
STATIC_ROUTE_COLOR = {False: "0x0B0B0CE6", True: "0xF5F2ECE6"}


def static_style_params(style: list[dict[str, Any]]) -> list[str]:
    """Our JSON map style → Static API `style=` values (feature:…|element:…|color:0x…), used when no Static map ID
    is configured, so a static map still has the minimal silver / dark brand look."""
    out = []
    for rule in style or []:
        parts = []
        if rule.get("featureType"):
            parts.append(f"feature:{rule['featureType']}")
        if rule.get("elementType"):
            parts.append(f"element:{rule['elementType']}")
        for st in rule.get("stylers") or []:
            for k, v in st.items():
                if isinstance(v, str) and v.startswith("#"):
                    v = "0x" + v[1:]
                parts.append(f"{k}:{str(v).lower() if isinstance(v, bool) else v}")
        if len(parts) > (1 if rule.get("featureType") or rule.get("elementType") else 0):
            out.append("|".join(parts))
    return out


def static_pin_icon(kind: str, *, dark: bool = False) -> str | None:
    """Public HTTPS URL of our pin PNG (core/static/maps), or None when Google couldn't fetch it (local dev)."""
    from django.conf import settings as dj

    base = (getattr(dj, "PUBLIC_API_URL", "") or "").rstrip("/")
    return f"{base}/static/maps/pin-{kind}.png" if base.startswith("https://") else None


def static_map_params(spec: dict[str, Any]) -> list[tuple[str, Any]]:
    """The Static API query for a delivery map: our pins (custom icons, ≤ 5 distinct per request), the route as an
    encoded polyline, brand styling (Static map ID with light/dark, or our JSON style), scale 2 for sharp phones."""
    cfg = _cfg()
    dark = bool(spec.get("dark"))
    w, h = min(int(spec.get("w", 600)), 640), min(int(spec.get("h", 300)), 640)
    q: list[tuple[str, Any]] = [("size", f"{w}x{h}"), ("scale", 2), ("format", "png"), ("language", cfg.language), ("region", cfg.regionCode)]
    if cfg.mapIdStatic:
        q += [("map_id", cfg.mapIdStatic), ("colorscheme", "dark" if dark else "light")]
    else:
        q += [("style", s) for s in static_style_params(cfg.mapStyleDark if dark else cfg.mapStyleLight)]
    if spec.get("route"):
        q.append(("path", f"color:{STATIC_ROUTE_COLOR[dark]}|weight:5|enc:{spec['route']}"))
    for m in spec.get("markers") or []:
        icon = static_pin_icon(m["kind"], dark=dark)
        style = f"anchor:center|icon:{icon}" if icon else f"color:{STATIC_PIN_COLOR[m['kind']]}|size:mid"
        q.append(("markers", f"{style}|{m['lat']:.6f},{m['lng']:.6f}"))
    if not spec.get("markers") and not spec.get("route"):
        q += [("center", f"{spec.get('lat', -6.7924)},{spec.get('lng', 39.2083)}"), ("zoom", 14)]
    return q


def static_map(spec: dict[str, Any]) -> tuple[bytes, str]:
    """PNG bytes for our signed static-map proxy (the key and signature never leave the server). Not stored: every
    fetch of our link is one Static API request (Google Maps content may not be cached beyond the HTTP response)."""
    _require()
    try:
        r = _static_get("", static_map_params(spec), base_url=STATICMAP)
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Maps Static", explain("staticmap", status="NETWORK")) from e
    if not r.is_success or not r.headers.get("content-type", "").startswith("image/"):
        logger.warning("staticmap %s: %s", r.status_code, r.text[:200])
        raise ApiError.upstream("Google Maps Static", explain("staticmap", status=r.status_code, message=r.text[:200]))
    return r.content, r.headers.get("content-type", "image/png")


# ------------------------------------------------------------------ offline fallback (no Maps key / Google down)

_OLC = "23456789CFGHJMPQRVWX"


def plus_code(lat: float, lng: float, length: int = 10) -> str:
    """Open Location Code (Plus Code), computed locally — e.g. -6.7712, 39.2399 → '6GFP6672+GW'.
    Riders can paste it straight into Google Maps, so a pin is never just "somewhere"."""
    lat = min(max(lat, -90.0), 90.0 - 1e-10) + 90.0
    lng = ((lng + 180.0) % 360.0)
    code = ""
    res = 20.0
    for _ in range(length // 2):
        d_lat, d_lng = int(lat // res), int(lng // res)
        lat -= d_lat * res
        lng -= d_lng * res
        code += _OLC[d_lat] + _OLC[d_lng]
        res /= 20.0
        if len(code) == 8:
            code += "+"
    return code


def short_plus_code(lat: float, lng: float) -> str:
    """The locally useful form: drop the 4-char area prefix ('6672+GW')."""
    return plus_code(lat, lng)[4:]


def offline_place(lat: float, lng: float) -> dict[str, Any]:
    """Best label we can give without Google: the delivery zone (or nearest store's neighbourhood) + Plus Code."""
    from django.contrib.gis.db.models.functions import Distance
    from django.contrib.gis.geos import Point

    pt = Point(lng, lat, srid=4326)
    area = ""
    try:
        from delivery.models import DeliveryZone
        from inventory.models import Store

        z = DeliveryZone.objects.filter(is_active=True, polygon__covers=pt).order_by("-priority").first()
        if z:
            area = z.name
        else:
            s = Store.objects.filter(is_active=True).annotate(d=Distance("location", pt)).order_by("d").first()
            if s and s.d.m < 1500:
                area = f"Near {s.area or s.name}"
    except Exception:  # noqa: BLE001 — a label must never break checkout
        logger.exception("offline place lookup failed")
    code = short_plus_code(lat, lng)
    return {"lat": lat, "lng": lng, "address": f"{area}, {code}" if area else code, "area": area.removeprefix("Near "), "plusCode": plus_code(lat, lng), "placeId": ""}
