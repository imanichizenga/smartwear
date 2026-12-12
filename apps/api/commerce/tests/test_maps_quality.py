"""Maps §8 — the Maps quality report: place-search sessions recorded by the API, and every metric (location,
search, routes/ETA, reliability) computed for 7 / 30 days with the window before, plus a 30-day daily series."""
from __future__ import annotations

from datetime import timedelta

import pytest
from django.contrib.gis.geos import Point
from django.utils import timezone

from commerce.models import PlaceSearchSession
from commerce.services import maps_quality
from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import admin_client
from core import settings_service
from core.integrations import google_maps
from delivery.tests.test_dispatch_m3 import _order

pytestmark = pytest.mark.django_db


@pytest.fixture(autouse=True)
def no_api_stats():
    r = settings_service.redis_client()
    keys = list(r.scan_iter("sw:maps:stat:*"))
    if keys:
        r.delete(*keys)
    yield
    keys = list(r.scan_iter("sw:maps:stat:*"))
    if keys:
        r.delete(*keys)


def _m(rep, key):
    return next(m for m in rep["metrics"] if m["key"] == key)


def test_search_sessions_are_recorded_and_the_first_choice_counts():
    from rest_framework.test import APIClient

    client = APIClient()
    r = client.get("/v1/maps/search", {"q": "Mlimani City", "session": "s-1"}).json()
    assert r["items"]
    client.get("/v1/maps/search", {"q": "zzqxw nowhere", "session": "s-1"})
    client.get("/v1/maps/search", {"q": "", "session": "s-1"})  # the empty box is not a query
    s = PlaceSearchSession.objects.get(session="s-1")
    assert (s.queries, s.zero_result_queries, s.last_zero_query, s.selected_at) == (2, 1, "zzqxw nowhere", None)
    assert client.post("/v1/maps/search/select", {"session": "s-1", "position": 2, "kind": "place"}, format="json").status_code == 200
    assert client.post("/v1/maps/search/select", {"session": "s-1", "position": 5, "kind": "saved"}, format="json").status_code == 200
    s.refresh_from_db()
    assert (s.position, s.result_kind) == (2, "place") and s.selected_at
    assert client.post("/v1/maps/search/select", {"session": "s-1", "position": 0}, format="json").status_code == 400
    assert client.post("/v1/maps/search/select", {"position": 1}, format="json").status_code == 400


def _delivered(world, *, meta, store_err_min, client_err_min, nav, rerouted, handover_m, days_ago=1):  # noqa: F811
    _, o, job = _order(world)
    from commerce.models import Order

    now = timezone.now() - timedelta(days=days_ago)
    Order.objects.filter(id=o["id"]).update(location_meta=meta, placed_at=now - timedelta(hours=1))
    dest = Order.objects.get(id=o["id"]).destination
    job.predicted_store_at, job.at_store_at = now - timedelta(minutes=40), now - timedelta(minutes=40 - store_err_min)
    job.predicted_client_at, job.arrived_at = now - timedelta(minutes=5), now - timedelta(minutes=5 - client_err_min)
    job.completed_at, job.status, job.navigation, job.reroutes = now, "COMPLETED", nav, 1 if rerouted else 0
    job.handover_location = Point(dest.x, dest.y + handover_m / 111_320, srid=4326)
    job.save()


def test_the_report_computes_every_group(world):  # noqa: F811
    _delivered(world, meta={"autoConfirmed": True, "accuracy": 8, "pinMovedMeters": 0}, store_err_min=2, client_err_min=4, nav={"to_store": "in_app", "to_client": "in_app"}, rerouted=False, handover_m=10)
    _delivered(world, meta={"autoConfirmed": False, "accuracy": 40, "pinMovedMeters": 60, "approximate": True}, store_err_min=6, client_err_min=10, nav={"to_store": "external", "to_client": "in_app"}, rerouted=True, handover_m=50)
    # An older delivery: in the 30-day window, not the 7-day one.
    _delivered(world, meta={"autoConfirmed": True, "accuracy": 12}, store_err_min=1, client_err_min=1, nav={"to_client": "external"}, rerouted=False, handover_m=4, days_ago=20)
    PlaceSearchSession.objects.create(session="a", queries=3, selected_at=timezone.now(), position=1)
    PlaceSearchSession.objects.filter(session="a").update(started_at=timezone.now() - timedelta(seconds=30))
    PlaceSearchSession.objects.create(session="b", queries=2, zero_result_queries=1, last_zero_query="Kwa Mama Ntilie")
    for _ in range(9):
        google_maps._stat("routes", ok=True, ms=150)
    google_maps._stat("routes", ok=False, ms=3000)
    google_maps._stat("routes", ok=False, ms=0, trip=True)

    rep = maps_quality.report()
    assert _m(rep, "autoConfirmed")["d7"] == 50.0 and _m(rep, "autoConfirmed")["d30"] == pytest.approx(66.7)
    assert _m(rep, "fixAccuracy")["d7"] == 24.0
    assert _m(rep, "pinEdited")["d7"] == 50.0 and _m(rep, "pinMoved")["d7"] == 60.0
    assert _m(rep, "approximate")["d7"] == 50.0
    assert _m(rep, "handoverGap")["d7"] == pytest.approx(30.0, abs=1)
    assert _m(rep, "etaStore")["d7"] == 4.0 and _m(rep, "etaClientP90")["d7"] == 10.0
    assert _m(rep, "reroutes")["d7"] == 50.0
    assert _m(rep, "inAppNav")["d7"] == 75.0 and _m(rep, "inAppNav")["d30"] == 60.0
    assert _m(rep, "searchSelected")["d7"] == 50.0 and _m(rep, "zeroResult")["d7"] == 50.0
    assert _m(rep, "timeToSelect")["d7"] == pytest.approx(30, abs=2) and _m(rep, "position")["d7"] == 1.0
    assert _m(rep, "apiErrors")["d7"] == 10.0 and _m(rep, "apiP50")["d7"] == 200.0 and _m(rep, "apiP95")["d7"] == 3200.0
    assert _m(rep, "breakerTrips")["d7"] == 1.0
    assert rep["apis"][0]["api"] == "routes" and rep["apis"][0]["trips30"] == 1
    assert rep["zeroResultQueries"] == [{"q": "Kwa Mama Ntilie", "count": 1}]
    # 30 daily points for the sparklines; days without data are gaps, not zeros.
    s = _m(rep, "autoConfirmed")["series"]
    assert len(s) == 30 and s[-2]["value"] == 50.0 and s[0]["value"] is None


def test_an_empty_install_reports_nothing_without_failing():
    rep = maps_quality.report()
    assert all(m["d7"] is None or m["key"] == "breakerTrips" for m in rep["metrics"])
    assert rep["apis"] == [] and rep["zeroResultQueries"] == []


def test_the_endpoint_needs_reports_and_exports_csv(admin_user):
    from rest_framework.test import APIClient

    client = APIClient()
    assert client.get("/v1/admin/reports/maps-quality").status_code in (401, 403)
    r = admin_client(admin_user).get("/v1/admin/reports/maps-quality")
    assert r.status_code == 200 and {m["group"] for m in r.json()["metrics"]} == {"location", "search", "routes", "reliability"}
    csv = admin_client(admin_user).get("/v1/admin/reports/maps-quality", {"format": "csv"})
    assert csv.status_code == 200 and csv.content.decode().startswith("group,label,unit,d7,prev7,d30,prev30")


def test_mikocheni_is_where_world_orders_go():
    assert MIKOCHENI


def test_orders_and_reports_export_csv(admin_user):
    """Regression: DRF used to take ?format=csv as a renderer name and answer 404."""
    c = admin_client(admin_user)
    assert c.get("/v1/admin/orders", {"format": "csv"}).status_code == 200
    assert c.get("/v1/admin/reports/delivery-times", {"format": "csv"}).status_code == 200
