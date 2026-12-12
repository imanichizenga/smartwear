"""Maps §7 — reliability: per-API timeouts, retries with jitter on 429/5xx and network errors, a circuit breaker
that hands the call to the simulation provider (customers can still pin and order) and raises an admin alert,
coalescing of identical concurrent calls, per-API counters for the Maps quality dashboard, and the usage-spike alert.
"""
from __future__ import annotations

import re
import threading
import time
from datetime import UTC, datetime
from pathlib import Path

import httpx
import pytest
import respx

from core import settings_service
from core.integrations import google_maps, maps, maps_simulation
from monitoring import checks, metrics

FAKE_KEY = "AIzaFAKE-reliability-test-key-00000000000"
pytestmark = pytest.mark.django_db


@pytest.fixture(autouse=True)
def clean(monkeypatch):
    r = settings_service.redis_client()

    def wipe():
        for pattern in ("sw:maps:*", "sw:mon:m:maps_*"):
            keys = list(r.scan_iter(pattern))
            if keys:
                r.delete(*keys)

    wipe()
    monkeypatch.setattr(google_maps.time, "sleep", lambda s: None)
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})
    yield
    wipe()


def _today():
    return google_maps.day_stats(datetime.now(UTC).strftime("%Y-%m-%d"))


GEOCODE_OK = {"status": "OK", "results": [{"formatted_address": "Mikocheni B, Dar es Salaam", "address_components": [{"long_name": "Mikocheni", "types": ["sublocality"]}], "place_id": "p1", "geometry": {"location": {"lat": -6.77, "lng": 39.24}}}]}


@respx.mock
def test_a_503_is_retried_and_the_call_succeeds():
    route = respx.get(google_maps.GEOCODE).mock(side_effect=[httpx.Response(503), httpx.Response(200, json=GEOCODE_OK)])
    out = google_maps.reverse_geocode(-6.77, 39.24)
    assert route.call_count == 2 and "Mikocheni" in (out.get("label") or out.get("area") or str(out))
    s = _today()["geocode"]
    assert s["calls"] == 1 and s.get("errors", 0) == 0


@respx.mock
def test_429_honours_retry_after_and_network_errors_are_retried(monkeypatch):
    slept: list[float] = []
    monkeypatch.setattr(google_maps.time, "sleep", slept.append)
    respx.get(google_maps.GEOCODE).mock(side_effect=[httpx.Response(429, headers={"Retry-After": "1"}), httpx.ConnectTimeout("slow"), httpx.Response(200, json=GEOCODE_OK)])
    google_maps.reverse_geocode(-6.77, 39.24)
    assert slept[0] == 1.0 and 0.2 <= slept[1] <= 0.8  # Retry-After, then exponential backoff with jitter


@respx.mock
def test_each_api_has_its_own_timeout():
    seen: dict[str, float] = {}

    def capture(request):
        seen[request.url.host] = request.extensions["timeout"]["read"]
        return httpx.Response(200, json={"routes": []} if "routes" in request.url.host else GEOCODE_OK)

    respx.get(google_maps.GEOCODE).mock(side_effect=capture)
    google_maps.reverse_geocode(-6.77, 39.24)
    assert seen["maps.googleapis.com"] == google_maps.TIMEOUTS["geocode"]


@respx.mock
def test_repeated_transient_failures_open_the_breaker_and_the_simulation_takes_over():
    route = respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(503))
    for _ in range(google_maps.BREAKER_FAILURES):
        with pytest.raises(Exception):  # noqa: B017 — the provider's own plain-language error
            google_maps.reverse_geocode(-6.77, 39.24)
    calls = route.call_count
    assert google_maps.breaker_open("geocode") and _today()["geocode"]["trips"] == 1
    # Open: no request reaches Google; the dispatcher answers from the simulation provider instead.
    with pytest.raises(google_maps.CircuitOpen):
        google_maps.reverse_geocode(-6.77, 39.24)
    out = maps.get().reverse_geocode(-6.77, 39.24)
    assert route.call_count == calls
    assert out == maps_simulation.reverse_geocode(-6.77, 39.24)
    # Other APIs are unaffected.
    assert not google_maps.breaker_open("routes")
    # The admin hears about it (critical), and it resolves once the breaker closes.
    problems = checks.check_maps()
    assert [p.key for p in problems] == ["maps_breaker:geocode"] and problems[0].severity == "critical"
    settings_service.redis_client().delete("sw:maps:cb:geocode")
    assert checks.check_maps() == []


@respx.mock
def test_config_errors_never_trip_the_breaker():
    respx.get(google_maps.GEOCODE).mock(return_value=httpx.Response(403, json={"status": "REQUEST_DENIED", "error_message": "API key not valid"}))
    for _ in range(google_maps.BREAKER_FAILURES + 2):
        with pytest.raises(Exception):  # noqa: B017
            google_maps.reverse_geocode(-6.77, 39.24)
    assert not google_maps.breaker_open("geocode")
    assert _today()["geocode"]["errors"] == google_maps.BREAKER_FAILURES + 2


@respx.mock
def test_a_success_resets_the_failure_count():
    respx.get(google_maps.GEOCODE).mock(side_effect=[httpx.Response(503)] * 9 + [httpx.Response(200, json=GEOCODE_OK)] + [httpx.Response(503)] * 6)
    for _ in range(3):  # 3 calls × 3 tries = 9 failures → 3 failed calls
        with pytest.raises(Exception):  # noqa: B017
            google_maps.reverse_geocode(-6.77, 39.24)
    google_maps.reverse_geocode(-6.77, 39.24)
    for _ in range(2):
        with pytest.raises(Exception):  # noqa: B017
            google_maps.reverse_geocode(-6.77, 39.24)
    assert not google_maps.breaker_open("geocode")


@respx.mock
def test_routes_fall_back_to_the_simulation_while_open():
    settings_service.redis_client().set("sw:maps:cb:routes", "1", ex=60)
    rt = maps.get().route((-6.77, 39.22), (-6.80, 39.28), cache=False)
    assert rt["durationSeconds"] > 0 and rt["distanceMeters"] > 0
    assert not respx.calls


@respx.mock
def test_identical_concurrent_calls_share_one_request():
    def slow(request):
        time.sleep(0.3)
        return httpx.Response(200, json=GEOCODE_OK)

    route = respx.get(google_maps.GEOCODE).mock(side_effect=slow)
    out: list[dict] = []
    ts = [threading.Thread(target=lambda: out.append(google_maps.reverse_geocode(-6.77, 39.24))) for _ in range(4)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    assert len(out) == 4 and all(o == out[0] for o in out)
    assert route.call_count == 1


def test_a_usage_spike_raises_a_warning():
    t = settings_service.get("monitoring").thresholds
    metrics.incr("maps_calls:places", t.mapsSpikeMinCalls + 1)
    keys = [p.key for p in checks.check_maps()]
    assert keys == ["maps_spike:places"]


def test_quiet_traffic_raises_nothing():
    metrics.incr("maps_calls:places", 20)
    assert checks.check_maps() == []


def test_every_field_mask_is_explicit():
    """Maps §7: never `*` in an X-Goog-FieldMask."""
    src = (Path(google_maps.__file__)).read_text()
    masks = re.findall(r'FieldMask"?\s*:\s*([^,}\n]+)', src)
    assert masks and not any('"*"' in m or "'*'" in m for m in masks)
    assert not re.search(r'FIELDS\s*=\s*"\*"', src)
