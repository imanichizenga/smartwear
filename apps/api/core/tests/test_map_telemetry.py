"""Apps report map loads; Admin → Settings → Google Maps shows the last result per platform."""
import pytest

from conftest import admin_client

pytestmark = pytest.mark.django_db


def test_map_telemetry_round_trip(api, admin_user):
    assert api.post("/v1/telemetry/map", {"platform": "android", "status": "failed", "renderer": "google", "error": "API key not found. Check that <meta-data android:name=\"com.google.android.geo.API_KEY\"> is in the manifest", "appVersion": "1.4.0"}, format="json").status_code == 204
    assert api.post("/v1/telemetry/map", {"platform": "web", "status": "ready", "renderer": "leaflet"}, format="json").status_code == 204
    body = admin_client(admin_user).get("/v1/admin/telemetry/map").json()
    assert body["provider"] == "simulation"
    assert body["platforms"]["android"]["status"] == "failed" and "API key not found" in body["platforms"]["android"]["error"]
    assert body["platforms"]["web"]["renderer"] == "leaflet" and body["platforms"]["ios"] is None


def test_map_telemetry_validates_and_rate_limits(api):
    assert api.post("/v1/telemetry/map", {"platform": "toaster", "status": "ready"}, format="json").status_code == 400
    # 30 reports per 10 min per IP — the rejected one above already counted.
    codes = [api.post("/v1/telemetry/map", {"platform": "ios", "status": "ready"}, format="json").status_code for _ in range(30)]
    assert set(codes[:29]) == {204} and codes[29] == 429
