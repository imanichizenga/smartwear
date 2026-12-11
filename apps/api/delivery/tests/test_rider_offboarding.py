"""M10 §2 follow-up: a rider can ask to delete their account. It becomes an offboarding request in Admin → Riders;
personal data is erased once the final payout has settled (or an admin closes it with a reason)."""
import pytest
from django.contrib.gis.geos import Point

from conftest import rider_client
from delivery.models import DeliveryJob, Rider, RiderDocument, RiderLocationPing, RiderPayout, Vehicle
from delivery.services import offboarding, payouts
from delivery.tests.test_payouts import _complete_jobs, order_factory, rider, store  # noqa: F401 - fixtures
from media.models import Media

pytestmark = pytest.mark.django_db


def _profile(r: Rider) -> None:
    photo = Media.objects.create(type="IMAGE", purpose="rider_photo", status="READY", original_key="riders/p.jpg")
    doc = Media.objects.create(type="IMAGE", purpose="rider_document", status="READY", original_key="riders/id.jpg")
    Rider.objects.filter(id=r.id).update(photo=photo, national_id="enc:v1:k1:abc", national_id_last4="1234", licence_number="DL-77", payout_details="enc:v1:k1:xyz", notes="Prefers Kinondoni")
    RiderDocument.objects.create(rider=r, kind="NATIONAL_ID", media=doc, number="1990")
    Vehicle.objects.create(rider=r, type="MOTORBIKE", plate="MC 123 ABC", is_primary=True)
    RiderLocationPing.objects.create(rider=r, location=Point(39.24, -6.77, srid=4326), recorded_at="2026-12-01T08:00:00Z")


def test_request_waits_for_the_final_payout_then_erases(rider, store, order_factory, admin_user, super_client):  # noqa: F811
    _profile(rider)
    _complete_jobs(rider, store, order_factory, [3000, 2500])
    c = rider_client(rider.user)
    r = c.delete("/v1/me")
    assert r.status_code == 200 and r.json()["status"] == "requested"
    rider.refresh_from_db()
    assert rider.status == "OFFBOARDED" and rider.deletion_requested_at and rider.data_erased_at is None
    assert rider.deletion_source == "app"
    # Signed out, and sign-in now explains why.
    assert c.get("/v1/me").status_code == 401

    # Admin → Riders lists it with the balance still owed; closing without paying needs a reason.
    lst = super_client.get("/v1/admin/riders?deletion=requested").json()
    assert lst["counts"]["deletionRequested"] == 1 and lst["items"][0]["deletion"]["unpaid"] == 5500
    bad = super_client.post(f"/v1/admin/riders/{rider.id}/offboarding", {"action": "complete"}, format="json")
    assert bad.status_code == 400

    # The final payout settles → the data is erased.
    payouts.create(rider, amount=None, method="manual", admin=admin_user)
    rider.refresh_from_db()
    assert rider.data_erased_at is not None
    assert (rider.national_id, rider.licence_number, rider.payout_details, rider.notes, rider.photo_id) == ("", "", "", "", None)
    assert not RiderDocument.objects.filter(rider=rider).exists() and not Vehicle.objects.filter(rider=rider).exists()
    assert not RiderLocationPing.objects.filter(rider=rider).exists()
    assert Media.objects.filter(original_key__startswith="riders/", deleted_at__isnull=False).count() == 2
    rider.user.refresh_from_db()
    assert rider.user.deleted_at and rider.user.phone is None and rider.user.name == ""
    # Kept for accounting, anonymised.
    assert DeliveryJob.objects.filter(rider=rider, status="COMPLETED").count() == 2
    p = RiderPayout.objects.get(rider=rider)
    assert p.amount == 5500 and p.recipient_name == "" and (p.recipient_phone == "" or p.recipient_phone.startswith("•••"))
    # And it can't be reactivated.
    assert super_client.patch(f"/v1/admin/riders/{rider.id}", {"status": "ACTIVE"}, format="json").status_code == 409


def test_nothing_owed_erases_at_once_and_active_jobs_block(rider, store, order_factory):  # noqa: F811
    job = DeliveryJob.objects.create(order=order_factory(), rider=rider, status="EN_ROUTE", store=store, pickup=Point(39.28, -6.75, srid=4326), dropoff=Point(39.24, -6.77, srid=4326))
    r = rider_client(rider.user).delete("/v1/me")
    assert r.status_code == 409 and r.json()["code"] == "rider_active_job"
    DeliveryJob.objects.filter(id=job.id).update(status="CANCELLED")
    st = offboarding.request(rider, source="web")
    assert st["erasedAt"] is not None


def test_admin_can_close_without_final_payout_with_a_reason(rider, store, order_factory, super_client):  # noqa: F811
    _complete_jobs(rider, store, order_factory, [4000])
    offboarding.request(rider, source="web")
    r = super_client.post(f"/v1/admin/riders/{rider.id}/offboarding", {"action": "complete", "reason": "Unreachable for 60 days"}, format="json")
    assert r.status_code == 200 and r.json()["deletion"]["erasedAt"]


def test_nightly_sweep_finishes_after_a_payout_settles(rider, store, order_factory, admin_user):  # noqa: F811
    _complete_jobs(rider, store, order_factory, [3000])
    offboarding.request(rider, source="app")
    RiderPayout.objects.create(rider=rider, method="manual", status="COMPLETED", amount=3000, reference="PO-TEST-1")
    assert offboarding.sweep() == 1
