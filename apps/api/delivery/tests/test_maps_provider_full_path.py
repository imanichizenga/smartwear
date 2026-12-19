"""
The whole path on both map providers — checkout quote → nearest store → job → rider ETA refresh → tracking payload:
* simulation (default, no key);
* google with a fake key (AIzaFAKE…) and Google's documented response shapes mocked — the switch needs no code change.
Unmocked network calls fail the test (respx), so the simulation path is proven to stay offline.
"""
from __future__ import annotations

import json
from pathlib import Path

import httpx
import pytest
import respx

from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 — fixture
from conftest import rider_client, user_client
from core import settings_service
from core.integrations import google_maps, polyline
from delivery.models import DeliveryJob
from delivery.services import dispatch

pytestmark = [pytest.mark.django_db, pytest.mark.usefixtures("offer_dispatch")]
FIX = Path(__file__).resolve().parents[2] / "core" / "tests" / "fixtures" / "google"


def _fx(name: str) -> dict:
    return json.loads((FIX / name).read_text())


def _deliver_to_tracking(world, c, rc):  # noqa: F811
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    assert rc.post("/v1/rider/presence", {"online": True, "lat": -6.7490, "lng": 39.2780}, format="json").status_code == 200
    q = c.post("/v1/checkout/quote", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1]}, format="json").json()
    assert q["canPlace"], q["problems"]
    assert q["store"]["name"] == "Room Of Jeans · Masaki"  # nearest store with stock is named
    std = next(o for o in q["options"] if o["kind"] == "standard")
    o = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard", "expectedTotal": q["cart"]["total"] - next(x["fee"] for x in q["options"] if x["id"] == q["selectedOptionId"]) + std["fee"]}, format="json", HTTP_IDEMPOTENCY_KEY="fp-1").json()
    job = DeliveryJob.objects.get(order_id=o["id"])
    assert job.store.name == "Room Of Jeans · Masaki"
    dispatch.run_round(str(job.id))
    offer = rc.get("/v1/rider/me").json()["pendingOffer"]
    jid = rc.post(f"/v1/rider/offers/{offer['id']}/accept", {}, format="json").json()["job"]["id"]
    assert rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json").status_code == 200
    rc.post(f"/v1/rider/jobs/{jid}", {"step": "AT_STORE"}, format="json")
    rc.post(f"/v1/rider/jobs/{jid}", {"step": "PICKED_UP", "scan": f"SWPICK:{o['id']}"}, format="json")
    _ride_time(job)  # the 2 km to the client took minutes, not milliseconds (else the impossible-speed filter drops it)
    rc.post("/v1/rider/location", {"points": [{"lat": -6.7600, "lng": 39.2600, "heading": 270, "accuracy": 8}]}, format="json")
    return q, c.get(f"/v1/me/orders/{o['id']}").json()


def _ride_time(job, minutes: int = 10) -> None:
    from datetime import timedelta

    from django.utils import timezone

    from delivery.models import Rider

    Rider.objects.filter(jobs=job).update(last_seen_at=timezone.now() - timedelta(minutes=minutes))


def test_simulation_provider_full_path_stays_offline(world):  # noqa: F811
    assert settings_service.get("maps.google").provider == "simulation"
    with respx.mock(assert_all_mocked=True):  # any real HTTP call would raise
        q, track = _deliver_to_tracking(world, user_client(world["customer"]), rider_client(world["riderUser"]))
    d = track["delivery"]
    assert d["routeLeg"] == "to_client" and d["route"], "simulation draws a road-like route"
    pts = polyline.decode(d["route"])
    assert pts[0] == (-6.76, 39.26) and abs(pts[-1][0] - MIKOCHENI[0]) < 1e-4
    assert track["eta"]["liveSeconds"] > 60


def test_google_provider_with_fake_key_full_path(world):  # noqa: F811
    settings_service.update("maps.google", {"serverApiKey": "AIzaFAKE-full-path-0000000000000000000", "provider": "google"})
    with respx.mock(assert_all_mocked=True) as mock:
        geo = mock.get(google_maps.GEOCODE).mock(return_value=httpx.Response(200, json=_fx("geocode_ok.json")))
        routes = mock.post(google_maps.ROUTES).mock(return_value=httpx.Response(200, json=_fx("routes_ok.json")))
        q, track = _deliver_to_tracking(world, user_client(world["customer"]), rider_client(world["riderUser"]))
    assert routes.called and all(c.request.headers["X-Goog-Api-Key"].startswith("AIzaFAKE") for c in routes.calls)
    d = track["delivery"]
    # The tracking payload carries exactly what Routes returned.
    assert d["route"] == _fx("routes_ok.json")["routes"][0]["polyline"]["encodedPolyline"]
    assert track["eta"]["liveSeconds"] == 1032
    assert geo.call_count <= 2  # checkout labels the drop pin once (cached)
