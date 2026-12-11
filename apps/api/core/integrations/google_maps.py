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
import re
from typing import Any

import httpx

from core import settings_service
from core.exceptions import ApiError

logger = logging.getLogger("smartwear.maps")
PLACES = "https://places.googleapis.com/v1"
GEOCODE = "https://maps.googleapis.com/maps/api/geocode/json"
ROUTES = "https://routes.googleapis.com/directions/v2:computeRoutes"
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
API_NAMES = {"geocode": "Geocoding API", "places": "Places API (New)", "routes": "Routes API"}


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
        r = httpx.post(f"{PLACES}/places:autocomplete", json=body, timeout=6, headers={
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


def place_details(place_id: str, *, session_token: str | None, language: str = "en") -> dict[str, Any]:
    _require()
    cfg = _cfg()
    key = f"sw:maps:place:{place_id}:{language}"
    hit = _cache_get(key)
    if hit:
        return hit
    params = {"languageCode": language}
    if session_token:
        params["sessionToken"] = session_token
    try:
        r = httpx.get(f"{PLACES}/places/{place_id}", params=params, timeout=6, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": "id,displayName,formattedAddress,shortFormattedAddress,location,plusCode,addressComponents"})
    except httpx.HTTPError as e:
        raise ApiError.upstream("Google Places", explain("places", status="NETWORK")) from e
    d = _json(r)
    if not r.is_success:
        st, msg, reason = _rpc_error(r, d)
        logger.warning("place details %s: %s", st, msg)
        raise ApiError.upstream("Google Places", explain("places", status=st, message=msg, reason=reason))
    loc = d.get("location") or {}
    out = {
        "placeId": d.get("id", place_id), "name": (d.get("displayName") or {}).get("text", ""), "address": d.get("shortFormattedAddress") or d.get("formattedAddress", ""),
        "lat": loc.get("latitude"), "lng": loc.get("longitude"), "plusCode": (d.get("plusCode") or {}).get("globalCode", ""), "area": _area(d.get("addressComponents") or [], new_api=True),
    }
    _cache_set(key, out, 86400 * 7)
    return out


def _area(components: list[dict], new_api: bool = False) -> str:
    for want in ("sublocality_level_1", "sublocality", "neighborhood", "locality", "administrative_area_level_2"):
        for c in components:
            if want in c.get("types", []):
                return c.get("shortText" if new_api else "short_name") or c.get("longText" if new_api else "long_name", "")
    return ""


def reverse_geocode(lat: float, lng: float, language: str = "en") -> dict[str, Any]:
    """Readable label for a dropped pin. Cached on a ~11m grid."""
    _require()
    key = f"sw:maps:rev:{round(lat, 4)}:{round(lng, 4)}:{language}"
    hit = _cache_get(key)
    if hit:
        return hit
    try:
        r = httpx.get(GEOCODE, params={"latlng": f"{lat},{lng}", "key": _cfg().serverApiKey, "language": language, "result_type": "street_address|premise|point_of_interest|route|sublocality|neighborhood"}, timeout=6)
        d = r.json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") == "ZERO_RESULTS":
        try:
            d = httpx.get(GEOCODE, params={"latlng": f"{lat},{lng}", "key": _cfg().serverApiKey, "language": language}, timeout=6).json()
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
    _cache_set(key, out, 86400 * 30)
    return out


def is_plus_code(text: str) -> bool:
    return bool(PLUS_CODE_RE.match(text.strip()))


def geocode_text(text: str, *, lat: float | None = None, lng: float | None = None, language: str = "en") -> dict[str, Any] | None:
    """Plus Codes ('6R2V+X5 Dar es Salaam') and free-text landmarks."""
    _require()
    params = {"address": text.strip(), "key": _cfg().serverApiKey, "language": language, "region": _cfg().regionCode}
    if lat is not None and lng is not None:
        params["bounds"] = f"{lat - 0.2},{lng - 0.2}|{lat + 0.2},{lng + 0.2}"
    try:
        d = httpx.get(GEOCODE, params=params, timeout=6).json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") not in ("OK", "ZERO_RESULTS"):
        raise ApiError.upstream("Google Geocoding", explain("geocode", status=d.get("status"), message=d.get("error_message", "")))
    res = (d.get("results") or [None])[0]
    if not res:
        return None
    loc = res["geometry"]["location"]
    return {"placeId": res.get("place_id", ""), "name": text.strip(), "address": res.get("formatted_address", ""), "lat": loc["lat"], "lng": loc["lng"], "area": _area(res.get("address_components", [])), "plusCode": (res.get("plus_code") or {}).get("global_code", "")}


def route(origin: tuple[float, float], dest: tuple[float, float], *, mode: str | None = None, cache: bool = True) -> dict[str, Any]:
    """Distance, duration and polyline. Cached per ~100m grid cell for `routeCacheSeconds`."""
    cfg = _cfg()
    mode = mode or cfg.routesTravelMode
    grid = lambda p: f"{round(p[0], 3)},{round(p[1], 3)}"  # noqa: E731
    key = "sw:maps:route:" + hashlib.sha1(f"{grid(origin)}>{grid(dest)}:{mode}".encode(), usedforsecurity=False).hexdigest()
    if cache:
        hit = _cache_get(key)
        if hit:
            return hit
    straight = haversine_m(origin, dest)
    fallback = {"distanceMeters": int(straight * DETOUR_FACTOR), "durationSeconds": int(straight * DETOUR_FACTOR / 6.5), "polyline": "", "source": "estimate"}
    if not configured():
        return fallback
    for m in ([mode, "DRIVE"] if mode != "DRIVE" else ["DRIVE"]):
        try:
            r = httpx.post(ROUTES, timeout=6, json={
                "origin": {"location": {"latLng": {"latitude": origin[0], "longitude": origin[1]}}},
                "destination": {"location": {"latLng": {"latitude": dest[0], "longitude": dest[1]}}},
                "travelMode": m, **({"routingPreference": "TRAFFIC_AWARE"} if m in ("DRIVE", "TWO_WHEELER") else {}),
            }, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline"})
            d = _json(r)
            if r.is_success and d.get("routes"):
                rt = d["routes"][0]
                out = {"distanceMeters": int(rt.get("distanceMeters", 0)), "durationSeconds": int(str(rt.get("duration", "0s")).rstrip("s") or 0), "polyline": (rt.get("polyline") or {}).get("encodedPolyline", ""), "source": "routes", "mode": m}
                _cache_set(key, out, cfg.routeCacheSeconds)
                return out
            if not r.is_success:
                st, msg, reason = _rpc_error(r, d)
                logger.warning("routes %s: %s", m, explain("routes", status=st, message=msg, reason=reason))
        except (httpx.HTTPError, ValueError) as e:
            logger.warning("routes error: %s", e)
    return fallback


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
