"""
Contract tests: google_maps.py against Google's documented response shapes (fixtures in fixtures/google/), with a
fake key and respx — parsing, caching, error mapping and Test connection, proven without a real key. Plus the
simulation provider, the provider switch, and the whole checkout → job → ETA → tracking path on both providers.
"""
from __future__ import annotations

import json
from pathlib import Path

import httpx
import pytest
import respx

from core import settings_service
from core.exceptions import ApiError
from core.integrations import google_maps, maps, maps_simulation, polyline
from core.integrations.testers import test_maps as run_maps_test

FIX = Path(__file__).parent / "fixtures" / "google"
FAKE_KEY = "AIzaFAKE-contract-test-key-0000000000000"
PLACES_AC = f"{google_maps.PLACES}/places:autocomplete"


def fx(name: str) -> dict:
    return json.loads((FIX / name).read_text())


@pytest.fixture
def google(db):
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})
    return settings_service.get("maps.google")


# ------------------------------------------------------------------ provider setting


@pytest.mark.django_db
def test_provider_defaults_to_simulation_without_a_key():
    assert settings_service.get("maps.google").provider == "simulation"
    assert maps.get() is maps_simulation


@pytest.mark.django_db
def test_existing_install_with_a_key_keeps_google():
    """A row saved before `provider` existed (key present, no provider) must read as google — no silent downgrade."""
    from core.models import Setting

    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY})
    row = Setting.objects.get(group="maps.google")
    row.value.pop("provider", None)
    row.save()
    settings_service.invalidate("maps.google")
    settings_service._local.clear()
    assert settings_service.get("maps.google").provider == "google"
    assert maps.get().module is google_maps


@pytest.mark.django_db
def test_public_config_exposes_the_provider():
    assert settings_service.public_config()["maps_google"]["provider"] == "simulation"


# ------------------------------------------------------------------ Geocoding


@respx.mock
def test_reverse_geocode_ok_parses_label_area_and_plus_code(google):
    route = respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_ok.json")))
    out = google_maps.reverse_geocode(-6.77, 39.242)
    assert out == {"lat": -6.77, "lng": 39.242, "address": "Ali Hassan Mwinyi Rd, Mikocheni", "area": "Mikocheni", "plusCode": "6GFP6672+GW", "placeId": "ChIJx8kV0nNNXBgR0mEXAMPLE01",
                   "landmarks": [], "areas": [], "landmarkHint": None}
    assert route.calls[0].request.url.params["key"] == FAKE_KEY
    # Not cached (Maps §3 audit): Geocoding terms allow keeping place IDs and ≤ 30-day coordinates only.
    google_maps.reverse_geocode(-6.77001, 39.24201)
    assert route.call_count == 2


@respx.mock
def test_reverse_geocode_zero_results_retries_without_type_filter(google):
    respx.get(google_maps.GEOCODE).mock(side_effect=[httpx.Response(200, json=fx("geocode_zero.json")), httpx.Response(200, json=fx("geocode_ok.json"))])
    assert google_maps.reverse_geocode(-6.8, 39.3)["area"] == "Mikocheni"


@pytest.mark.parametrize(("fixture", "expected"), [
    ("geocode_denied_invalid_key.json", "The server API key is not valid — copy it again from Google Cloud → APIs & Services → Credentials."),
    ("geocode_denied_not_enabled.json", "Geocoding API is not enabled for this key — enable it in Google Cloud → APIs & Services."),
    ("geocode_over_query_limit.json", "Geocoding API quota is used up for now — raise the quota in Google Cloud → APIs & Services → Quotas, or try again later."),
])
@respx.mock
def test_geocoding_failures_become_human_messages(google, fixture, expected):
    respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx(fixture)))
    with pytest.raises(ApiError) as e:
        google_maps.reverse_geocode(-6.77, 39.242)
    assert e.value.message == f"Google Geocoding: {expected}"
    assert "Traceback" not in e.value.message


@respx.mock
def test_geocode_text_reports_denied_instead_of_no_match(google):
    respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_denied_invalid_key.json")))
    with pytest.raises(ApiError, match="server API key is not valid"):
        google_maps.geocode_text("6672+GW Dar es Salaam")


@respx.mock
def test_network_error_is_human(google):
    respx.get(google_maps.GEOCODE).mock(side_effect=httpx.ConnectError("boom"))
    with pytest.raises(ApiError, match="could not be reached — check this server's internet connection"):
        google_maps.reverse_geocode(-6.77, 39.242)


# ------------------------------------------------------------------ Places API (New)


@respx.mock
def test_autocomplete_ok_sends_bias_and_parses_suggestions(google):
    route = respx.post(PLACES_AC).mock(return_value=httpx.Response(200, json=fx("places_autocomplete_ok.json")))
    items = google_maps.autocomplete("Mlimani", session_token="s-1", lat=-6.79, lng=39.21)
    assert items[0] == {"placeId": "ChIJmlimaniEXAMPLE", "primary": "Mlimani City", "secondary": "Sam Nujoma Road, Dar es Salaam, Tanzania", "matches": [{"start": 0, "end": 7}], "distanceMeters": 4231, "types": ["shopping_mall", "point_of_interest", "establishment"]}
    assert items[1]["distanceMeters"] is None
    req = route.calls[0].request
    body = json.loads(req.content)
    assert req.headers["X-Goog-Api-Key"] == FAKE_KEY and "suggestions.placePrediction.placeId" in req.headers["X-Goog-FieldMask"]
    assert body["sessionToken"] == "s-1" and body["locationBias"]["circle"]["center"] == {"latitude": -6.79, "longitude": 39.21} and body["includedRegionCodes"] == ["tz"]


@respx.mock
def test_place_details_ok_and_not_cached(google):
    route = respx.get(f"{google_maps.PLACES}/places/ChIJmlimaniEXAMPLE").mock(return_value=httpx.Response(200, json=fx("place_details_ok.json")))
    d = google_maps.place_details("ChIJmlimaniEXAMPLE", session_token="s-1")
    assert {k: d[k] for k in ("placeId", "name", "address", "lat", "lng", "plusCode", "area")} == {"placeId": "ChIJmlimaniEXAMPLE", "name": "Mlimani City", "address": "Sam Nujoma Rd, Dar es Salaam", "lat": -6.7724, "lng": 39.2234, "plusCode": "6G5X66HF+29", "area": "Mlimani"}
    assert (d["entrances"], d["photo"], d["landmarks"]) == ([], None, [])
    assert route.calls[0].request.url.params["sessionToken"] == "s-1"
    # Places content may not be cached (only place IDs, and coordinates ≤ 30 days): every call reaches Google.
    google_maps.place_details("ChIJmlimaniEXAMPLE", session_token=None)
    assert route.call_count == 2


@pytest.mark.parametrize(("status", "fixture", "expected"), [
    (403, "places_403_not_enabled.json", "Places API (New) is not enabled for this key — enable it in Google Cloud → APIs & Services."),
    (400, "places_400_invalid_key.json", "The server API key is not valid — copy it again from Google Cloud → APIs & Services → Credentials."),
])
@respx.mock
def test_places_failures_become_human_messages(google, status, fixture, expected):
    respx.post(PLACES_AC).mock(return_value=httpx.Response(status, json=fx(fixture)))
    with pytest.raises(ApiError) as e:
        google_maps.autocomplete("Mlimani", session_token="s", lat=None, lng=None)
    assert e.value.message == f"Google Places: {expected}" and e.value.status_code == 502


# ------------------------------------------------------------------ Routes computeRoutes


@respx.mock
def test_route_ok_parses_duration_distance_and_polyline(google):
    route = respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_ok.json")))
    rt = google_maps.route((-6.7924, 39.2083), (-6.7735, 39.2695))
    # DRIVE by default: Google doesn't offer TWO_WHEELER routing in Tanzania (Maps §4).
    assert rt["distanceMeters"] == 7421 and rt["durationSeconds"] == 1032 and rt["source"] == "routes" and rt["mode"] == "DRIVE"
    assert polyline.decode(rt["polyline"])[0] == (-6.7924, 39.2083)
    body = json.loads(route.calls[0].request.content)
    assert body["travelMode"] == "DRIVE" and body["routingPreference"] == "TRAFFIC_AWARE_OPTIMAL"
    assert route.calls[0].request.headers["X-Goog-FieldMask"] == "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline"
    google_maps.route((-6.7924, 39.2083), (-6.7735, 39.2695))
    assert route.call_count == 1  # cached


@respx.mock
def test_route_400_two_wheeler_falls_back_to_drive(google):
    settings_service.update("maps.google", {"routesTravelMode": "TWO_WHEELER"})  # e.g. a region where Google offers it
    route = respx.post(google_maps.ROUTES).mock(side_effect=[httpx.Response(400, json=fx("routes_400.json")), httpx.Response(200, json=fx("routes_ok.json"))])
    rt = google_maps.route((-6.7924, 39.2083), (-6.7735, 39.2695))
    assert rt["mode"] == "DRIVE" and rt["source"] == "routes"
    assert [json.loads(c.request.content)["travelMode"] for c in route.calls] == ["TWO_WHEELER", "DRIVE"]


@pytest.mark.parametrize(("status", "fixture"), [(429, "routes_429.json"), (403, "routes_403_not_enabled.json"), (500, None)])
@respx.mock
def test_route_failure_degrades_to_an_estimate_never_an_error(google, status, fixture):
    respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(status, json=fx(fixture) if fixture else {}))
    rt = google_maps.route((-6.7924, 39.2083), (-6.7735, 39.2695))
    assert rt["source"] == "estimate" and rt["polyline"] == "" and rt["distanceMeters"] > 6000


def test_explain_covers_routes_quota_and_disabled():
    assert google_maps.explain("routes", status="RESOURCE_EXHAUSTED", reason="RATE_LIMIT_EXCEEDED").startswith("Routes API quota is used up")
    assert google_maps.explain("routes", status="PERMISSION_DENIED", reason="SERVICE_DISABLED") == "Routes API is not enabled for this key — enable it in Google Cloud → APIs & Services."
    assert "Billing is not enabled" in google_maps.explain("geocode", status="REQUEST_DENIED", message="You must enable Billing on the Google Cloud Project at https://console.cloud.google.com/project/_/billing/enable")


# ------------------------------------------------------------------ Test connection


def _mock_optional_apis(ok: bool = True):
    """Maps §7: the optional testers (Route Matrix, Roads, Geolocation, Street View metadata, Static Maps)."""
    if ok:
        respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(200, json=[{"originIndex": 0, "destinationIndex": 0, "duration": "600s"}]))
        respx.get(url__startswith=f"{google_maps.ROADS}/nearestRoads").mock(return_value=httpx.Response(200, json={"snappedPoints": [{"location": {}}]}))
        respx.post(url__startswith=google_maps.GEOLOCATE).mock(return_value=httpx.Response(200, json={"location": {"lat": -6.8, "lng": 39.2}, "accuracy": 1200}))
        respx.get(url__startswith=f"{google_maps.STREETVIEW}/metadata").mock(return_value=httpx.Response(200, json={"status": "OK"}))
        respx.get(url__startswith=google_maps.STATICMAP).mock(return_value=httpx.Response(200, content=b"\x89PNG", headers={"content-type": "image/png"}))
    else:
        for m, u in (("post", google_maps.ROUTE_MATRIX), ("get", google_maps.ROADS), ("post", google_maps.GEOLOCATE), ("get", google_maps.STREETVIEW), ("get", google_maps.STATICMAP)):
            getattr(respx, m)(url__startswith=u).mock(return_value=httpx.Response(403, json=fx("routes_403_not_enabled.json")))


def _mock_all_ok():
    _mock_optional_apis()
    respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_ok.json")))
    respx.post(PLACES_AC).mock(return_value=httpx.Response(200, json=fx("places_autocomplete_ok.json")))
    respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_ok.json")))


@pytest.mark.django_db
def test_test_connection_without_key_reports_simulation():
    res = run_maps_test({})
    assert res["ok"] is False
    sim = next(c for c in res["checks"] if c["name"] == "Simulation provider")
    assert sim["ok"] and "214 Dar es Salaam places" in sim["message"]
    assert "enter the server API key" in res["message"]


@pytest.mark.django_db
@respx.mock
def test_passing_test_switches_simulation_to_google():
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "simulation"})
    _mock_all_ok()
    res = run_maps_test({})
    assert res["ok"], res
    assert [c["name"] for c in res["checks"]] == [
        "Geocoding API", "Places API (New) — Autocomplete", "Routes API", "Routes API — Route Matrix", "Roads API", "Geolocation API",
        "Street View Static API (metadata)", "Maps Static API", "Provider",
    ]
    assert all(c["ok"] for c in res["checks"])
    assert settings_service.get("maps.google").provider == "google"


@pytest.mark.django_db
@respx.mock
def test_failing_test_keeps_simulation_and_explains_each_api():
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "simulation"})
    respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_denied_invalid_key.json")))
    respx.post(PLACES_AC).mock(return_value=httpx.Response(403, json=fx("places_403_not_enabled.json")))
    respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(403, json=fx("routes_403_not_enabled.json")))
    _mock_optional_apis(ok=False)
    res = run_maps_test({})
    assert res["ok"] is False
    # Optional APIs fail on their own, explained, without blocking the required three.
    opt = {c["name"]: c for c in res["checks"] if c.get("optional")}
    assert set(opt) == {"Routes API — Route Matrix", "Roads API", "Geolocation API", "Street View Static API (metadata)", "Maps Static API"}
    assert not any(c["ok"] for c in opt.values())
    msgs = {c["name"]: c["message"] for c in res["checks"]}
    assert msgs["Geocoding API"].startswith("The server API key is not valid")
    assert msgs["Places API (New) — Autocomplete"] == "Places API (New) is not enabled for this key — enable it in Google Cloud → APIs & Services."
    assert msgs["Routes API"] == "Routes API is not enabled for this key — enable it in Google Cloud → APIs & Services."
    assert settings_service.get("maps.google").provider == "simulation"


@pytest.mark.django_db
@respx.mock
def test_settings_test_endpoint_returns_checks_not_a_500(admin_user):
    from conftest import admin_client

    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY})
    respx.get(google_maps.GEOCODE).mock(side_effect=httpx.ReadTimeout("slow"))
    respx.post(PLACES_AC).mock(return_value=httpx.Response(200, json=fx("places_autocomplete_ok.json")))
    respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(429, json=fx("routes_429.json")))
    _mock_optional_apis()
    r = admin_client(admin_user).post("/v1/admin/settings/maps.google/test", {}, format="json")
    assert r.status_code == 200
    body = r.json()
    assert body["ok"] is False and body["checks"][0]["message"].endswith("check this server's internet connection.")
    assert body["checks"][2]["message"].startswith("Routes API quota is used up")


# ------------------------------------------------------------------ simulation provider


@pytest.mark.django_db
@respx.mock
def test_simulation_has_the_same_shapes_as_google(google):
    ac = maps_simulation.autocomplete("Mlimani", session_token="s", lat=-6.79, lng=39.21)
    assert ac[0]["primary"] == "Mlimani City Mall" and set(ac[0]) == {"placeId", "primary", "secondary", "matches", "distanceMeters", "types"}
    d = maps_simulation.place_details(ac[0]["placeId"], session_token="s")
    respx.get(f"{google_maps.PLACES}/places/ChIJmlimaniEXAMPLE").mock(return_value=httpx.Response(200, json=fx("place_details_ok.json")))
    assert set(d) == set(google_maps.place_details("ChIJmlimaniEXAMPLE", session_token="s"))


def test_simulation_search_is_fuzzy_and_distance_biased():
    assert maps_simulation.autocomplete("kariako", session_token="", lat=None, lng=None)[0]["primary"].startswith("Kariakoo")
    assert maps_simulation.autocomplete("Msasni", session_token="", lat=None, lng=None), "a typo still finds Msasani"
    # Two "Shoppers Plaza" branches: the nearer one wins.
    near_masaki = maps_simulation.autocomplete("Shoppers", session_token="", lat=-6.752, lng=39.276)
    near_mbezi = maps_simulation.autocomplete("Shoppers", session_token="", lat=-6.72, lng=39.21)
    assert near_masaki[0]["primary"] == "Shoppers Plaza Masaki" and near_mbezi[0]["primary"] == "Shoppers Plaza Mbezi Beach"


@pytest.mark.django_db
def test_simulation_reverse_geocode_names_the_nearest_place_with_a_plus_code():
    r = maps_simulation.reverse_geocode(-6.7726, 39.2236)
    assert r["address"] == "Mlimani City Mall" and r["area"] == "Mlimani" and r["plusCode"].startswith("6G")
    r = maps_simulation.reverse_geocode(-6.7760, 39.2234)
    assert r["address"].startswith("Near ") and r["placeId"] == ""


def test_simulation_route_is_road_like_and_deterministic():
    a, b = (-6.8163, 39.2878), (-6.7724, 39.2234)
    r1, r2 = maps_simulation.route(a, b, mode="TWO_WHEELER"), maps_simulation.route(a, b, mode="TWO_WHEELER")
    assert r1 == r2 and r1["source"] == "simulation"
    pts = polyline.decode(r1["polyline"])
    steps = [maps.haversine_m(p, q) for p, q in zip(pts, pts[1:], strict=False)]
    assert 20 <= min(steps) and max(steps) <= 45, (min(steps), max(steps))
    straight = maps.haversine_m(a, b)
    assert r1["distanceMeters"] == int(straight * 1.3)
    assert r1["durationSeconds"] == int(straight * 1.3 / (28 / 3.6))
    # Curved, not a ruler line: the midpoint sits off the straight chord.
    mid = pts[len(pts) // 2]
    assert maps.haversine_m(mid, ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)) > 50
    assert maps_simulation.route(a, b, mode="DRIVE")["durationSeconds"] > r1["durationSeconds"]


def test_simulation_decodes_plus_codes():
    code = maps.plus_code(-6.7724, 39.2234)
    lat, lng = maps_simulation.plus_code_to_point(code, (0, 0))
    assert abs(lat + 6.7724) < 0.0002 and abs(lng - 39.2234) < 0.0002
    lat, lng = maps_simulation.plus_code_to_point(code[4:] + " Dar es Salaam", (-6.79, 39.2))
    assert abs(lat + 6.7724) < 0.0002 and abs(lng - 39.2234) < 0.0002


@pytest.mark.django_db
def test_place_endpoints_use_the_active_provider(api):
    r = api.get("/v1/maps/autocomplete", {"q": "Coco", "lat": -6.77, "lng": 39.28})
    assert r.status_code == 200 and r.json()["items"][0]["primary"] == "Coco Beach"
    pid = r.json()["items"][0]["placeId"]
    assert api.get(f"/v1/maps/places/{pid}").json()["area"] == "Oyster Bay"
    rev = api.get("/v1/maps/reverse", {"lat": -6.7663, "lng": 39.2895}).json()
    assert rev["address"] == "Coco Beach" and "offline" not in rev
