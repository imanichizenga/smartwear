from __future__ import annotations

from celery import shared_task

#: Location points outside a delivery are deleted after this many days. The Privacy Policy quotes this value.
PING_RETENTION_DAYS = 90


@shared_task(acks_late=True)
def run_dispatch_round(job_id: str) -> dict:
    from .services.dispatch import run_round

    return run_round(job_id)


@shared_task(acks_late=True)
def expire_offers(job_id: str, offer_ids: list[int]) -> None:
    from .services.dispatch import expire

    expire(job_id, offer_ids)


@shared_task
def dispatch_waiting_jobs() -> int:
    from .models import DeliveryJob
    from .services.dispatch import revive_no_rider_jobs, run_round

    n = 0
    for jid in DeliveryJob.objects.filter(status="SEARCHING").values_list("id", flat=True)[:50]:
        run_round(str(jid))
        n += 1
    # A rider just came online: orders that ran out of riders a moment ago get searched again.
    return n + revive_no_rider_jobs()


@shared_task
def replan_rider(rider_id: str) -> dict:
    """Maps §4: re-optimise a rider's stops after their set of jobs changed (delivery/services/batching.py)."""
    from .models import Rider
    from .services.batching import replan

    r = Rider.objects.filter(id=rider_id).first()
    return replan(r) if r else {}


@shared_task
def snap_trip(job_id: str) -> dict:
    """Maps §4: snap a finished trip's pings to roads — clean replays and the distance actually travelled."""
    from .services.trips import snap_job

    return snap_job(job_id)


@shared_task
def dispatch_watchdog() -> dict:
    from .services.dispatch import watchdog

    return watchdog()


@shared_task
def prune_location_pings(days: int | None = None) -> int:
    from datetime import timedelta

    from django.utils import timezone

    from .models import RiderLocationPing

    return RiderLocationPing.objects.filter(recorded_at__lt=timezone.now() - timedelta(days=days or PING_RETENTION_DAYS), job__isnull=True).delete()[0]


@shared_task
def finish_rider_offboarding() -> int:
    """Nightly: erase riders who asked to be deleted once their last payout has settled."""
    from .services import offboarding

    return offboarding.sweep()
