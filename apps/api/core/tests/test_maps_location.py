"""Maps §2 — accurate user location, server side: address descriptors (landmark hints), the Geolocation API
fallback, Street View metadata + signed image proxy, fix confidence → auto-confirm, location-quality metadata on
orders and the rider's real handover point learned per saved place. Contract tests use Google's documented
response shapes (fixtures/google/); every call also has a simulation-provider equivalent."""
from __future__ import annotations

import json
from datetime import timedelta
from pathlib import Path

import httpx
import pytest
import respx
from django.utils import timezone

from commerce.models import Order, SavedPlace
from commerce.services.checkout import clean_location_meta, fix_confidence
from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import user_client
from core import settings_service
from core.exceptions import ApiError
from core.integrations import google_maps, maps_simulation
from delivery.models import DeliveryJob, Rider, RiderLocationPing
from delivery.services import dispatch
from delivery.tests.test_dispatch_m3 import _en_route

FIX = Path(__file__).parent / "fixtures" / "google"
FAKE_KEY = "AIzaFAKE-contract-test-key-0000000000000"
APS = [
    {"macAddress": "3c:37:86:5d:75:d4", "signalStrength": -35, "channel": 11},
    {"macAddress": "30:86:2D:C4:29:D0", "signalStrength": -61},
    {"macAddress": "3c:37:86:5d:75:d4", "signalStrength": -70},  # the same AP seen twice: keep the strongest
    {"macAddress": "da:a1:19:00:00:01", "signalStrength": -40},  # locally administered (randomised / hotspot): dropped
    {"macAddress": "00:00:5e:00:53:af", "signalStrength": -50},  # Google ignores this range: dropped
    {"macAddress": "not-a-mac"},
]


def fx(name: str) -> dict:
    return json.loads((FIX / name).read_text())


@pytest.fixture
def google(db):
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})


# ------------------------------------------------------------------ address descriptors


@respx.mock
def test_reverse_geocode_asks_for_address_descriptors_and_builds_a_landmark_hint(google):
    route = respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_reverse_descriptors.json")))
    out = google_maps.reverse_geocode(-6.77, 39.242)
    assert route.calls[0].request.url.params["extra_computations"] == "ADDRESS_DESCRIPTORS"
    assert out["landmarkHint"] == "Across the road from Shoppers Plaza"
    assert out["landmarks"][0] == {"placeId": "ChIJShoppersPlazaEXAMPLE", "name": "Shoppers Plaza", "relation": "ACROSS_THE_ROAD", "distanceMeters": 38, "travelMeters": 113, "types": ["shopping_mall", "point_of_interest", "establishment"]}
    assert out["landmarks"][1]["relation"] == "NEAR" and out["landmarks"][1]["travelMeters"] is None, "Google's defaults fill in"
    assert out["areas"] == [{"placeId": "ChIJMikocheniAEXAMPLE", "name": "Mikocheni A", "containment": "WITHIN"}, {"placeId": "ChIJKinondoniEXAMPLE", "name": "Kinondoni", "containment": "OUTSKIRTS"}]
    sw = google_maps.reverse_geocode(-6.77, 39.242, "sw")
    assert sw["landmarkHint"] == "Ng'ambo ya barabara kutoka Shoppers Plaza"


@respx.mock
def test_descriptors_off_and_missing_are_both_fine(google):
    settings_service.update("maps.google", {"addressDescriptors": False})
    route = respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=fx("geocode_ok.json")))
    out = google_maps.reverse_geocode(-6.77, 39.242)
    assert "extra_computations" not in route.calls[0].request.url.params
    assert (out["landmarks"], out["areas"], out["landmarkHint"]) == ([], [], None)


def test_simulation_descriptors_use_the_gazetteer(db):
    p = maps_simulation.places()[0]
    out = maps_simulation.reverse_geocode(p["lat"] + 0.0003, p["lng"])  # ~33 m north
    assert out["landmarks"][0]["name"] == p["name"] and out["landmarks"][0]["relation"] == "BESIDE"
    assert out["landmarkHint"] == f"Next to {p['name']}" and out["areas"][0]["name"] == p["area"]


# ------------------------------------------------------------------ Geolocation API


def test_wifi_list_is_cleaned_before_it_leaves():
    assert google_maps.clean_wifi(APS) == [{"macAddress": "3c:37:86:5d:75:d4", "signalStrength": -35, "channel": 11}, {"macAddress": "30:86:2d:c4:29:d0", "signalStrength": -61}]


@respx.mock
def test_geolocate_ok(google):
    route = respx.post(google_maps.GEOLOCATE).mock(return_value=httpx.Response(200, json=fx("geolocate_ok.json")))
    out = google_maps.geolocate(APS)
    assert out == {"lat": -6.7698412, "lng": 39.2441178, "accuracy": 64.0, "source": "geolocation"}
    req = route.calls[0].request
    body = json.loads(req.content)
    assert req.url.params["key"] == FAKE_KEY
    assert body["considerIp"] is False and len(body["wifiAccessPoints"]) == 2 and "cellTowers" not in body


@respx.mock
def test_geolocate_needs_two_access_points_or_a_cell(google):
    route = respx.post(google_maps.GEOLOCATE).mock(return_value=httpx.Response(200, json=fx("geolocate_ok.json")))
    assert google_maps.geolocate(APS[:1]) is None and route.call_count == 0
    google_maps.geolocate([], [{"cellId": 42, "locationAreaCode": 415, "mobileCountryCode": 640, "mobileNetworkCode": 4}], radio_type="lte", mcc=640, mnc=4)
    body = json.loads(route.calls[0].request.content)
    assert body["cellTowers"][0]["cellId"] == 42 and body["radioType"] == "lte" and body["homeMobileCountryCode"] == 640


@pytest.mark.parametrize(("fixture", "status", "expected"), [
    ("geolocate_400_key_invalid.json", 400, "The server API key is not valid — copy it again from Google Cloud → APIs & Services → Credentials."),
    ("geolocate_403_daily_limit.json", 403, "Geolocation API quota is used up for now — raise the quota in Google Cloud → APIs & Services → Quotas, or try again later."),
])
@respx.mock
def test_geolocate_errors_become_human_messages(google, fixture, status, expected):
    respx.post(google_maps.GEOLOCATE).mock(return_value=httpx.Response(status, json=fx(fixture)))
    with pytest.raises(ApiError) as e:
        google_maps.geolocate(APS)
    assert e.value.message == f"Google Geolocation: {expected}"


@respx.mock
def test_geolocate_not_found_is_none(google):
    respx.post(google_maps.GEOLOCATE).mock(return_value=httpx.Response(404, json=fx("geolocate_404_not_found.json")))
    assert google_maps.geolocate(APS) is None


def test_simulation_geolocate_is_deterministic(db):
    a = maps_simulation.geolocate(APS)
    assert a == maps_simulation.geolocate(list(reversed(APS))) and a["source"] == "geolocation" and 40 <= a["accuracy"] < 120
    assert maps_simulation.geolocate(APS[:1]) is None


def test_geolocate_endpoint(api, db):
    r = api.post("/v1/maps/geolocate", {"wifiAccessPoints": APS}, format="json").json()
    assert r["found"] is True and r["approximate"] is True and r["confidence"] == "low"
    assert api.post("/v1/maps/geolocate", {"wifiAccessPoints": APS[:1]}, format="json").json() == {"found": False, "reason": "not_found"}
    settings_service.update("checkout", {"geolocationFallback": False})
    assert api.post("/v1/maps/geolocate", {"wifiAccessPoints": APS}, format="json").json()["reason"] == "disabled"


# ------------------------------------------------------------------ Street View


def test_url_signing_matches_googles_documented_example():
    # https://developers.google.com/maps/documentation/maps-static/digital-signature (example secret and URL)
    signed = google_maps.sign_url("/maps/api/geocode/json?address=New+York&client=clientID", "vNIXE0xscrmjlyV-12Nj_BvUPaw=")
    assert signed.endswith("&signature=chaRF2hTJKOScPr-RQCEhZbSzIE=")


@respx.mock
def test_streetview_metadata_points_the_camera_at_the_pin(google):
    route = respx.get(f"{google_maps.STREETVIEW}/metadata").mock(return_value=httpx.Response(200, json=fx("streetview_metadata_ok.json")))
    out = google_maps.streetview_metadata(-6.7699, 39.2420)
    assert out["available"] is True and out["panoId"] == "CAoSLEFGMVFpcE5TaGNmEXAMPLE" and out["date"] == "2024-03"
    assert 0 <= out["heading"] < 90 and out["distanceMeters"] == 34  # pano is south-west of the pin
    params = route.calls[0].request.url.params
    assert params["source"] == "outdoor" and params["radius"] == "50" and "signature" not in params
    google_maps.streetview_metadata(-6.7699, 39.2420)
    assert route.call_count == 2, "not cached: Google Maps content (metadata calls are free)"


@respx.mock
def test_streetview_requests_are_signed_when_a_secret_is_set(google):
    settings_service.update("maps.google", {"urlSigningSecret": "vNIXE0xscrmjlyV-12Nj_BvUPaw="})
    route = respx.get(f"{google_maps.STREETVIEW}/metadata").mock(return_value=httpx.Response(200, json=fx("streetview_metadata_zero.json")))
    assert google_maps.streetview_metadata(-6.70, 39.20) == {"available": False}
    assert route.calls[0].request.url.params["signature"]


@respx.mock
def test_streetview_denied_is_a_human_message(google):
    respx.get(f"{google_maps.STREETVIEW}/metadata").mock(return_value=httpx.Response(200, json=fx("streetview_metadata_denied.json")))
    with pytest.raises(ApiError) as e:
        google_maps.streetview_metadata(-6.71, 39.21)
    assert e.value.message == "Google Street View: Street View Static API is not enabled for this key — enable it in Google Cloud → APIs & Services."


@respx.mock
def test_streetview_endpoint_and_signed_image_proxy(api, google):
    respx.get(f"{google_maps.STREETVIEW}/metadata").mock(return_value=httpx.Response(200, json=fx("streetview_metadata_ok.json")))
    img = respx.get(google_maps.STREETVIEW).mock(return_value=httpx.Response(200, content=b"\xff\xd8jpeg", headers={"content-type": "image/jpeg"}))
    meta = api.get("/v1/maps/streetview", {"lat": -6.7699, "lng": 39.2420}).json()
    assert meta["available"] is True and "key=" not in meta["imageUrl"]
    path = meta["imageUrl"].split("testserver", 1)[1]
    r = api.get(path)
    assert r.status_code == 200 and r.content == b"\xff\xd8jpeg" and r["Cache-Control"] == "private, max-age=3600"
    sent = img.calls[0].request.url.params
    assert sent["pano"] == "CAoSLEFGMVFpcE5TaGNmEXAMPLE" and sent["return_error_code"] == "true" and sent["key"] == FAKE_KEY
    # A tampered link (another panorama, or a forged token) is refused: the proxy is not an open Street View relay.
    assert api.get(path.replace("CAoSLEFGMVFpcE5TaGNmEXAMPLE", "OTHERPANO")).status_code == 404
    assert api.get(path[:-3] + "abc").status_code == 404


def test_streetview_endpoint_without_imagery(api, db):
    assert api.get("/v1/maps/streetview", {"lat": -6.7699, "lng": 39.2420}).json() == {"available": False}  # simulation


# ------------------------------------------------------------------ confidence → auto-confirm


@pytest.mark.parametrize(("kw", "expected"), [
    ({"accuracy": 9, "samples": 3}, "high"),
    ({"accuracy": 9, "samples": 1}, "medium"),
    ({"accuracy": 40}, "medium"),
    ({"accuracy": 80}, "low"),
    ({"accuracy": 9, "samples": 4, "mocked": True}, "low"),
    ({"accuracy": 9, "samples": 4, "approximate": True}, "low"),
    ({"accuracy": 30, "source": "geolocation"}, "low"),
    ({"accuracy": None}, "low"),
])
def test_fix_confidence(db, kw, expected):
    acc = kw.pop("accuracy")
    assert fix_confidence(acc, **kw) == expected


def test_reverse_endpoint_reports_confidence_and_confirm(api, db):
    hi = api.get("/v1/maps/reverse", {"lat": -6.77, "lng": 39.242, "accuracy": 9, "samples": 3}).json()
    assert (hi["confidence"], hi["confirm"]) == ("high", "auto")
    mocked = api.get("/v1/maps/reverse", {"lat": -6.77, "lng": 39.242, "accuracy": 9, "samples": 3, "mocked": "true"}).json()
    assert (mocked["confidence"], mocked["confirm"]) == ("low", "pin")
    approx = api.get("/v1/maps/reverse", {"lat": -6.77, "lng": 39.242, "accuracy": 9, "approximate": "1"}).json()
    assert approx["confirm"] == "pin"


def test_location_meta_is_whitelisted_and_typed():
    meta = clean_location_meta({"source": "gps", "accuracy": "8.27", "confidence": "high", "samples": 3.0, "mocked": 0, "pinMovedMeters": 12.345, "fixLat": -6.771234567, "evil": "x" * 999, "secondsToFix": float("nan")})
    assert meta == {"source": "gps", "accuracy": 8.3, "confidence": "high", "samples": 3, "mocked": False, "pinMovedMeters": 12.3, "fixLat": -6.771235}
    assert clean_location_meta({"confidence": "certain"}) == {} and clean_location_meta("nope") == {}


# ------------------------------------------------------------------ learn from deliveries


def test_handover_point_is_learned_for_the_saved_place(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("delivery.dispatch", {"proofPhotoRequired": False, "deliveryPinEnabled": False})
    home = SavedPlace.objects.create(user=world["customer"], kind="home", address="Mikocheni", location=f"POINT({MIKOCHENI[1]} {MIKOCHENI[0]})")
    c, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    door = (MIKOCHENI[0] + 0.0003, MIKOCHENI[1] + 0.0002)  # ~40 m away: the gate round the back
    rc.post(f"/v1/rider/jobs/{jid}", {"step": "ARRIVED", "lat": door[0], "lng": door[1]}, format="json")
    r = rc.post(f"/v1/rider/jobs/{jid}", {"step": "COMPLETED", "cashCollected": True, "lat": door[0], "lng": door[1]}, format="json")
    assert r.status_code == 200, r.json()
    job = DeliveryJob.objects.get(id=jid)
    assert job.handover_location is not None and abs(job.handover_location.y - door[0]) < 1e-9
    home.refresh_from_db()
    assert home.last_handover is not None and home.last_handover_at is not None
    # Next checkout near home offers it, and the places list carries it.
    near = c.get("/v1/maps/reverse", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "accuracy": 30}).json()["nearSaved"]
    assert near["lastHandover"]["metersFromPin"] == 40 and near["lastHandover"]["location"]["lat"] == pytest.approx(door[0])
    places = c.get("/v1/me/places").json()
    assert next(p for p in places["saved"] if p["id"] == str(home.id))["lastHandover"]["metersFromPin"] == 40


def test_a_handover_far_from_the_pin_is_ignored(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    settings_service.update("delivery.dispatch", {"proofPhotoRequired": False, "deliveryPinEnabled": False})
    home = SavedPlace.objects.create(user=world["customer"], kind="home", address="Mikocheni", location=f"POINT({MIKOCHENI[1]} {MIKOCHENI[0]})")
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    rc.post(f"/v1/rider/jobs/{jid}", {"step": "ARRIVED", "lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json")
    far = (MIKOCHENI[0] + 0.004, MIKOCHENI[1])  # ~450 m: completed later, somewhere else
    assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "COMPLETED", "cashCollected": True, "lat": far[0], "lng": far[1]}, format="json").status_code == 200
    assert DeliveryJob.objects.get(id=jid).handover_location is None
    home.refresh_from_db()
    assert home.last_handover is None


def test_orders_keep_the_location_report(world):  # noqa: F811
    c = user_client(world["customer"])
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    o = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard", "locationMeta": {"source": "gps", "accuracy": 7.5, "confidence": "high", "samples": 4, "autoConfirmed": True}}, format="json").json()
    assert Order.objects.get(id=o["id"]).location_meta == {"source": "gps", "accuracy": 7.5, "confidence": "high", "samples": 4, "autoConfirmed": True}


def test_mocked_rider_fixes_are_kept_but_never_arrive(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    rider = Rider.objects.get(id=world["rider"].id)
    t = timezone.now() + timedelta(minutes=10)
    for i in range(6):  # a minute parked right on the pin, all from a mock-location app
        dispatch.update_location(rider, lat=MIKOCHENI[0], lng=MIKOCHENI[1], accuracy=5, speed=0, recorded_at=t + timedelta(seconds=12 * i), mocked=True)
    assert DeliveryJob.objects.get(id=jid).status == "EN_ROUTE"
    assert RiderLocationPing.objects.filter(rider=rider, mocked=True).count() == 6
