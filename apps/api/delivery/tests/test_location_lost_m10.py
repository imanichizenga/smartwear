"""M10 §5 — the location watchdog: a rider holding a job with no fix for 60 s is "location lost" (Live operations
problem + one push to the rider per episode); the next fix clears it. Plus: a template added after the admin saved
theirs still sends."""
from __future__ import annotations

from datetime import timedelta
from unittest import mock

import pytest
from django.utils import timezone

from commerce.tests.test_order_lifecycle import world  # noqa: F401 - fixture
from core import settings_service
from delivery import live_ops
from delivery.models import DeliveryJob, Rider
from delivery.services import dispatch
from delivery.tests.test_dispatch_m3 import NEAR_STORE, _assigned

pytestmark = pytest.mark.django_db


def _age(job_id: str, rider: Rider, seconds: int) -> None:
    old = timezone.now() - timedelta(seconds=seconds)
    DeliveryJob.objects.filter(pk=job_id).update(accepted_at=old)
    Rider.objects.filter(pk=rider.pk).update(last_seen_at=old)


def test_silent_rider_is_flagged_once_and_cleared_by_the_next_fix(world, admin_user):  # noqa: F811
    _, rc, _, jid = _assigned(world, admin_user)
    rider = world["rider"]
    with mock.patch("notifications.service.notify") as push, mock.patch.object(dispatch, "broadcast") as bc:
        assert dispatch.location_watchdog() == 0  # fresh fix: nothing to do
        _age(jid, rider, 75)
        assert dispatch.location_watchdog() == 1
        assert dispatch.location_watchdog() == 0  # one push per episode
    assert push.call_count == 1 and push.call_args.args[1] == "rider.location_lost"
    kinds = [c.args[1]["type"] for c in bc.call_args_list]
    assert kinds.count("job.location_lost") == 2  # dispatch + the rider's own room
    job = DeliveryJob.objects.select_related("order", "rider").get(pk=jid)
    assert job.location_lost_at is not None
    assert "location_lost" in live_ops.job_problems(job)

    # The phone talks again: cleared, dispatch told.
    with mock.patch.object(dispatch, "broadcast") as bc:
        r = rc.post("/v1/rider/location", {"points": [{"lat": NEAR_STORE[0], "lng": NEAR_STORE[1], "accuracy": 8}]}, format="json")
        assert r.status_code == 200, r.json()
    assert DeliveryJob.objects.get(pk=jid).location_lost_at is None
    assert any(c.args[1].get("type") == "job.location_recovered" for c in bc.call_args_list)


def test_just_accepted_jobs_get_a_minute_first(world, admin_user):  # noqa: F811
    _, _, _, jid = _assigned(world, admin_user)
    Rider.objects.filter(pk=world["rider"].pk).update(last_seen_at=None)
    DeliveryJob.objects.filter(pk=jid).update(accepted_at=timezone.now() - timedelta(seconds=20))
    assert dispatch.location_watchdog() == 0


def test_watchdog_runs_inside_the_dispatch_beat(world, admin_user):  # noqa: F811
    _, _, _, jid = _assigned(world, admin_user)
    _age(jid, world["rider"], 90)
    with mock.patch("notifications.service.notify"):
        assert dispatch.watchdog()["locationLost"] == 1


def test_a_template_added_after_the_admin_saved_theirs_still_sends():
    from notifications.service import _template

    cfg = settings_service.get("notifications.templates")
    settings_service.update("notifications.templates", {"templates": [t.model_dump() for t in cfg.templates if t.key != "rider.location_lost"]})
    t = _template("rider.location_lost", "push")
    assert t is not None and "location" in t.title.lower()
    # A channel the admin removed on purpose for a key they kept stays off.
    keep = [t.model_dump() for t in cfg.templates if not (t.key == "order.confirmed" and t.channel == "sms")]
    settings_service.update("notifications.templates", {"templates": keep})
    assert _template("order.confirmed", "sms") is None
