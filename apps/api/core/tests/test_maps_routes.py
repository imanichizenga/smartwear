"""Maps §4 — routes: computeRoutes done fully (TRAFFIC_AWARE_OPTIMAL, traffic on the polyline, HIGH_QUALITY, steps,
alternatives; minimal field masks per use), DRIVE in Tanzania, computeRouteMatrix (store choice and rider ranking by
travel time, straight-line fallback), Route Optimization batching (Google with a service account, or the local
optimiser), first-ETA-vs-actual recording, and the Roads API (snapped trips, nearest-road suggestion). Contract
tests use Google's documented shapes (fixtures/google/); every call has a simulation-provider equivalent."""
from __future__ import annotations

import importlib
import json
from datetime import timedelta
from pathlib import Path

import httpx
import pytest
import respx
from django.contrib.gis.geos import Point
from django.utils import timezone

from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import admin_client, rider_client
from core import settings_service
from core.exceptions import ApiError
from core.integrations import google_maps, maps_simulation, polyline
from core.integrations import route_optimization as ro
from delivery.models import DeliveryJob, Rider, RiderLocationPing
from delivery.services import batching, dispatch, trips
from delivery.tests.test_dispatch_m3 import _assigned, _en_route
from inventory.models import InventoryLevel, Store
from inventory.services import by_travel_time, nearest_store_with_stock, store_choice

FIX = Path(__file__).parent / "fixtures" / "google"
FAKE_KEY = "AIzaFAKE-contract-test-key-0000000000000"
A, B = (-6.7924, 39.2083), (-6.7735, 39.2695)


def fx(name: str):
    return json.loads((FIX / name).read_text())


@pytest.fixture
def google(db):
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})


# ------------------------------------------------------------------ computeRoutes


@respx.mock
def test_eta_purpose_is_minimal(google):
    route = respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_ok.json")))
    rt = google_maps.route(A, B)
    body = json.loads(route.calls[0].request.content)
    assert body["routingPreference"] == "TRAFFIC_AWARE_OPTIMAL" and body["polylineQuality"] == "OVERVIEW"
    assert "extraComputations" not in body and "computeAlternativeRoutes" not in body and "departureTime" not in body
    assert route.calls[0].request.headers["X-Goog-FieldMask"] == "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline"
    assert "traffic" not in rt and "steps" not in rt


@respx.mock
def test_tracking_purpose_asks_for_traffic_on_the_polyline(google):
    route = respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_traffic_ok.json")))
    rt = google_maps.route(A, B, purpose="tracking")
    body = json.loads(route.calls[0].request.content)
    mask = route.calls[0].request.headers["X-Goog-FieldMask"]
    assert body["extraComputations"] == ["TRAFFIC_ON_POLYLINE"] and body["polylineQuality"] == "HIGH_QUALITY"
    assert "routes.legs.travelAdvisory.speedReadingIntervals" in mask and "steps" not in mask and "*" not in mask
    # proto3 JSON leaves out a 0 start index; an empty interval is dropped.
    assert rt["traffic"] == [{"from": 0, "to": 2, "speed": "NORMAL"}, {"from": 2, "to": 4, "speed": "SLOW"}, {"from": 4, "to": 5, "speed": "TRAFFIC_JAM"}]
    assert rt["durationSeconds"] == 1380 and rt["delaySeconds"] == 348


@respx.mock
def test_rider_purpose_adds_steps_and_alternatives(google):
    route = respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_traffic_ok.json")))
    rt = google_maps.route(A, B, purpose="rider")
    body = json.loads(route.calls[0].request.content)
    assert body["computeAlternativeRoutes"] is True
    assert "routes.legs.steps.navigationInstruction.instructions" in route.calls[0].request.headers["X-Goog-FieldMask"]
    assert rt["steps"][1] == {"instruction": "Turn left onto Ali Hassan Mwinyi Rd", "maneuver": "TURN_LEFT", "distanceMeters": 3100, "durationSeconds": 410, "location": {"lat": -6.7890, "lng": 39.2120}}
    assert rt["steps"][2]["maneuver"] == "STRAIGHT" and rt["steps"][2]["instruction"] == ""
    assert len(rt["alternatives"]) == 1 and rt["alternatives"][0]["durationSeconds"] == 1500 and rt["alternatives"][0]["traffic"][0]["speed"] == "SLOW"


@respx.mock
def test_purposes_are_cached_separately(google):
    route = respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=fx("routes_traffic_ok.json")))
    google_maps.route(A, B, purpose="eta")
    google_maps.route(A, B, purpose="rider")
    google_maps.route(A, B, purpose="rider")
    assert route.call_count == 2


@respx.mock
def test_route_failure_still_has_every_field(google):
    respx.post(google_maps.ROUTES).mock(return_value=httpx.Response(403, json=fx("routes_403_not_enabled.json")))
    rt = google_maps.route(A, B, purpose="rider")
    assert rt["source"] == "estimate" and rt["traffic"] == [] and rt["steps"] == [] and rt["alternatives"] == []


def test_simulation_routes_have_googles_shapes(db):
    for purpose in ("eta", "tracking", "rider"):
        sim = maps_simulation.route(A, B, purpose=purpose)
        keys = {"distanceMeters", "durationSeconds", "polyline", "source", "mode"}
        keys |= {"traffic", "delaySeconds"} if purpose != "eta" else set()
        keys |= {"steps", "alternatives"} if purpose == "rider" else set()
        assert set(sim) == keys, purpose
    rt = maps_simulation.route(A, B, purpose="rider")
    n = len(polyline.decode(rt["polyline"])) - 1
    # Intervals tile the whole polyline without overlap; a 7 km trip has a slow stretch with a jam inside.
    assert rt["traffic"][0]["from"] == 0 and rt["traffic"][-1]["to"] == n
    assert all(a["to"] == b["from"] for a, b in zip(rt["traffic"], rt["traffic"][1:], strict=False))
    assert {"SLOW", "TRAFFIC_JAM"} <= {iv["speed"] for iv in rt["traffic"]} and rt["delaySeconds"] > 0
    assert rt["steps"][0]["maneuver"] == "DEPART" and rt["alternatives"][0]["durationSeconds"] > rt["durationSeconds"]


def test_drive_is_the_default_and_saved_two_wheeler_is_migrated(db):
    assert settings_service.get("maps.google").routesTravelMode == "DRIVE"
    from core.models import Setting

    settings_service.update("maps.google", {"routesTravelMode": "TWO_WHEELER"})
    mig = importlib.import_module("core.migrations.0003_routes_drive_in_tanzania")
    from django.apps import apps

    mig.forwards(apps, None)
    assert Setting.objects.get(group="maps.google").value["routesTravelMode"] == "DRIVE"


# ------------------------------------------------------------------ computeRouteMatrix


@respx.mock
def test_route_matrix_parses_elements_and_estimates_unroutable_pairs(google):
    route = respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(200, json=fx("route_matrix_ok.json")))
    origins = [(-6.7486, 39.2789), (-6.7600, 39.2500), (-5.0, 39.0)]
    els = google_maps.route_matrix(origins, [MIKOCHENI])
    req = route.calls[0].request
    body = json.loads(req.content)
    assert body["routingPreference"] == "TRAFFIC_AWARE_OPTIMAL" and body["travelMode"] == "DRIVE" and len(body["origins"]) == 3
    assert "status" in req.headers["X-Goog-FieldMask"] and "condition" in req.headers["X-Goog-FieldMask"]
    assert [(e["durationSeconds"], e["ok"]) for e in els[:2]] == [(1900, True), (840, True)]
    assert els[2]["ok"] is False and els[2]["source"] == "estimate"  # ROUTE_NOT_FOUND → straight-line estimate
    google_maps.route_matrix(origins[:2], [MIKOCHENI])
    assert route.call_count == 1, "routable elements are cached per cell"


@respx.mock
def test_big_matrices_use_traffic_aware(google):
    route = respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(200, json=[]))
    pts = [(-6.7 - k / 1000, 39.2) for k in range(11)]
    google_maps.route_matrix(pts, pts)
    assert json.loads(route.calls[0].request.content)["routingPreference"] == "TRAFFIC_AWARE"  # 121 > 100 elements


@respx.mock
def test_matrix_failure_degrades_to_estimates(google):
    respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(403, json=fx("routes_403_not_enabled.json")))
    els = google_maps.route_matrix([A, B], [MIKOCHENI])
    assert [e["ok"] for e in els] == [False, False] and all(e["durationSeconds"] > 0 for e in els)


def test_simulation_matrix_matches_shapes(db):
    els = maps_simulation.route_matrix([A, B], [MIKOCHENI])
    assert set(els[0]) == {"o", "d", "durationSeconds", "distanceMeters", "ok", "source"} and els[0]["ok"]


# ------------------------------------------------------------------ store choice by travel time


def _second_store(world):  # noqa: F811
    s2 = Store.objects.create(code="mikocheni", name="Room Of Jeans · Mikocheni", address="Old Bagamoyo Rd", location=Point(39.2500, -6.7600, srid=4326), serviceable_radius_m=15000)
    InventoryLevel.objects.create(store=s2, variant=world["variant"], on_hand=5)
    world["store"].serviceable_radius_m = 15000
    world["store"].save()
    return s2


@respx.mock
def test_nearest_store_delivers_even_when_another_is_faster(world, google):  # noqa: F811
    s2 = _second_store(world)
    # Masaki is 2nd by straight line from this customer, but first by road with traffic.
    cust = (-6.7605, 39.2420)
    respx.post(google_maps.ROUTE_MATRIX).mock(side_effect=lambda req: httpx.Response(200, json=[
        {"originIndex": i, "destinationIndex": 0, "status": {}, "condition": "ROUTE_EXISTS", "distanceMeters": 5000, "duration": "600s" if wp["waypoint"]["location"]["latLng"]["longitude"] > 39.27 else "1500s"}
        for i, wp in enumerate(json.loads(req.content)["origins"])
    ]))
    c = store_choice(cust[0], cust[1], [(world["variant"], 1)])
    assert by_travel_time([s2, world["store"]], *cust)[0].code == "masaki"
    assert c["store"] == s2 and c["coverage"] == "full"
    assert nearest_store_with_stock(*cust, [(world["variant"], 1)])[0] == s2


@respx.mock
def test_travel_time_keeps_the_straight_line_order_when_routes_fails(world, google):  # noqa: F811
    near = _second_store(world)
    respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(500, json={}))
    assert by_travel_time([near, world["store"]], -6.7605, 39.2420)[0] == near


def test_by_travel_time_without_a_point_keeps_the_order(world):  # noqa: F811
    s2 = _second_store(world)
    stores = [world["store"], s2]
    assert by_travel_time(stores, None, None) == stores


# ------------------------------------------------------------------ riders by travel time


def test_live_ops_suggests_riders_by_travel_time(world, admin_user, monkeypatch):  # noqa: F811
    from accounts.models import User
    from delivery.models import Vehicle

    _c, _rc, o, jid = _assigned(world, admin_user)
    near_but_slow = Rider.objects.create(user=User.objects.create(phone="+255754000222", name="Asha Near"), status="ACTIVE", presence="IDLE", last_location=Point(39.2795, -6.7480, srid=4326))
    far_but_fast = Rider.objects.create(user=User.objects.create(phone="+255754000333", name="Baraka Far"), status="ACTIVE", presence="IDLE", last_location=Point(39.2700, -6.7400, srid=4326))
    for r in (near_but_slow, far_but_fast):
        Vehicle.objects.create(rider=r, type="MOTORBIKE", plate="X", color="Red", is_primary=True)
    fake = {near_but_slow.id: 900, far_but_fast.id: 200}

    def matrix(origins, dests, mode=None):
        rs = sorted([near_but_slow, far_but_fast], key=lambda r: (r.last_location.y, r.last_location.x))
        by_pt = {(r.last_location.y, r.last_location.x): r for r in rs}
        return [{"o": i, "d": 0, "durationSeconds": fake[by_pt[o].id], "distanceMeters": 1000, "ok": True, "source": "routes"} for i, o in enumerate(origins)]

    monkeypatch.setattr(maps_simulation, "route_matrix", matrix)
    items = admin_client(admin_user).get(f"/v1/admin/dispatch/jobs/{jid}/riders").json()["items"]
    names = [i["name"] for i in items]
    assert names.index("Baraka Far") < names.index("Asha Near")
    top = items[0]
    assert top["travelSeconds"] == 200 and top["source"] == "routes" and top["straightMeters"] > 0
    assert "Juma Rider" not in names, "the job's own rider isn't suggested"


# ------------------------------------------------------------------ ETA quality + traffic on jobs


def test_eta_refresh_keeps_traffic_steps_and_the_first_prediction(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _c, rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    job = DeliveryJob.objects.get(id=jid)
    dispatch._refresh_eta(job, -6.7520, 39.2700)  # the first fix on the way to the customer
    job.refresh_from_db()
    assert job.predicted_store_at is not None and job.predicted_client_at is not None
    assert job.route_leg == "to_client" and isinstance(job.route_traffic, list) and job.route_steps
    first = job.predicted_client_at
    me = rc.get("/v1/rider/me").json()
    assert me["jobs"][0]["routeSteps"] and "routeAlternatives" in me["jobs"][0] and "routeTraffic" in me["jobs"][0]
    track = _c.get(f"/v1/me/orders/{o['id']}").json()
    assert "routeTraffic" in track["delivery"]
    # A later refresh never moves the first prediction (it is what the dashboard compares with the arrival).
    job.eta_updated_at = timezone.now() - timedelta(minutes=5)
    job.save(update_fields=["eta_updated_at"])
    dispatch._refresh_eta(job, -6.7600, 39.2500)
    job.refresh_from_db()
    assert job.predicted_client_at == first


def test_a_new_route_on_the_same_leg_counts_as_a_reroute(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _c, _rc, _o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    job = DeliveryJob.objects.get(id=jid)
    dispatch._refresh_eta(job, -6.7520, 39.2700)  # first route of the leg: not a reroute
    job.refresh_from_db()
    before = job.reroutes
    job.eta_updated_at = timezone.now() - timedelta(minutes=5)
    job.save(update_fields=["eta_updated_at"])
    dispatch._refresh_eta(job, -6.7550, 39.2550)  # elsewhere → another polyline
    job.refresh_from_db()
    assert job.reroutes == before + 1


# ------------------------------------------------------------------ Route Optimization


def _ships(now):
    store = (-6.7486, 39.2789)
    return [
        ro.Shipment(id="late", pickup=store, dropoff=(-6.7700, 39.2420), deliver_by=now + timedelta(minutes=90), label="RJ-1"),
        ro.Shipment(id="urgent", pickup=store, dropoff=(-6.8100, 39.2900), deliver_by=now + timedelta(minutes=25), label="RJ-2"),
        ro.Shipment(id="onboard", dropoff=(-6.7550, 39.2650), deliver_by=now + timedelta(minutes=60), label="RJ-3"),
    ]


def test_local_optimiser_respects_pickups_and_promised_times(db):
    now = timezone.now()
    plan = ro.optimize((-6.7500, 39.2700), _ships(now), now)
    assert plan["source"] == "local"
    order = [(s["shipment"], s["kind"]) for s in plan["stops"]]
    assert len(order) == 5 and ("onboard", "pickup") not in order
    for sid in ("late", "urgent"):
        assert order.index((sid, "pickup")) < order.index((sid, "dropoff"))
    # The urgent order is dropped before the relaxed one.
    assert order.index(("urgent", "dropoff")) < order.index(("late", "dropoff"))
    assert all(s["etaAt"] for s in plan["stops"])


def test_insertion_handles_more_than_four_orders(db):
    now = timezone.now()
    ships = [ro.Shipment(id=f"s{k}", pickup=(-6.7486, 39.2789), dropoff=(-6.74 - k / 200, 39.25 + k / 300), deliver_by=now + timedelta(minutes=30 + 10 * k)) for k in range(6)]
    plan = ro.optimize((-6.75, 39.27), ships, now)
    order = [(s["shipment"], s["kind"]) for s in plan["stops"]]
    assert len(order) == 12 and all(order.index((f"s{k}", "pickup")) < order.index((f"s{k}", "dropoff")) for k in range(6))


@pytest.fixture
def service_account(google):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    sa = {"type": "service_account", "client_email": "routeopt@demo.iam.gserviceaccount.com", "private_key": pem, "private_key_id": "k1"}
    settings_service.update("maps.google", {"routeOptimizationProjectId": "demo-project", "routeOptimizationServiceAccountJson": json.dumps(sa)})
    ro._token.clear()
    return key


@respx.mock
def test_google_route_optimization_with_a_service_account(service_account):
    import jwt

    tok = respx.post(ro.TOKEN_URL).mock(return_value=httpx.Response(200, json={"access_token": "ya29.fake", "expires_in": 3600, "token_type": "Bearer"}))
    opt = respx.post(ro.ENDPOINT.format(project="demo-project")).mock(return_value=httpx.Response(200, json=fx("routeopt_ok.json")))
    now = timezone.now()
    ships = _ships(now)[:2]
    plan = ro.optimize((-6.75, 39.27), ships, now)
    # OAuth: a JWT signed with the service account's key, exchanged for a token (no API key on this API).
    assertion = dict(x.split("=", 1) for x in tok.calls[0].request.content.decode().split("&"))["assertion"]
    claims = jwt.decode(assertion, service_account.public_key(), algorithms=["RS256"], audience=ro.TOKEN_URL)
    assert claims["scope"] == ro.SCOPE and claims["iss"] == "routeopt@demo.iam.gserviceaccount.com"
    req = opt.calls[0].request
    assert req.headers["Authorization"] == "Bearer ya29.fake" and "key" not in req.url.params
    body = json.loads(req.content)
    assert body["model"]["shipments"][1]["deliveries"][0]["timeWindows"][0]["softEndTime"]
    assert body["model"]["shipments"][0]["pickups"][0]["arrivalLocation"] == {"latitude": -6.7486, "longitude": 39.2789}
    assert plan["source"] == "google" and [(s["shipment"], s["kind"]) for s in plan["stops"]] == [("urgent", "pickup"), ("late", "pickup"), ("urgent", "dropoff"), ("late", "dropoff")]
    assert plan["totalSeconds"] == 2700
    ro.optimize((-6.75, 39.27), ships, now)
    assert tok.call_count == 1, "the access token is reused until it expires"


@respx.mock
def test_google_failure_falls_back_to_the_local_optimiser(service_account):
    respx.post(ro.TOKEN_URL).mock(return_value=httpx.Response(200, json={"access_token": "ya29.fake", "expires_in": 3600}))
    respx.post(ro.ENDPOINT.format(project="demo-project")).mock(return_value=httpx.Response(403, json=fx("routeopt_403.json")))
    respx.post(google_maps.ROUTE_MATRIX).mock(return_value=httpx.Response(200, json=[]))  # the local optimiser's matrix
    now = timezone.now()
    assert ro.optimize((-6.75, 39.27), _ships(now), now)["source"] == "local"


def test_a_broken_service_account_is_a_human_message(google):
    settings_service.update("maps.google", {"routeOptimizationProjectId": "p", "routeOptimizationServiceAccountJson": "{not json"})
    ro._token.clear()
    with pytest.raises(ApiError) as e:
        ro._access_token()
    assert "service account JSON is not valid" in e.value.message


def test_a_second_order_for_the_same_rider_is_batched_and_replanned(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    from delivery.tests.test_dispatch_m3 import _order

    settings_service.update("delivery.dispatch", {"maxConcurrentJobsPerRider": 3})
    InventoryLevel.objects.filter(variant=world["variant"]).update(on_hand=10)
    with django_capture_on_commit_callbacks(execute=True):
        _c, rc, o1, jid1 = _assigned(world, admin_user)
        _c2, o2, job2 = _order(world)
        assert admin_client(admin_user).post(f"/v1/admin/orders/{o2['id']}/actions", {"action": "assign", "riderId": str(world["rider"].id)}, format="json").status_code == 200
    rider = Rider.objects.get(id=world["rider"].id)
    plan = rider.route_plan
    assert plan and len(plan["stops"]) == 4 and plan["source"] == "local"
    kinds = [(s["jobId"], s["kind"]) for s in plan["stops"]]
    for jid in (jid1, str(job2.id)):
        assert kinds.index((jid, "pickup")) < kinds.index((jid, "dropoff"))
    assert rc.get("/v1/rider/me").json()["plan"]["stops"][0]["number"].startswith("RJ")
    board = admin_client(admin_user).get("/v1/admin/dispatch").json()
    assert next(r for r in board["riders"] if r["id"] == str(rider.id))["plan"]["stops"]
    # Optimise on demand from Live Operations.
    r = admin_client(admin_user).post(f"/v1/admin/dispatch/riders/{rider.id}/optimise")
    assert r.status_code == 200 and len(r.json()["stops"]) == 4
    # One job left → no plan.
    with django_capture_on_commit_callbacks(execute=True):
        dispatch.cancel_job(DeliveryJob.objects.get(id=job2.id), actor="admin", reason="test")
    assert Rider.objects.get(id=rider.id).route_plan == {}


def test_optimise_needs_two_orders(world, admin_user):  # noqa: F811
    _c, _rc, _o, _jid = _assigned(world, admin_user)
    r = admin_client(admin_user).post(f"/v1/admin/dispatch/riders/{world['rider'].id}/optimise")
    assert r.status_code == 409 and r.json()["code"] == "nothing_to_optimise"


def test_batching_skips_orders_without_a_pin(db):
    assert batching._shipments([]) == []


# ------------------------------------------------------------------ Roads API


@respx.mock
def test_snap_to_roads_contract_and_windows(google):
    route = respx.get(f"{google_maps.ROADS}/snapToRoads").mock(return_value=httpx.Response(200, json=fx("roads_snap_ok.json")))
    out = google_maps.snap_to_roads([(-6.77, 39.24), (-6.7702, 39.241), (-6.7706, 39.2418)])
    p = route.calls[0].request.url.params
    assert p["interpolate"] == "true" and p["key"] == FAKE_KEY and p["path"].count("|") == 2
    assert out[1] == (-6.7701, 39.2405) and len(out) == 4
    pts = [(-6.77 + k / 10000, 39.24) for k in range(250)]
    google_maps.snap_to_roads(pts)
    assert route.call_count == 1 + 3, "≤ 100 points per call, windows overlapping by one"


@pytest.mark.parametrize(("status", "fixture", "expected"), [(400, "roads_400_invalid.json", "rejected"), (403, "roads_403_not_enabled.json", "Roads API is not enabled")])
@respx.mock
def test_roads_errors_are_human(google, status, fixture, expected):
    respx.get(f"{google_maps.ROADS}/nearestRoads").mock(return_value=httpx.Response(status, json=fx(fixture)))
    with pytest.raises(ApiError) as e:
        google_maps.nearest_road(-6.77, 39.24)
    assert expected in e.value.message


@respx.mock
def test_nearest_road_suggestion_endpoint(api, google):
    respx.get(f"{google_maps.ROADS}/nearestRoads").mock(return_value=httpx.Response(200, json=fx("roads_nearest_ok.json")))
    d = api.get("/v1/maps/nearest-road", {"lat": -6.7700, "lng": 39.2402}).json()
    assert d["suggest"] is True and d["location"] == {"lat": -6.77031, "lng": 39.24046} and 40 <= d["distanceMeters"] <= 70
    # Already on the road (under the threshold): nothing to suggest.
    close = api.get("/v1/maps/nearest-road", {"lat": -6.77031, "lng": 39.24040}).json()
    assert close == {"suggest": False}


@respx.mock
def test_nearest_road_failure_is_silent(api, google):
    respx.get(f"{google_maps.ROADS}/nearestRoads").mock(return_value=httpx.Response(403, json=fx("roads_403_not_enabled.json")))
    assert api.get("/v1/maps/nearest-road", {"lat": -6.77, "lng": 39.24}).json() == {"suggest": False}


def test_simulation_roads(db):
    near = maps_simulation.nearest_road(-6.7705, 39.2411)
    assert set(near) == {"lat", "lng", "distanceMeters", "placeId"} and near["distanceMeters"] <= 111
    jittery = [(-6.77, 39.24), (-6.77001, 39.24001), (-6.7710, 39.2410)]
    assert maps_simulation.snap_to_roads(jittery) == [(-6.77, 39.24), (-6.7710, 39.2410)]


def test_finished_trips_are_snapped_and_measured(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _c, _rc, _o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    job = DeliveryJob.objects.get(id=jid)
    t0 = timezone.now()
    for k, (lat, lng) in enumerate([(-6.7490, 39.2780), (-6.7550, 39.2650), (-6.7620, 39.2530), (-6.7690, 39.2430)]):
        RiderLocationPing.objects.create(rider=job.rider, job=job, location=Point(lng, lat, srid=4326), recorded_at=t0 + timedelta(seconds=30 * k))
    RiderLocationPing.objects.create(rider=job.rider, job=job, location=Point(39.30, -6.70, srid=4326), recorded_at=t0 + timedelta(seconds=200), mocked=True)
    job.completed_at = t0 + timedelta(minutes=5)
    job.save(update_fields=["completed_at"])
    out = trips.snap_job(str(job.id))
    job.refresh_from_db()
    assert out["source"] == "simulation" and job.travelled_m and 3000 < job.travelled_m < 6000
    assert job.snapped_polyline and polyline.decode(job.snapped_polyline)[-1] == (-6.769, 39.243), "mocked fixes are left out"
    replay = admin_client(admin_user).get(f"/v1/admin/dispatch/jobs/{jid}/replay").json()
    assert replay["snapped"] == job.snapped_polyline and replay["travelledMeters"] == job.travelled_m


def test_rider_routes_screen_unchanged(world, admin_user):  # noqa: F811
    rc = rider_client(world["riderUser"])
    assert rc.get("/v1/rider/me").json()["plan"] == {}
