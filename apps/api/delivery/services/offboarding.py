"""Rider account deletion (M10 §2 follow-up).

A rider can ask to delete their account: in the Rider app (Profile → Delete account) or on the public
/account/delete page. That never deletes on the spot, because the rider may still be owed money and cash records
must stay correct:

1. **Request** — the rider is taken off dispatch (status OFFBOARDED, offline), signed out everywhere, and the
   request shows in Admin → Riders as an offboarding request.
2. **Final payout** — Room Of Jeans pays whatever is still owed (Admin → Rider payouts).
3. **Erase** — once nothing is owed and no payout is pending, personal data is removed: automatically when the
   last payout completes, in the nightly sweep, or from Admin → Riders. An admin may also close it without a final
   payout, with a reason (for example the rider can't be reached).

Kept afterwards, anonymised and only for tax, accounting and disputes: completed deliveries (times, distance,
earnings, cash collected) and payouts (amount, date, reference, the last 3 digits of the number paid). Location
points recorded during a delivery stay with that delivery; all others are deleted.
"""

from __future__ import annotations

from django.db import transaction
from django.utils import timezone

from core.audit import audit
from core.exceptions import ApiError

from ..models import DeliveryJob, Rider, RiderDocument, RiderLocationPing, RiderPayout, Vehicle

ACTIVE_JOB_STATUSES = ("ACCEPTED", "STARTED", "AT_STORE", "PICKED_UP", "EN_ROUTE", "ARRIVED")


def blocker(rider: Rider) -> tuple[str, str] | None:
    if DeliveryJob.objects.filter(rider=rider, status__in=ACTIVE_JOB_STATUSES).exists():
        return ("rider_active_job", "You have a delivery in progress. Finish it first, then ask to delete your account.")
    return None


def state(rider: Rider) -> dict:
    from .payouts import owed

    o = owed(rider)
    return {
        "requestedAt": rider.deletion_requested_at.isoformat() if rider.deletion_requested_at else None,
        "source": rider.deletion_source or None,
        "erasedAt": rider.data_erased_at.isoformat() if rider.data_erased_at else None,
        "unpaid": o["unpaid"],
        "pendingPayouts": o["pending"],
        "ready": o["unpaid"] == 0 and o["pending"] == 0,
    }


def request(rider: Rider, *, source: str, request=None) -> dict:
    """Step 1. Idempotent: asking twice keeps the first date. Erases at once when nothing is owed."""
    from accounts.tokens import revoke_all

    if b := blocker(rider):
        raise ApiError(b[1], status_code=409, code=b[0])
    with transaction.atomic():
        r = Rider.objects.select_for_update().get(id=rider.id)
        if r.deletion_requested_at is None:
            r.deletion_requested_at = timezone.now()
            r.deletion_source = source[:8]
        r.status, r.presence, r.online_since = "OFFBOARDED", "OFFLINE", None
        r.save(update_fields=["deletion_requested_at", "deletion_source", "status", "presence", "online_since"])
    revoke_all(r.user, "account_deletion_requested")
    audit("rider.deletion_requested", "rider", r.id, request=request, user=r.user, meta={"source": source})
    try_complete(r)
    r.refresh_from_db()
    return state(r)


def try_complete(rider: Rider, *, admin=None, force_reason: str = "", request=None) -> bool:
    """Step 3, when allowed: nothing owed and no payout pending (or an admin closes it with a reason)."""
    rider.refresh_from_db()
    if rider.deletion_requested_at is None or rider.data_erased_at is not None:
        return False
    st = state(rider)
    if not st["ready"] and not force_reason:
        return False
    if st["pendingPayouts"]:
        return False  # never erase under a payout that may still complete or fail
    erase(rider, admin=admin, reason=force_reason, request=request)
    return True


def erase(rider: Rider, *, admin=None, reason: str = "", request=None) -> None:
    from accounts import services as account_services

    with transaction.atomic():
        docs = list(RiderDocument.objects.filter(rider=rider).values_list("media_id", flat=True))
        RiderDocument.objects.filter(rider=rider).delete()
        _delete_media(docs + ([rider.photo_id] if rider.photo_id else []))
        Vehicle.objects.filter(rider=rider).delete()
        RiderLocationPing.objects.filter(rider=rider, job__isnull=True).delete()
        for p in RiderPayout.objects.filter(rider=rider).only("id", "recipient_phone"):
            masked = ("•••" + p.recipient_phone[-3:]) if p.recipient_phone else ""
            RiderPayout.objects.filter(id=p.id).update(recipient_phone=masked, recipient_name="", raw={})
        Rider.objects.filter(id=rider.id).update(
            photo=None, national_id="", national_id_last4="", licence_number="", payout_method="", payout_details="",
            notes="", suspended_reason="", last_location=None, last_heading=None, last_speed_mps=None, last_battery=None,
            app_version="", app_platform="", app_push_enabled=None, app_location_permission="",
            status="OFFBOARDED", presence="OFFLINE", data_erased_at=timezone.now(),
        )
        account_services.delete_account(rider.user, request)
    audit("rider.data_erased", "rider", rider.id, request=request, admin=admin, meta={"forced": bool(reason), "reason": reason[:240]} if reason else None)


def _delete_media(ids: list) -> None:
    from media.models import Media

    # Soft delete: media.tasks.cleanup_orphans purges the files from storage after media.orphanCleanupHours.
    ids = [i for i in ids if i]
    if ids:
        Media.objects.filter(id__in=ids, deleted_at__isnull=True).update(deleted_at=timezone.now())


def sweep() -> int:
    """Nightly: finish every request whose last payout has settled since."""
    n = 0
    for r in Rider.objects.filter(deletion_requested_at__isnull=False, data_erased_at__isnull=True):
        n += try_complete(r)
    return n
