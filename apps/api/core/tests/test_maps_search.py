"""Maps §3 — strong place search, server side: Text Search (New), Nearby Search (New), the richer Place Details
(viewport, entrances, photo, address descriptor) and its signed photo proxy, direct hits (coordinates, Plus Codes,
Google Maps links) and the merged ranking (saved → learned drop-off → recent → Google → query row). Contract tests
use Google's documented response shapes (fixtures/google/); every call has a simulation-provider equivalent."""
from __future__ import annotations

import json
from datetime import timedelta
from pathlib import Path

import httpx
import pytest
import respx
from django.utils import timezone

from accounts.models import User
from commerce.models import SavedPlace
from commerce.services import place_search
from conftest import user_client
from core import settings_service
from core.exceptions import ApiError
from core.integrations import google_maps, maps_simulation

FIX = Path(__file__).parent / "fixtures" / "google"
FAKE_KEY = "AIzaFAKE-contract-test-key-0000000000000"
TEXT = f"{google_maps.PLACES}/places:searchText"
NEARBY = f"{google_maps.PLACES}/places:searchNearby"
AC = f"{google_maps.PLACES}/places:autocomplete"
MIKOCHENI = (-6.7700, 39.2420)


def fx(name: str) -> dict:
    return json.loads((FIX / name).read_text())


@pytest.fixture
def google(db):
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})


@pytest.fixture
def shopper(db):
    return User.objects.create(phone="+255700000311", name="Search Shopper")


def _place(user, kind, address, lat, lng, *, label="", area="", place_id="", used=0, handover=None):
    return SavedPlace.objects.create(
        user=user, kind=kind, label=label, address=address, area=area, place_id=place_id, location=f"POINT({lng} {lat})",
        last_used_at=timezone.now() - timedelta(minutes=used), last_handover=f"POINT({handover[1]} {handover[0]})" if handover else None,
    )


# ------------------------------------------------------------------ Text Search (New)


@respx.mock
def test_text_search_sends_bias_field_mask_and_parses(google):
    route = respx.post(TEXT).mock(return_value=httpx.Response(200, json=fx("places_text_search_ok.json")))
    out = google_maps.text_search("opposite Total station Mikocheni", lat=MIKOCHENI[0], lng=MIKOCHENI[1], language="sw")
    req = route.calls[0].request
    body = json.loads(req.content)
    assert body["textQuery"] == "opposite Total station Mikocheni" and body["languageCode"] == "sw" and body["regionCode"].upper() == "TZ"
    assert body["locationBias"]["circle"]["center"] == {"latitude": MIKOCHENI[0], "longitude": MIKOCHENI[1]}
    mask = req.headers["X-Goog-FieldMask"]
    assert "*" not in mask and "places.location" in mask and "places.id" in mask
    assert req.headers["X-Goog-Api-Key"] == FAKE_KEY
    # The second result has no location: it can't be a delivery point, so it's dropped.
    assert len(out) == 1
    assert out[0]["placeId"] == "ChIJtotalMikocheniEXAMPLE" and out[0]["primary"] == "TotalEnergies Mikocheni"
    assert out[0]["location"] == {"lat": -6.7612, "lng": 39.2468} and out[0]["primaryType"] == "gas_station"
    assert 900 < out[0]["distanceMeters"] < 1300


@respx.mock
def test_text_search_short_text_and_empty_results(google):
    route = respx.post(TEXT).mock(return_value=httpx.Response(200, json=fx("places_empty.json")))
    assert google_maps.text_search(" a ", lat=None, lng=None) == []
    assert route.call_count == 0
    assert google_maps.text_search("nowhere at all", lat=None, lng=None) == []
    assert "locationBias" not in json.loads(route.calls[0].request.content)


@pytest.mark.parametrize(("status", "fixture", "expected"), [
    (403, "places_403_not_enabled.json", "Places API (New) is not enabled for this key"),
    (400, "places_400_invalid_key.json", "The server API key is not valid"),
])
@respx.mock
def test_text_search_and_nearby_errors_are_human(google, status, fixture, expected):
    respx.post(TEXT).mock(return_value=httpx.Response(status, json=fx(fixture)))
    respx.post(NEARBY).mock(return_value=httpx.Response(status, json=fx(fixture)))
    for call in (lambda: google_maps.text_search("Mlimani", lat=None, lng=None), lambda: google_maps.nearby(*MIKOCHENI)):
        with pytest.raises(ApiError) as e:
            call()
        assert e.value.message.startswith(f"Google Places: {expected}") and e.value.status_code == 502


# ------------------------------------------------------------------ Nearby Search (New)


@respx.mock
def test_nearby_is_restricted_ranked_by_distance_and_skips_roads(google):
    route = respx.post(NEARBY).mock(return_value=httpx.Response(200, json=fx("places_nearby_ok.json")))
    out = google_maps.nearby(*MIKOCHENI, radius=150)
    body = json.loads(route.calls[0].request.content)
    assert body["rankPreference"] == "DISTANCE" and body["locationRestriction"]["circle"]["radius"] == 150.0
    assert "route" in body["excludedPrimaryTypes"] and "*" not in route.calls[0].request.headers["X-Goog-FieldMask"]
    assert out[0]["primary"] == "Shoppers Plaza" and out[0]["distanceMeters"] < 50


@respx.mock
def test_nearby_endpoint_never_blocks_on_errors(api, google):
    respx.post(NEARBY).mock(return_value=httpx.Response(403, json=fx("places_403_not_enabled.json")))
    r = api.get("/v1/maps/nearby", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]})
    assert r.status_code == 200 and r.json()["items"] == []


@respx.mock
def test_nearby_endpoint_carries_google_attribution(api, google):
    respx.post(NEARBY).mock(return_value=httpx.Response(200, json=fx("places_nearby_ok.json")))
    d = api.get("/v1/maps/nearby", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}).json()
    assert d["items"][0]["primary"] == "Shoppers Plaza" and d["attribution"] == "Google Maps"


# ------------------------------------------------------------------ Place Details (New) + photo proxy


@respx.mock
def test_rich_place_details(google):
    route = respx.get(f"{google_maps.PLACES}/places/ChIJmlimaniRICHEXAMPLE").mock(return_value=httpx.Response(200, json=fx("place_details_rich.json")))
    d = google_maps.place_details("ChIJmlimaniRICHEXAMPLE", session_token="s-9", language="en")
    mask = route.calls[0].request.headers["X-Goog-FieldMask"]
    for f in ("viewport", "addressDescriptor", "photos", "entrances", "primaryType", "types"):
        assert f in mask
    assert "*" not in mask
    assert d["primaryType"] == "shopping_mall"
    assert d["viewport"] == {"low": {"lat": -6.7745, "lng": 39.2210}, "high": {"lat": -6.7703, "lng": 39.2258}}
    # The preferred entrance comes first: that's where the rider should stop.
    assert d["entrances"][0] == {"lat": -6.7720, "lng": 39.2240, "preferred": True} and len(d["entrances"]) == 2
    assert d["photo"]["name"].startswith("places/ChIJmlimaniRICHEXAMPLE/photos/") and d["photo"]["attributions"][0]["name"] == "A. Contributor"
    assert d["landmarks"][0]["name"] == "University of Dar es Salaam" and d["landmarks"][0]["relation"] == "ACROSS_THE_ROAD"
    assert d["landmarkHint"] and "University of Dar es Salaam" in d["landmarkHint"]
    assert d["areas"][0]["name"] == "Mlimani"


@respx.mock
def test_details_endpoint_wraps_the_photo_in_a_signed_link(api, google):
    respx.get(f"{google_maps.PLACES}/places/ChIJmlimaniRICHEXAMPLE").mock(return_value=httpx.Response(200, json=fx("place_details_rich.json")))
    media = respx.get(f"{google_maps.PLACES}/places/ChIJmlimaniRICHEXAMPLE/photos/AelY_CtEXAMPLEphoto/media").mock(
        return_value=httpx.Response(200, content=b"\xff\xd8photo", headers={"content-type": "image/jpeg"}))
    d = api.get("/v1/maps/places/ChIJmlimaniRICHEXAMPLE", {"session": "s-1"}).json()
    assert d["attribution"] == "Google Maps"
    url = d["photo"]["url"]
    assert "key=" not in url and "AIza" not in url and d["photo"]["attributions"][0]["uri"]
    path = url.split("testserver", 1)[1]
    r = api.get(path)
    assert r.status_code == 200 and r.content == b"\xff\xd8photo" and r["Cache-Control"] == "private, max-age=3600"
    assert media.calls[0].request.url.params["key"] == FAKE_KEY
    # Tampered or expired links are refused: the proxy is not an open Places photo relay.
    assert api.get(path.replace("AelY_CtEXAMPLEphoto", "OtherPhoto")).status_code == 404
    assert api.get(path[:-3] + "abc").status_code == 404


@respx.mock
def test_expired_photo_name_is_a_404(google):
    respx.get(url__regex=r".*/media").mock(return_value=httpx.Response(400, json={"error": {"status": "INVALID_ARGUMENT"}}))
    assert google_maps.place_photo("places/abc/photos/def") is None
    assert google_maps.place_photo("../../etc/passwd") is None


# ------------------------------------------------------------------ simulation equivalents


def test_simulation_text_search_understands_landmark_phrases(db):
    out = maps_simulation.text_search("opposite Mlimani City", lat=-6.79, lng=39.21)
    assert out and out[0]["primary"].startswith("Mlimani City")
    assert maps_simulation.text_search("karibu na", lat=None, lng=None) == []


@respx.mock
def test_simulation_has_googles_shapes_for_search_and_nearby(google):
    respx.post(TEXT).mock(return_value=httpx.Response(200, json=fx("places_text_search_ok.json")))
    respx.post(NEARBY).mock(return_value=httpx.Response(200, json=fx("places_nearby_ok.json")))
    g_text = google_maps.text_search("Total Mikocheni", lat=-6.77, lng=39.24)[0]
    g_near = google_maps.nearby(*MIKOCHENI)[0]
    s_text = maps_simulation.text_search("Mlimani", lat=-6.77, lng=39.24)[0]
    p = maps_simulation.places()[0]
    s_near = maps_simulation.nearby(p["lat"], p["lng"])[0]
    assert set(s_text) == set(g_text) and set(s_near) == set(g_near)
    assert maps_simulation.place_photo("places/x/photos/y") is None


# ------------------------------------------------------------------ direct hits


@pytest.mark.parametrize(("text", "expected"), [
    ("-6.7700, 39.2420", (-6.77, 39.242)),
    ("-6.77 39.242", (-6.77, 39.242)),
    ("39.242, -6.77", (-6.77, 39.242)),  # longitude first
    ("geo:-6.77,39.242?z=17", (-6.77, 39.242)),
    ("https://www.google.com/maps/place/Mlimani+City/@-6.7724,39.2234,17z/data=!3m1!4b1!4m6!3m5!1s0x0:0x0!8m2!3d-6.7725!4d39.2236", (-6.7725, 39.2236)),
    ("https://maps.google.com/?q=-6.77,39.242", (-6.77, 39.242)),
    ("https://www.google.com/maps/search/?api=1&query=-6.77%2C39.242", (-6.77, 39.242)),
    ("https://www.google.com/maps/dir//-6.77,39.242/", (-6.77, 39.242)),
])
def test_direct_hits_are_parsed_without_a_search_call(text, expected):
    item = place_search.parse_direct(text, None)
    assert item is not None and (item["location"]["lat"], item["location"]["lng"]) == expected
    assert item["outsideTanzania"] is False


def test_plus_codes_decode_locally_with_the_shoppers_area():
    full = place_search.parse_direct("6G5X66HF+29", None)
    assert full["kind"] == "plus_code" and abs(full["location"]["lat"] + 6.7724) < 0.001
    short = place_search.parse_direct("66HF+29 Dar es Salaam", (-6.79, 39.21))
    assert short["kind"] == "plus_code" and abs(short["location"]["lng"] - 39.2234) < 0.001 and short["secondary"] == "Dar es Salaam"


def test_not_direct_hits():
    assert place_search.parse_direct("Mlimani City", None) is None
    assert place_search.parse_direct("12, 34", None) is None  # no decimals: a house number, not coordinates
    assert place_search.parse_direct("https://evil.example/maps/@-6.77,39.24,17z", None) is None
    assert place_search.parse_direct("51.5, -0.12", None)["outsideTanzania"] is True


@respx.mock
def test_whatsapp_short_links_are_expanded_only_between_google_hosts():
    respx.head("https://maps.app.goo.gl/abc123").mock(return_value=httpx.Response(302, headers={"location": "https://www.google.com/maps/place/@-6.77,39.242,17z"}))
    item = place_search.parse_direct("https://maps.app.goo.gl/abc123", None)
    assert item["kind"] == "link" and item["location"] == {"lat": -6.77, "lng": 39.242}
    respx.head("https://maps.app.goo.gl/evil").mock(return_value=httpx.Response(302, headers={"location": "https://evil.example/@-6.77,39.24"}))
    assert place_search.parse_direct("https://maps.app.goo.gl/evil", None) is None


# ------------------------------------------------------------------ merged ranking


def test_ranking_saved_then_learned_then_recent_then_google_then_query(shopper):
    _place(shopper, "recent", "Mikocheni B, Rose Garden Rd", -6.76, 39.25, used=1, place_id="ChIJrecentEXAMPLE")
    _place(shopper, "home", "Mikocheni A, house 12", -6.77, 39.24, area="Mikocheni", used=30, handover=(-6.7701, 39.2402))
    _place(shopper, "work", "Masaki office", -6.75, 39.28, area="Masaki")
    items = place_search.search("mikocheni", user=shopper, lat=-6.77, lng=39.24, session="s", language="en")
    kinds = [i["kind"] for i in items]
    assert kinds[:3] == ["saved", "handover", "recent"]
    assert items[0]["primary"] == "Home" and items[1]["location"] == {"lat": -6.7701, "lng": 39.2402}
    assert kinds[-1] == "query" and items[-1]["primary"] == "mikocheni"
    assert all(i["kind"] == "place" for i in items[3:-1])
    assert "Masaki office" not in [i.get("secondary") for i in items]


def test_saved_places_match_their_kind_word(shopper):
    _place(shopper, "home", "House 12, Sinza", -6.77, 39.22)
    assert place_search.search("home", user=shopper, lat=None, lng=None, session="s", language="en")[0]["kind"] == "saved"


@respx.mock
def test_google_predictions_already_saved_are_not_repeated(google, shopper):
    _place(shopper, "other", "Mlimani City Mall", -6.7724, 39.2234, label="Mall", place_id="ChIJmlimaniEXAMPLE")
    ac = fx("places_autocomplete_ok.json")
    respx.post(AC).mock(return_value=httpx.Response(200, json=ac))
    items = place_search.search("Mlimani", user=shopper, lat=None, lng=None, session="s", language="en")
    ids = [i.get("placeId") for i in items]
    assert ids.count("ChIJmlimaniEXAMPLE") <= 1 and items[0]["kind"] == "saved"


def test_anonymous_search_uses_only_google_and_the_query_row(db):
    items = place_search.search("Mlimani", user=None, lat=-6.79, lng=39.21, session="s", language="en")
    assert items[0]["kind"] == "place" and items[-1]["kind"] == "query"
    assert place_search.search("m", user=None, lat=None, lng=None, session="s", language="en") == []


def test_search_endpoint(api, shopper):
    _place(shopper, "home", "Mikocheni A", -6.77, 39.24)
    c = user_client(shopper)
    d = c.get("/v1/maps/search", {"q": "Mikocheni", "lat": -6.77, "lng": 39.24, "session": "abc"}).json()
    assert d["session"] == "abc" and d["items"][0]["kind"] == "saved"
    assert d["attribution"] is None  # simulation provider: no Google content, no Google attribution
    # Someone else's saved places never leak into an anonymous search.
    anon = api.get("/v1/maps/search", {"q": "Mikocheni"}).json()
    assert all(i["kind"] in ("place", "query") for i in anon["items"]) and anon["session"]
    assert api.get("/v1/maps/search", {"q": "-6.77, 39.24"}).json()["items"][0]["kind"] == "coordinates"


def test_text_search_endpoint_on_simulation(api, db):
    d = api.get("/v1/maps/textsearch", {"q": "near Mlimani City", "lat": -6.79, "lng": 39.21}).json()
    assert d["items"][0]["kind"] == "result" and d["items"][0]["location"]["lat"]
