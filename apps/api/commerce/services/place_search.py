"""Maps §3 — one search box for the delivery address, ranked the same way in the app and on the web:

1. direct hits: pasted coordinates, Plus Codes and Google Maps links (incl. WhatsApp-shared short links) are
   parsed here, with no search call;
2. the shopper's saved places (Home, Work, …);
3. learned drop-off points (where a rider actually handed an order over at one of those places);
4. recent delivery addresses;
5. Google place predictions (Autocomplete (New), restricted to Tanzania, biased to the shopper);
6. a query row ("Search for “opposite Total Mikocheni”") resolved by Text Search (New). Autocomplete's own query
   predictions are not returned while results are restricted to a region, and keeping results inside Tanzania
   matters more for delivery (docs/DECISIONS.md).
"""
from __future__ import annotations

import re
import unicodedata
from typing import Any
from urllib.parse import unquote, urlsplit

import httpx

from commerce.models import SavedPlace
from core.integrations import maps, maps_simulation

# Tanzania's bounding box (incl. Zanzibar and Pemba): south, west, north, east.
TZ_BOUNDS = (-11.76, 29.32, -0.98, 40.45)
DAR = (-6.7924, 39.2083)
SHORT_LINK_HOSTS = {"maps.app.goo.gl", "goo.gl"}
GOOGLE_MAPS_HOSTS = re.compile(r"^(www\.)?google\.[a-z.]+$|^maps\.google\.[a-z.]+$|^maps\.app\.goo\.gl$|^goo\.gl$")

_NUM = r"(-?\d{1,3}(?:\.\d+)?)"
_COORDS = re.compile(rf"^\s*{_NUM}\s*[,;\s]\s*{_NUM}\s*$")
_LINK_PATTERNS = (
    re.compile(rf"!3d{_NUM}!4d{_NUM}"),  # the place itself (more exact than the camera)
    re.compile(rf"[?&](?:q|query|ll|destination|daddr|center|sll)=(?:loc:)?{_NUM}(?:,|%2C)\s*{_NUM}"),
    re.compile(rf"/(?:search|place|dir)/(?:[^/]*/)?{_NUM},\s*{_NUM}"),
    re.compile(rf"@{_NUM},{_NUM}"),
)


def norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9 ]+", " ", s).strip()


def in_tanzania(lat: float, lng: float) -> bool:
    s, w, n, e = TZ_BOUNDS
    return s <= lat <= n and w <= lng <= e


def _valid(lat: float, lng: float) -> bool:
    return -90 <= lat <= 90 and -180 <= lng <= 180


def _point_item(kind: str, primary: str, lat: float, lng: float, secondary: str = "") -> dict[str, Any]:
    return {"kind": kind, "primary": primary, "secondary": secondary, "location": {"lat": round(lat, 7), "lng": round(lng, 7)}, "outsideTanzania": not in_tanzania(lat, lng)}


def _expand_short_link(url: str) -> str | None:
    """maps.app.goo.gl links (how WhatsApp shares a location) → the full Google Maps URL. Follows at most three
    redirects, only between Google hosts, without fetching any page body."""
    for _ in range(3):
        try:
            r = httpx.head(url, follow_redirects=False, timeout=4)
        except httpx.HTTPError:
            return None
        nxt = r.headers.get("location")
        if not nxt or not r.is_redirect:
            return url
        host = urlsplit(nxt).hostname or ""
        if not GOOGLE_MAPS_HOSTS.match(host):
            return None
        url = nxt
        if host not in SHORT_LINK_HOSTS:
            return url
    return url


def coords_from_link(url: str) -> tuple[float, float] | None:
    u = unquote(url)
    for pat in _LINK_PATTERNS:
        m = pat.search(u)
        if m:
            lat, lng = float(m.group(1)), float(m.group(2))
            if _valid(lat, lng):
                return lat, lng
    return None


def parse_direct(text: str, ref: tuple[float, float] | None) -> dict[str, Any] | None:
    t = text.strip()
    m = _COORDS.match(t)
    if m:
        lat, lng = float(m.group(1)), float(m.group(2))
        if _valid(lng, lat) and (not _valid(lat, lng) or (not in_tanzania(lat, lng) and in_tanzania(lng, lat))):
            lat, lng = lng, lat  # "39.24, -6.77": longitude first (GeoJSON order), told apart by where we deliver
        if _valid(lat, lng) and ("." in m.group(1) or "." in m.group(2)):
            return _point_item("coordinates", f"{lat:.6f}, {lng:.6f}", lat, lng)
    if t.startswith("geo:"):
        m = re.match(rf"geo:{_NUM},{_NUM}", t)
        if m and _valid(float(m.group(1)), float(m.group(2))):
            return _point_item("link", "Shared location", float(m.group(1)), float(m.group(2)))
    if re.match(r"^https?://", t):
        host = urlsplit(t).hostname or ""
        if not GOOGLE_MAPS_HOSTS.match(host):
            return None
        full = _expand_short_link(t) if host in SHORT_LINK_HOSTS else t
        pt = coords_from_link(full) if full else None
        return _point_item("link", "Shared location", *pt) if pt else None
    if maps.is_plus_code(t):
        # Decoded locally (Open Location Code), with the shopper's position — or Dar es Salaam — for short codes.
        pt = maps_simulation.plus_code_to_point(t, ref or DAR)
        if pt:
            return _point_item("plus_code", t.split()[0].upper(), pt[0], pt[1], " ".join(t.split()[1:]))
    return None


def _matches(q_words: list[str], *fields: str) -> bool:
    hay = norm(" ".join(f for f in fields if f)).split()
    return all(any(h.startswith(w) for h in hay) for w in q_words)


def _place_item(kind: str, p: SavedPlace, **extra: Any) -> dict[str, Any]:
    label = p.label or {"home": "Home", "work": "Work"}.get(p.kind, "") or p.area or p.address
    return {
        "kind": kind, "id": str(p.id), "placeKind": p.kind, "primary": label, "secondary": p.address if p.address != label else (p.area or ""),
        "location": {"lat": p.location.y, "lng": p.location.x}, "area": p.area or None, "landmarkNote": p.landmark_note or None, "placeId": p.place_id or None, **extra,
    }


def own_places(user, text: str, limit: int = 3) -> list[dict[str, Any]]:
    if user is None:
        return []
    words = norm(text).split()
    rows = list(SavedPlace.objects.filter(user=user).order_by("-last_used_at")[:40])
    hit = [p for p in rows if _matches(words, p.label, p.address, p.area, p.landmark_note, p.kind if p.kind in ("home", "work") else "")]
    saved = [p for p in hit if p.kind != "recent"]
    learned = [p for p in hit if p.last_handover is not None]
    recent = [p for p in hit if p.kind == "recent"]
    out = [_place_item("saved", p) for p in saved[:limit]]
    for p in learned[:limit]:
        out.append({**_place_item("handover", p), "location": {"lat": p.last_handover.y, "lng": p.last_handover.x}})
    out += [_place_item("recent", p) for p in recent[:limit]]
    return out


def search(text: str, *, user, lat: float | None, lng: float | None, session: str, language: str) -> list[dict[str, Any]]:
    text = (text or "").strip()[:160]
    if len(text) < 2:
        return []
    ref = (lat, lng) if lat is not None and lng is not None else None
    direct = parse_direct(text, ref)
    if direct:
        return [direct]
    items = own_places(user, text)
    known = {i["placeId"] for i in items if i.get("placeId")}
    provider = maps.get()
    if provider.configured():
        for p in provider.autocomplete(text, session_token=session, lat=lat, lng=lng, language=language):
            if p["placeId"] not in known:
                items.append({"kind": "place", **p})
    if len(norm(text)) >= 3:
        items.append({"kind": "query", "primary": text, "secondary": ""})
    return items
