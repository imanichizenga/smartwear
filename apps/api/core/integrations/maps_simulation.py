"""
maps.provider = "simulation" — the same functions and return shapes as `google_maps.py`, with no network and no key.

* Places: a bundled gazetteer of real Dar es Salaam places (`core/fixtures/dar_places.json`), fuzzy prefix
  search biased by distance from the caller.
* Reverse geocode: the nearest gazetteer place plus a Plus Code (via `google_maps.offline_place`).
* Routes: a believable road-like line — the straight line split into 25–40 m steps with a gentle, deterministic
  curve — as an encoded polyline; distance = 1.3 × straight line, duration from the travel-mode speed preset.

Used for development, CI and demos before real keys exist; Admin → Settings → Google Maps switches to Google.
"""
from __future__ import annotations

import difflib
import hashlib
import json
import math
import re
import unicodedata
from functools import lru_cache
from pathlib import Path
from typing import Any

from core import settings_service
from core.exceptions import ApiError

from . import polyline
from .google_maps import clean_cells, clean_wifi, haversine_m, is_plus_code, landmark_hint, offline_place, plus_code

ROUTE_FACTOR = 1.3
# City speeds (km/h) per Routes travel mode — a motorbike threads Dar traffic faster than a car.
SPEED_KMH = {"TWO_WHEELER": 28.0, "DRIVE": 22.0, "BICYCLE": 14.0, "WALK": 4.8}
_FIXTURE = Path(__file__).resolve().parent.parent / "fixtures" / "dar_places.json"
_OLC = "23456789CFGHJMPQRVWX"


def configured() -> bool:
    return True


def _norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9 ]+", " ", s).strip()


def _slug(name: str) -> str:
    return re.sub(r"\s+", "-", _norm(name))


@lru_cache(maxsize=1)
def places() -> tuple[dict[str, Any], ...]:
    raw = json.loads(_FIXTURE.read_text())["places"]
    return tuple({"id": f"sim:{_slug(n)}", "name": n, "area": a, "lat": la, "lng": ln, "norm": _norm(n), "words": _norm(n).split()} for n, a, la, ln in raw)


def _by_id(place_id: str) -> dict[str, Any] | None:
    return next((p for p in places() if p["id"] == place_id), None)


def _match_rank(q: str, p: dict[str, Any]) -> tuple[int, list[dict[str, int]]] | None:
    """0 name prefix · 1 word prefix · 2 area prefix · 3 substring · 4 fuzzy; with highlight offsets into the name."""
    name = p["norm"]
    if name.startswith(q):
        return 0, [{"start": 0, "end": len(q)}]
    idx = name.find(" " + q)
    if idx >= 0:
        return 1, [{"start": idx + 1, "end": idx + 1 + len(q)}]
    if _norm(p["area"]).startswith(q):
        return 2, []
    idx = name.find(q)
    if idx >= 0 and len(q) >= 3:
        return 3, [{"start": idx, "end": idx + len(q)}]
    if len(q) >= 4 and any(difflib.SequenceMatcher(None, q, w[: len(q) + 1]).ratio() >= 0.75 for w in p["words"]):
        return 4, []
    return None


def autocomplete(text: str, *, session_token: str, lat: float | None, lng: float | None, language: str = "en") -> list[dict[str, Any]]:
    q = _norm(text[:120])
    if len(q) < 2:
        return []
    hits = []
    for p in places():
        m = _match_rank(q, p)
        if m is None:
            continue
        d = haversine_m((lat, lng), (p["lat"], p["lng"])) if lat is not None and lng is not None else None
        # Distance bias: within the same match quality, nearer places first (1 rank ≈ 8 km).
        score = m[0] + (min(d, 40000) / 8000 if d is not None else 0)
        hits.append((score, p, m[1], d))
    hits.sort(key=lambda h: (h[0], h[1]["name"]))
    return [
        {"placeId": p["id"], "primary": p["name"], "secondary": f"{p['area']}, Dar es Salaam", "matches": matches, "distanceMeters": int(d) if d is not None else None, "types": ["point_of_interest", "simulation"]}
        for _s, p, matches, d in hits[:5]
    ]


def place_details(place_id: str, *, session_token: str | None, language: str = "en") -> dict[str, Any]:
    p = _by_id(place_id)
    if p is None:
        raise ApiError.not_found("Place")
    d = 0.0012  # ~130 m
    return {
        "placeId": p["id"], "name": p["name"], "address": f"{p['name']}, {p['area']}", "lat": p["lat"], "lng": p["lng"], "plusCode": plus_code(p["lat"], p["lng"]), "area": p["area"],
        "types": ["point_of_interest", "simulation"], "primaryType": None,
        "viewport": {"low": {"lat": p["lat"] - d, "lng": p["lng"] - d}, "high": {"lat": p["lat"] + d, "lng": p["lng"] + d}},
        "entrances": [], "photo": None, "googleMapsUri": None, **_descriptor(p["lat"], p["lng"], language),
    }


def _sim_hit(p: dict[str, Any], lat: float | None, lng: float | None) -> dict[str, Any]:
    return {
        "placeId": p["id"], "primary": p["name"], "secondary": f"{p['area']}, Dar es Salaam", "location": {"lat": p["lat"], "lng": p["lng"]},
        "types": ["point_of_interest", "simulation"], "primaryType": None, "googleMapsUri": None,
        "distanceMeters": round(haversine_m((lat, lng), (p["lat"], p["lng"]))) if lat is not None and lng is not None else None,
    }


_FILLER = {"opposite", "near", "next", "to", "behind", "the", "at", "from", "karibu", "na", "ya", "mbele", "nyuma", "ng", "ambo", "barabara", "kutoka", "station"}


def text_search(text: str, *, lat: float | None, lng: float | None, language: str = "en", limit: int = 8) -> list[dict[str, Any]]:
    """Landmark phrases: drop the filler ("opposite", "karibu na"), then every remaining word must match a place's
    name or area (prefix or fuzzy); nearer first."""
    words = [w for w in _norm(text[:160]).split() if w not in _FILLER and len(w) >= 2]
    if not words:
        return []
    hits = []
    for p in places():
        hay = p["words"] + _norm(p["area"]).split()
        if all(any(h.startswith(w) or (len(w) >= 4 and difflib.SequenceMatcher(None, w, h[: len(w) + 1]).ratio() >= 0.75) for h in hay) for w in words):
            d = haversine_m((lat, lng), (p["lat"], p["lng"])) if lat is not None and lng is not None else 0
            hits.append((d, p))
    hits.sort(key=lambda h: (h[0], h[1]["name"]))
    return [_sim_hit(p, lat, lng) for _d, p in hits[: max(1, min(limit, 20))]]


def nearby(lat: float, lng: float, *, radius: int = 150, language: str = "en", limit: int = 5) -> list[dict[str, Any]]:
    near = sorted((haversine_m((lat, lng), (p["lat"], p["lng"])), p["name"], p) for p in places())
    return [_sim_hit(p, lat, lng) for d, _n, p in near if d <= radius][: max(1, min(limit, 20))]


def place_photo(name: str, *, max_px: int = 400) -> tuple[bytes, str] | None:
    return None


def nearest(lat: float, lng: float) -> tuple[dict[str, Any], float]:
    best = min(places(), key=lambda p: haversine_m((lat, lng), (p["lat"], p["lng"])))
    return best, haversine_m((lat, lng), (best["lat"], best["lng"]))


def reverse_geocode(lat: float, lng: float, language: str = "en") -> dict[str, Any]:
    p, d = nearest(lat, lng)
    off = offline_place(lat, lng)
    if d <= 2500:
        near = "Karibu na" if language == "sw" else "Near"
        address = p["name"] if d <= 60 else f"{near} {p['name']}"
        return {"lat": lat, "lng": lng, "address": address, "area": p["area"], "plusCode": off["plusCode"], "placeId": p["id"] if d <= 60 else "", **_descriptor(lat, lng, language)}
    return {**off, "landmarks": [], "areas": [], "landmarkHint": None}


def _descriptor(lat: float, lng: float, language: str) -> dict[str, Any]:
    """Address descriptors like Google's: gazetteer places within 400 m as landmarks (nearest first, ≤5), the
    nearest place's area as the containing area."""
    if not settings_service.get("maps.google").addressDescriptors:
        return {"landmarks": [], "areas": [], "landmarkHint": None}
    near = sorted(((haversine_m((lat, lng), (p["lat"], p["lng"])), p) for p in places()), key=lambda x: x[0])
    lms = [{"placeId": p["id"], "name": p["name"], "relation": "WITHIN" if d <= 25 else ("BESIDE" if d <= 80 else "NEAR"), "distanceMeters": round(d), "travelMeters": round(d * ROUTE_FACTOR), "types": ["point_of_interest"]} for d, p in near if d <= 400][:5]
    areas = [{"placeId": f"sim:area:{_slug(near[0][1]['area'])}", "name": near[0][1]["area"], "containment": "WITHIN"}] if near and near[0][0] <= 2500 else []
    return {"landmarks": lms, "areas": areas, "landmarkHint": landmark_hint(lms[0]["name"], lms[0]["relation"], language) if lms else None}


def geolocate(wifi: list[dict] | None, cells: list[dict] | None = None, *, radio_type: str | None = None, mcc: int | None = None, mnc: int | None = None) -> dict[str, Any] | None:
    """Same contract as Google: ≥2 usable access points (or a cell) → a deterministic estimate near a gazetteer
    place, 40–120 m accuracy; otherwise None (Google's notFound)."""
    aps, towers = clean_wifi(wifi), clean_cells(cells)
    if len(aps) < 2 and not towers:
        return None
    seed = hashlib.sha256("|".join(sorted(a["macAddress"] for a in aps) + [str(t.get("cellId") or t.get("newRadioCellId")) for t in towers]).encode()).digest()
    p = places()[seed[0] % len(places())]
    dlat, dlng = (seed[1] - 128) / 128 * 0.0004, (seed[2] - 128) / 128 * 0.0004
    return {"lat": round(p["lat"] + dlat, 6), "lng": round(p["lng"] + dlng, 6), "accuracy": float(40 + seed[3] % 80 if aps else 900), "source": "geolocation"}


def streetview_metadata(lat: float, lng: float, *, radius: int = 50) -> dict[str, Any]:
    """No imagery in simulation (Street View coverage in Dar es Salaam is patchy; the UI must cope without it)."""
    return {"available": False}


def streetview_image(pano_id: str, *, heading: int, width: int = 640, height: int = 400, fov: int = 80) -> tuple[bytes, str] | None:
    return None



def _olc_decode(code: str) -> tuple[float, float, float]:
    """Full Plus Code → (lat, lng, cell size in degrees) at the cell centre."""
    digits = code.upper().replace("+", "").rstrip("0")
    lat = lng = 0.0
    res = 20.0
    for i in range(0, min(len(digits), 10), 2):
        lat += _OLC.index(digits[i]) * res
        lng += _OLC.index(digits[i + 1]) * res if i + 1 < len(digits) else 0
        last = res
        res /= 20.0
    return lat - 90 + last / 2, lng - 180 + last / 2, last


def plus_code_to_point(text: str, ref: tuple[float, float]) -> tuple[float, float] | None:
    code = text.strip().split()[0].upper()
    head = code.split("+")[0]
    try:
        if len(head) >= 8:
            lat, lng, _ = _olc_decode(code)
            return lat, lng
        # Short code (e.g. "6672+GW Dar es Salaam"): borrow the missing prefix from the reference point.
        pad = 8 - len(head)
        full = plus_code(*ref)[:pad] + code
        lat, lng, _ = _olc_decode(full)
        span = 20.0 / 20 ** (pad // 2 - 1) if pad else 0  # cell size of the last borrowed pair
        if span:
            if lat - ref[0] > span / 2:
                lat -= span
            elif ref[0] - lat > span / 2:
                lat += span
            if lng - ref[1] > span / 2:
                lng -= span
            elif ref[1] - lng > span / 2:
                lng += span
        return lat, lng
    except (ValueError, IndexError, UnboundLocalError):
        return None


def geocode_text(text: str, *, lat: float | None = None, lng: float | None = None, language: str = "en") -> dict[str, Any] | None:
    text = text.strip()
    if is_plus_code(text):
        pt = plus_code_to_point(text, (lat, lng) if lat is not None and lng is not None else (-6.7924, 39.2083))
        if pt is None:
            return None
        rev = reverse_geocode(pt[0], pt[1], language)
        return {"placeId": "", "name": text, "address": rev["address"], "lat": pt[0], "lng": pt[1], "area": rev["area"], "plusCode": plus_code(*pt)}
    hits = autocomplete(text, session_token="", lat=lat, lng=lng, language=language)
    if not hits:
        return None
    d = place_details(hits[0]["placeId"], session_token=None, language=language)
    return {**d, "name": text}


def _road_like(a: tuple[float, float], b: tuple[float, float]) -> list[tuple[float, float]]:
    """Straight line in 25–40 m steps with a gentle deterministic bow plus a faint wiggle — reads as a road."""
    dist = haversine_m(a, b)
    if dist < 1:
        return [a, b]
    seed = int(hashlib.sha1(f"{a[0]:.5f},{a[1]:.5f}>{b[0]:.5f},{b[1]:.5f}".encode(), usedforsecurity=False).hexdigest()[:8], 16)
    step = 25 + seed % 16  # 25–40 m
    n = max(2, math.ceil(dist / step))
    side = 1 if seed & 1 else -1
    bow = side * min(0.08, 120 / dist + 0.03)  # fraction of the length; gentler on long trips
    wiggle = 0.006 * (1 + (seed >> 4) % 3)
    k = 2 + (seed >> 8) % 3
    # Perpendicular in degree space, corrected for longitude shrink at this latitude.
    coslat = math.cos(math.radians((a[0] + b[0]) / 2))
    dy, dx = b[0] - a[0], (b[1] - a[1]) * coslat
    px, py = -dy, dx
    out = []
    for i in range(n + 1):
        t = i / n
        off = bow * math.sin(math.pi * t) + wiggle * math.sin(k * math.pi * t) * math.sin(math.pi * t)
        out.append((a[0] + dy * t + py * off, a[1] + (dx * t + px * off) / coslat))
    return out


def _sim_traffic(pts: list[tuple[float, float]], seed: int) -> list[dict[str, Any]]:
    """Deterministic traffic for a simulated route: NORMAL, with a SLOW stretch on routes over ~1 km and a short
    TRAFFIC_JAM inside it over ~3 km — enough to show the colouring end to end."""
    n = len(pts) - 1
    if n < 4:
        return [{"from": 0, "to": n, "speed": "NORMAL"}] if n > 0 else []
    length = sum(haversine_m(pts[k - 1], pts[k]) for k in range(1, len(pts)))
    if length < 1000:
        return [{"from": 0, "to": n, "speed": "NORMAL"}]
    a = max(1, int(n * (0.25 + (seed % 10) / 100)))
    b = min(n - 1, a + max(2, int(n * 0.25)))
    out = [{"from": 0, "to": a, "speed": "NORMAL"}]
    if length >= 3000:
        j0, j1 = a + (b - a) // 3, a + 2 * (b - a) // 3
        out += [{"from": a, "to": j0, "speed": "SLOW"}, {"from": j0, "to": j1, "speed": "TRAFFIC_JAM"}, {"from": j1, "to": b, "speed": "SLOW"}]
    else:
        out.append({"from": a, "to": b, "speed": "SLOW"})
    out.append({"from": b, "to": n, "speed": "NORMAL"})
    return [iv for iv in out if iv["to"] > iv["from"]]


_TURN = [(-150, "TURN_SHARP_LEFT"), (-60, "TURN_LEFT"), (-20, "TURN_SLIGHT_LEFT"), (20, "STRAIGHT"), (60, "TURN_SLIGHT_RIGHT"), (150, "TURN_RIGHT"), (181, "TURN_SHARP_RIGHT")]
_TURN_TEXT = {"TURN_SHARP_LEFT": "Turn sharp left", "TURN_LEFT": "Turn left", "TURN_SLIGHT_LEFT": "Slight left", "STRAIGHT": "Continue straight",
              "TURN_SLIGHT_RIGHT": "Slight right", "TURN_RIGHT": "Turn right", "TURN_SHARP_RIGHT": "Turn sharp right"}


def _sim_steps(pts: list[tuple[float, float]], speed: float) -> list[dict[str, Any]]:
    """Steps every ~quarter of the route, named by the bearing change — the same shape as Google's legs.steps."""
    from .google_maps import bearing_deg

    n = len(pts) - 1
    if n < 1:
        return []
    cuts = sorted({0, *(max(1, n * k // 4) for k in (1, 2, 3))} - {n})
    steps = []
    for k, c in enumerate(cuts):
        nxt = cuts[k + 1] if k + 1 < len(cuts) else n
        dist = int(sum(haversine_m(pts[i - 1], pts[i]) for i in range(c + 1, nxt + 1)))
        if k == 0:
            man, text = "DEPART", "Head out"
        else:
            delta = (bearing_deg(pts[c], pts[min(n, c + 1)]) - bearing_deg(pts[max(0, c - 1)], pts[c]) + 540) % 360 - 180
            man = next(m for lim, m in _TURN if delta < lim)
            text = _TURN_TEXT[man]
        steps.append({"instruction": text, "maneuver": man, "distanceMeters": dist, "durationSeconds": int(dist / speed), "location": {"lat": pts[c][0], "lng": pts[c][1]}})
    return steps


def route(origin: tuple[float, float], dest: tuple[float, float], *, mode: str | None = None, cache: bool = True, purpose: str = "eta") -> dict[str, Any]:
    mode = mode or settings_service.get("maps.google").routesTravelMode
    pts = _road_like(origin, dest)
    distance = haversine_m(origin, dest) * ROUTE_FACTOR
    speed = SPEED_KMH.get(mode, SPEED_KMH["DRIVE"]) / 3.6
    out: dict[str, Any] = {"distanceMeters": int(distance), "durationSeconds": max(30, int(distance / speed)) if distance > 5 else 0, "polyline": polyline.encode(pts), "source": "simulation", "mode": mode}
    if purpose in ("tracking", "rider"):
        seed = int(hashlib.sha1(f"{origin[0]:.4f},{origin[1]:.4f}>{dest[0]:.4f},{dest[1]:.4f}".encode(), usedforsecurity=False).hexdigest()[:6], 16)
        out["traffic"] = _sim_traffic(pts, seed) if mode in ("DRIVE", "TWO_WHEELER") else []
        out["delaySeconds"] = sum(int((iv["to"] - iv["from"]) / max(1, len(pts) - 1) * out["durationSeconds"] * (0.4 if iv["speed"] == "SLOW" else 1.2)) for iv in out["traffic"] if iv["speed"] != "NORMAL")
        out["durationSeconds"] += out["delaySeconds"]
    if purpose == "rider":
        out["steps"] = _sim_steps(pts, speed)
        # One alternative: the same trip bowed the other way (mirrored across the straight line), a little longer.
        n = max(1, len(pts) - 1)
        alt = [(2 * q[0] - p[0], 2 * q[1] - p[1]) for k, p in enumerate(pts) for q in [_lerp(origin, dest, k / n)]] if distance > 300 else []
        out["alternatives"] = [{"polyline": polyline.encode(alt), "durationSeconds": int(out["durationSeconds"] * 1.12), "distanceMeters": int(distance * 1.08), "traffic": []}] if alt else []
    return out


def _lerp(a: tuple[float, float], b: tuple[float, float], t: float) -> tuple[float, float]:
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)


def route_matrix(origins: list[tuple[float, float]], destinations: list[tuple[float, float]], *, mode: str | None = None) -> list[dict[str, Any]]:
    mode = mode or settings_service.get("maps.google").routesTravelMode
    speed = SPEED_KMH.get(mode, SPEED_KMH["DRIVE"]) / 3.6
    out = []
    for i, o in enumerate(origins):
        for j, d in enumerate(destinations):
            dist = haversine_m(o, d) * ROUTE_FACTOR
            out.append({"o": i, "d": j, "durationSeconds": max(0, int(dist / speed)), "distanceMeters": int(dist), "ok": True, "source": "simulation"})
    return out


def snap_to_roads(points: list[tuple[float, float]], *, interpolate: bool = True) -> list[tuple[float, float]]:
    """No road graph offline: drop GPS jitter instead (points closer than 8 m to the last kept one)."""
    out: list[tuple[float, float]] = []
    for p in points:
        if not out or haversine_m(out[-1], p) >= 8:
            out.append(p)
    if points and out[-1] != points[-1]:
        out.append(points[-1])
    return out


SIM_ROAD_GRID = 0.002  # ~220 m: simulated roads run along this grid


def nearest_road(lat: float, lng: float) -> dict[str, Any] | None:
    """Offline stand-in: roads on a ~220 m grid; the nearest grid line is the road."""
    g = SIM_ROAD_GRID
    on_lat = (round(lat / g) * g, lng)
    on_lng = (lat, round(lng / g) * g)
    best = min((on_lat, on_lng), key=lambda p: haversine_m((lat, lng), p))
    return {"lat": round(best[0], 6), "lng": round(best[1], 6), "distanceMeters": round(haversine_m((lat, lng), best)), "placeId": ""}


# ------------------------------------------------------------------ Maps Static API equivalent (Maps §6)

_SIM_STATIC = {
    False: {"canvas": (243, 241, 236), "block": (250, 248, 244), "road": (255, 255, 255), "route": (11, 11, 12)},
    True: {"canvas": (14, 14, 16), "block": (24, 24, 27), "road": (38, 38, 42), "route": (245, 242, 236)},
}
_SIM_PIN = {"store": (184, 149, 90), "client": (0, 0, 0), "rider": (30, 107, 255)}


def static_map(spec: dict[str, Any]) -> tuple[bytes, str]:
    """A branded PNG in the plan-view look (blocks, white roads, ink route, our pins) — same request shape as Google's,
    so emails, pushes and admin thumbnails work with no key. Web Mercator, fitted to the pins and route at scale 2."""
    import io

    from PIL import Image, ImageDraw

    from . import polyline as pl

    dark = bool(spec.get("dark"))
    pal = _SIM_STATIC[dark]
    w, h = min(int(spec.get("w", 600)), 640) * 2, min(int(spec.get("h", 300)), 640) * 2
    pts: list[tuple[float, float]] = [(m["lat"], m["lng"]) for m in spec.get("markers") or []]
    route = pl.decode(spec["route"]) if spec.get("route") else []
    every = pts + route or [(float(spec.get("lat", -6.7924)), float(spec.get("lng", 39.2083)))]

    def merc(p: tuple[float, float]) -> tuple[float, float]:
        x = (p[1] + 180) / 360
        s = math.sin(math.radians(p[0]))
        return x, 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)

    xs, ys = zip(*(merc(p) for p in every), strict=False)
    cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
    span = max(max(xs) - min(xs), (max(ys) - min(ys)) * w / h, 0.00004)
    k = (w * 0.72) / span  # pixels per world unit, with a margin around the content
    k = min(k, 256 * 2 ** 17 * 2)  # never closer than zoom 17

    def px(p: tuple[float, float]) -> tuple[float, float]:
        x, y = merc(p)
        return (x - cx) * k + w / 2, (y - cy) * k + h / 2

    img = Image.new("RGB", (w, h), pal["canvas"])
    d = ImageDraw.Draw(img)
    cell = 112
    for gx in range(-cell, w + cell, cell):
        for gy in range(-cell, h + cell, cell):
            d.rounded_rectangle([gx + 10, gy + 10, gx + cell - 10, gy + cell - 10], radius=10, fill=pal["block"])
    if len(route) > 1:
        line = [px(p) for p in route]
        d.line(line, fill=pal["road"], width=22, joint="curve")
        d.line(line, fill=pal["route"], width=10, joint="curve")
    for m in spec.get("markers") or []:
        x, y = px((m["lat"], m["lng"]))
        r = 26 if m["kind"] == "store" else 20
        d.ellipse([x - r - 7, y - r - 7, x + r + 7, y + r + 7], fill=(255, 255, 255))
        d.ellipse([x - r, y - r, x + r, y + r], fill=_SIM_PIN[m["kind"]])
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue(), "image/png"
