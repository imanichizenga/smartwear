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
GEOLOCATE = "https://www.googleapis.com/geolocation/v1/geolocate"
STREETVIEW = "https://maps.googleapis.com/maps/api/streetview"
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
API_NAMES = {"geocode": "Geocoding API", "places": "Places API (New)", "routes": "Routes API", "geolocation": "Geolocation API", "streetview": "Street View Static API"}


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
        r = httpx.get(f"{PLACES}/places/{place_id}", params=params, timeout=6, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": DETAILS_FIELDS})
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
        r = httpx.post(f"{PLACES}/{path}", json=body, timeout=6, headers={"X-Goog-Api-Key": cfg.serverApiKey, "X-Goog-FieldMask": fields})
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
        r = httpx.get(f"{PLACES}/{name}/media", params={"maxWidthPx": max(1, min(max_px, 1600)), "key": _cfg().serverApiKey}, timeout=8, follow_redirects=True)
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
        r = httpx.get(GEOCODE, params=params, timeout=6)
        d = r.json()
    except (httpx.HTTPError, ValueError) as e:
        raise ApiError.upstream("Google Geocoding", explain("geocode", status="NETWORK")) from e
    if d.get("status") == "ZERO_RESULTS":
        try:
            d = httpx.get(GEOCODE, params={k: v for k, v in params.items() if k != "result_type"}, timeout=6).json()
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
        r = httpx.post(GEOLOCATE, params={"key": _cfg().serverApiKey}, json=body, timeout=6)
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


def _static_get(path: str, params: dict[str, Any]) -> httpx.Response:
    from urllib.parse import urlencode, urlparse

    cfg = _cfg()
    base = urlparse(STREETVIEW)
    qs = urlencode({**params, "key": cfg.serverApiKey})
    pq = f"{base.path}{path}?{qs}"
    if cfg.urlSigningSecret:
        pq = sign_url(pq, cfg.urlSigningSecret)
    return httpx.get(f"{base.scheme}://{base.netloc}{pq}", timeout=6)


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
