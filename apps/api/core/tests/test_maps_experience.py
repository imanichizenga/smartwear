"""Maps §6 — map experience: map IDs per platform in the public config, branded static maps (Maps Static API with our
pins, encoded route and brand style or Static map ID; signed proxy links; the simulation's PNG), static maps on
delivery pushes and admin order rows, and the Live Operations demand heatmap."""
from __future__ import annotations

import io
import json
from datetime import timedelta
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httpx
import pytest
import respx
from django.contrib.gis.geos import Point
from django.test import override_settings
from django.utils import timezone
from PIL import Image

from commerce.services import static_maps
from commerce.tests.test_order_lifecycle import world  # noqa: F401 - fixture
from conftest import admin_client
from core import settings_service
from core.exceptions import ApiError
from core.integrations import google_maps, maps_simulation
from delivery.tests.test_dispatch_m3 import _assigned, _en_route

FIX = Path(__file__).parent / "fixtures" / "google"
FAKE_KEY = "AIzaFAKE-contract-test-key-0000000000000"
PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 32
SPEC = {"w": 600, "h": 300, "dark": False, "markers": [{"kind": "store", "lat": -6.7486, "lng": 39.2789}, {"kind": "client", "lat": -6.77, "lng": 39.242}], "route": "nsmh@{zhnFgT{h@_Xo}@g^w|AwQw|A{TsyA"}


@pytest.fixture
def google(db):
    settings_service.update("maps.google", {"serverApiKey": FAKE_KEY, "provider": "google"})


def _query(req) -> dict[str, list[str]]:
    return parse_qs(urlparse(str(req.url)).query)


# ------------------------------------------------------------------ map IDs


def test_native_map_ids_are_public_and_secrets_are_not(api, db):
    settings_service.update("maps.google", {"mapIdAndroid": "and-123", "mapIdIos": "ios-456", "mapIdStatic": "st-789", "serverApiKey": FAKE_KEY})
    m = api.get("/v1/config/public").json()["maps_google"]
    assert m["mapIdAndroid"] == "and-123" and m["mapIdIos"] == "ios-456"
    assert "serverApiKey" not in m and "mapIdStatic" not in m and "urlSigningSecret" not in m


# ------------------------------------------------------------------ Maps Static API


@respx.mock
def test_static_map_contract_with_brand_style_and_route(google):
    route = respx.get(google_maps.STATICMAP).mock(return_value=httpx.Response(200, content=PNG, headers={"content-type": "image/png"}))
    body, ctype = google_maps.static_map(SPEC)
    q = _query(route.calls[0].request)
    assert body == PNG and ctype == "image/png"
    assert q["size"] == ["600x300"] and q["scale"] == ["2"] and q["key"] == [FAKE_KEY] and "map_id" not in q
    assert q["path"] == [f"color:0x0B0B0CE6|weight:5|enc:{SPEC['route']}"]
    # Local dev has no public HTTPS URL for our pin icons → Google's markers in our colours.
    assert q["markers"] == ["color:0xB8955A|size:mid|-6.748600,39.278900", "color:0x000000|size:mid|-6.770000,39.242000"]
    # The brand JSON style, translated to the Static API's syntax.
    assert q["style"] and all("|" in s or ":" in s for s in q["style"]) and any(s.startswith("feature:poi") for s in q["style"])


@respx.mock
@override_settings(PUBLIC_API_URL="https://api.example.co.tz")
def test_static_map_uses_our_pins_the_static_map_id_and_dark_scheme(google):
    settings_service.update("maps.google", {"mapIdStatic": "st-789"})
    route = respx.get(google_maps.STATICMAP).mock(return_value=httpx.Response(200, content=PNG, headers={"content-type": "image/png"}))
    google_maps.static_map({**SPEC, "dark": True})
    q = _query(route.calls[0].request)
    assert q["map_id"] == ["st-789"] and q["colorscheme"] == ["dark"] and "style" not in q
    assert q["markers"][0] == "anchor:center|icon:https://api.example.co.tz/static/maps/pin-store.png|-6.748600,39.278900"
    assert q["path"][0].startswith("color:0xF5F2ECE6")


@respx.mock
def test_static_map_requests_are_signed_with_the_url_signing_secret(google):
    settings_service.update("maps.google", {"urlSigningSecret": "vNIXE0xscrmjlyV-12Nj_BvUPaw="})
    route = respx.get(google_maps.STATICMAP).mock(return_value=httpx.Response(200, content=PNG, headers={"content-type": "image/png"}))
    google_maps.static_map(SPEC)
    url = str(route.calls[0].request.url)
    pq = url.split("maps.googleapis.com", 1)[1]
    unsigned, sig = pq.rsplit("&signature=", 1)
    assert google_maps.sign_url(unsigned, "vNIXE0xscrmjlyV-12Nj_BvUPaw=").endswith(sig)


@respx.mock
def test_static_map_errors_are_human(google):
    respx.get(google_maps.STATICMAP).mock(return_value=httpx.Response(403, text=(FIX / "staticmap_403.txt").read_text(), headers={"content-type": "text/plain"}))
    with pytest.raises(ApiError) as e:
        google_maps.static_map(SPEC)
    assert "Maps Static API" in e.value.message


def test_style_translation():
    out = google_maps.static_style_params([
        {"featureType": "poi", "stylers": [{"visibility": "off"}]},
        {"elementType": "geometry", "stylers": [{"color": "#F3F1EC"}]},
        {"featureType": "road", "elementType": "labels.icon", "stylers": [{"visibility": "off"}, {"lightness": 20}]},
        {"stylers": []},
    ])
    assert out == ["feature:poi|visibility:off", "element:geometry|color:0xF3F1EC", "feature:road|element:labels.icon|visibility:off|lightness:20"]


@pytest.mark.parametrize("dark", [False, True])
def test_simulation_static_map_is_a_branded_png(db, dark):
    body, ctype = maps_simulation.static_map({**SPEC, "dark": dark})
    img = Image.open(io.BytesIO(body))
    assert ctype == "image/png" and img.size == (1200, 600)  # scale 2, like Google's
    canvas = img.getpixel((2, 2))
    assert (sum(canvas) < 100) == dark
    # Our gold store pin is drawn somewhere.
    assert any(abs(r - 184) < 6 and abs(g - 149) < 6 and abs(b - 90) < 6 for r, g, b in img.convert("RGB").get_flattened_data())


def test_signed_proxy_links(api, db):
    url = static_maps.signed_url(SPEC)
    path = url.split("/v1", 1)[1]
    r = api.get(f"/v1{path}")
    assert r.status_code == 200 and r["Content-Type"] == "image/png" and r.content.startswith(b"\x89PNG")
    tampered = path.replace("&t=", "&t=0")
    assert api.get(f"/v1{tampered}").status_code == 404
    q = parse_qs(urlparse(url).query)
    expired = f"/v1/maps/static?s={q['s'][0]}&exp=1&t={q['t'][0]}"
    assert api.get(expired).status_code == 404
    assert api.get("/v1/maps/static?s=x").status_code == 400


# ------------------------------------------------------------------ static maps where they're used


def test_delivery_pushes_carry_a_static_map(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    from notifications.models import Notification, PushOutbox

    _c, _rc, o, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    on_the_way = Notification.objects.filter(user=world["customer"], data__status="ON_THE_WAY").first()
    assert on_the_way is not None and "/v1/maps/static?" in on_the_way.data["mapImage"]
    spec = static_maps.decode(parse_qs(urlparse(on_the_way.data["mapImage"]).query)["s"][0])
    assert {m["kind"] for m in spec["markers"]} == {"store", "client", "rider"} and spec["dark"] is False
    assert static_maps.decode(parse_qs(urlparse(on_the_way.data["mapImageDark"]).query)["s"][0])["dark"] is True
    pushed = PushOutbox.objects.filter(user=world["customer"], data__status="ON_THE_WAY").first()
    if pushed is not None:  # sandbox records only when the outbox is on
        assert pushed.image == on_the_way.data["mapImage"]
    confirmed = Notification.objects.filter(user=world["customer"], data__status="CONFIRMED").first()
    assert confirmed is None or "mapImage" not in confirmed.data


def test_static_maps_can_be_switched_off(world, admin_user):  # noqa: F811
    settings_service.update("maps.google", {"staticMaps": False})
    _c, _rc, o, _jid = _assigned(world, admin_user)
    row = next(r for r in admin_client(admin_user).get("/v1/admin/orders").json()["items"] if r["id"] == o["id"])
    assert row["mapThumb"] is None


def test_admin_order_rows_have_a_thumbnail(world, admin_user):  # noqa: F811
    _c, _rc, o, _jid = _assigned(world, admin_user)
    row = next(r for r in admin_client(admin_user).get("/v1/admin/orders").json()["items"] if r["id"] == o["id"])
    spec = static_maps.decode(parse_qs(urlparse(row["mapThumb"]).query)["s"][0])
    assert (spec["w"], spec["h"]) == (160, 96) and spec["markers"][0]["kind"] == "store"


# ------------------------------------------------------------------ demand heatmap


def test_demand_heatmap_counts_orders_on_a_grid(world, admin_user):  # noqa: F811
    from commerce.models import Order

    _c, _rc, o, _jid = _assigned(world, admin_user)
    base = Order.objects.get(id=o["id"])
    for k, (lat, lng) in enumerate([(-6.77001, 39.24201), (-6.77003, 39.24204), (-6.7900, 39.2600)]):
        base.pk = None
        base.number = f"RJ-HM-{k}"
        base.share_token = f"hm-{k}-share-token"
        base.destination = Point(lng, lat, srid=4326)
        base.save()
    old = Order.objects.get(number="RJ-HM-2")
    Order.objects.filter(id=old.id).update(placed_at=timezone.now() - timedelta(days=40))
    d = admin_client(admin_user).get("/v1/admin/dispatch/heatmap", {"days": 14}).json()
    assert d["days"] == 14 and d["orders"] == 3 and d["cellMeters"] == 110
    top = d["points"][0]
    assert top == {"lat": -6.77, "lng": 39.242, "weight": 3}
    assert admin_client(admin_user).get("/v1/admin/dispatch/heatmap", {"days": 60}).json()["orders"] == 4
    assert json.dumps(d).count("address") == 0


def test_heatmap_needs_dispatch_access(api, db):
    assert api.get("/v1/admin/dispatch/heatmap").status_code in (401, 403)
