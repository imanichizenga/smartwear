"""Maps §5 — in-app turn-by-turn: the rider app reports how each leg was navigated (in the app or in Google/Apple
Maps) and the Navigation SDK's arrival. The SDK's arrival is only an extra signal: the server rule still decides,
with half the dwell when the SDK agrees."""
from __future__ import annotations

import pytest

from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import rider_client
from core import settings_service
from delivery.models import DeliveryJob
from delivery.tests.test_dispatch_m3 import Clock, _assigned, _en_route, north_of

pytestmark = pytest.mark.django_db


def test_navigation_mode_is_recorded_per_leg_and_in_app_wins(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, o, jid = _assigned(world, admin_user)
    url = f"/v1/rider/jobs/{jid}/navigation"
    assert rc.post(url, {"event": "started", "mode": "external"}, format="json").json()["navigation"] == {"to_store": "external"}
    assert rc.post(url, {"event": "started", "mode": "in_app"}, format="json").json()["navigation"] == {"to_store": "in_app"}
    # Glancing at Google Maps afterwards does not undo in-app guidance.
    assert rc.post(url, {"event": "started", "mode": "external"}, format="json").json()["navigation"] == {"to_store": "in_app"}
    with django_capture_on_commit_callbacks(execute=True):
        rc.post(f"/v1/rider/jobs/{jid}", {"step": "STARTED"}, format="json")
        rc.post(f"/v1/rider/jobs/{jid}", {"step": "AT_STORE"}, format="json")
        rc.post(f"/v1/rider/jobs/{jid}", {"step": "PICKED_UP", "scan": f"SWPICK:{o['id']}"}, format="json")
    assert rc.post(url, {"event": "started", "mode": "external"}, format="json").json()["navigation"] == {"to_store": "in_app", "to_client": "external"}
    assert rc.post(url, {"event": "teleported", "mode": "in_app"}, format="json").status_code == 400
    assert rc.post(url, {"event": "started", "mode": "carrier-pigeon"}, format="json").status_code == 400


def test_sdk_arrival_alone_never_arrives_far_from_the_door(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    clock = Clock()
    with django_capture_on_commit_callbacks(execute=True):
        clock.fix(world["rider"].id, north_of(MIKOCHENI, 600))
        r = rc.post(f"/v1/rider/jobs/{jid}/navigation", {"event": "arrived", "mode": "in_app"}, format="json")
    assert r.json()["status"] == "EN_ROUTE"
    job = DeliveryJob.objects.get(id=jid)
    assert job.nav_arrived_at is not None and job.inside_since is None


def test_sdk_arrival_halves_the_dwell_inside_the_radius(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, rc, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    dwell = settings_service.get("delivery.dispatch").arrivalDwellSeconds
    clock = Clock()
    rid = world["rider"].id
    with django_capture_on_commit_callbacks(execute=True):
        clock.fix(rid, north_of(MIKOCHENI, 400))
        rc.post(f"/v1/rider/jobs/{jid}/navigation", {"event": "arrived", "mode": "in_app"}, format="json")
        clock.fix(rid, north_of(MIKOCHENI, 20), acc=8, after=90)
        clock.fix(rid, north_of(MIKOCHENI, 15), acc=8, after=dwell / 2)
    assert DeliveryJob.objects.get(id=jid).status == "ARRIVED"


def test_without_the_sdk_the_full_dwell_still_applies(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, _, _, jid = _en_route(world, admin_user, django_capture_on_commit_callbacks)
    dwell = settings_service.get("delivery.dispatch").arrivalDwellSeconds
    clock = Clock()
    rid = world["rider"].id
    with django_capture_on_commit_callbacks(execute=True):
        clock.fix(rid, north_of(MIKOCHENI, 400))
        clock.fix(rid, north_of(MIKOCHENI, 20), acc=8, after=90)
        clock.fix(rid, north_of(MIKOCHENI, 15), acc=8, after=dwell / 2)
    assert DeliveryJob.objects.get(id=jid).status == "EN_ROUTE"


def test_another_riders_job_is_not_found(world, admin_user, django_capture_on_commit_callbacks):  # noqa: F811
    _, _, _, jid = _assigned(world, admin_user)
    other = rider_client(world["customer"])
    assert other.post(f"/v1/rider/jobs/{jid}/navigation", {"event": "started", "mode": "in_app"}, format="json").status_code in (403, 404)


def test_in_app_navigation_settings_are_public():
    cfg = settings_service.public_config()["riderApp"]
    assert cfg["inAppNavigation"] is True and cfg["navigationVoice"] is True
