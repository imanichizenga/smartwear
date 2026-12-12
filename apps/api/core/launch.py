"""M10 §6 — launch switches: the production guard for demo commands, "Clean demo data", the service area,
the order throttle and maintenance mode."""
from __future__ import annotations

import logging
from typing import Any

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction
from django.utils import timezone

from core import settings_service

logger = logging.getLogger("smartwear.launch")

PRODUCTION_FLAG = "--i-know-this-is-production"
DEMO_CUSTOMER_PHONES = ("+255713000999",)


def is_production() -> bool:
    return getattr(settings, "APP_ENV", "development") == "production"


class DemoCommand(BaseCommand):
    """Base for commands that create demo data. They refuse to run when APP_ENV=production unless told
    `--i-know-this-is-production`, so a slip of the keyboard can't fill a live shop with fake orders."""

    def create_parser(self, prog_name, subcommand, **kwargs):
        parser = super().create_parser(prog_name, subcommand, **kwargs)
        parser.add_argument(PRODUCTION_FLAG, action="store_true", dest="i_know_this_is_production", help="Allow this demo command on a production database.")
        return parser

    def execute(self, *args, **options):
        if is_production() and not options.get("i_know_this_is_production"):
            raise CommandError(f"This creates demo data and APP_ENV is production. Re-run with {PRODUCTION_FLAG} if you really mean it.")
        return super().execute(*args, **options)


# ------------------------------------------------------------------ clean demo data


def _demo_users():
    from accounts.models import User
    from catalog.seed.catalog import RIDERS

    phones = [r["phone"] for r in RIDERS] + list(DEMO_CUSTOMER_PHONES)
    return User.objects.filter(phone__in=phones)


def demo_data_summary() -> dict[str, int]:
    from commerce.models import Order
    from delivery.models import Rider
    from social.models import SocialAccount, SocialItem

    users = _demo_users()
    return {
        "customers": users.filter(rider__isnull=True).count(),
        "riders": Rider.objects.filter(user__in=users).count(),
        "orders": Order.objects.filter(user__in=users).count(),
        "socialItems": SocialItem.objects.filter(external_id__startswith="sim-").count(),
        "socialAccounts": SocialAccount.objects.filter(external_id__startswith="sim-").count(),
    }


def clean_demo_data(admin=None) -> dict[str, Any]:
    """One time, for a staging database that becomes production: removes the seeded riders, the demo customer,
    their orders (with deliveries, payments, chats) and simulated social posts. The catalog, stores, zones,
    settings and admins stay: the owner curates those."""
    from commerce.models import Order
    from core.audit import audit
    from delivery.models import Rider, RiderPayout
    from social.models import SocialAccount, SocialItem

    cfg = settings_service.get("launch")
    if cfg.demoCleanedAt:
        raise ValueError(f"Demo data was already cleaned on {cfg.demoCleanedAt[:10]}.")
    before = demo_data_summary()
    with transaction.atomic():
        users = list(_demo_users())
        # Orders take their items, payments, deliveries and chats with them (CASCADE); payouts protect a rider.
        Order.objects.filter(user__in=users).delete()
        riders = Rider.objects.filter(user__in=users)
        RiderPayout.objects.filter(rider__in=riders).delete()
        riders.delete()
        for u in users:
            u.delete()
        SocialItem.objects.filter(external_id__startswith="sim-").delete()
        SocialAccount.objects.filter(external_id__startswith="sim-").delete()
        settings_service.update("launch", {"demoCleanedAt": timezone.now().isoformat()}, admin=admin)
    audit("launch.clean_demo_data", "launch", "demo", admin=admin, before=before)
    logger.warning("Demo data cleaned: %s", before)
    return {"removed": before}


# ------------------------------------------------------------------ checkout switches

ACTIVE_ORDER_STATUSES = ("CONFIRMED", "PREPARING", "READY_FOR_PICKUP", "ASSIGNED", "PICKED_UP", "ON_THE_WAY", "ARRIVED")


def outside_service_area(zone: dict | None) -> bool:
    ids = settings_service.get("launch").serviceAreaZoneIds
    return bool(ids) and (zone is None or str(zone.get("id")) not in {str(i) for i in ids})


def busy() -> bool:
    cap = settings_service.get("launch").maxActiveOrders
    if not cap:
        return False
    from commerce.models import Order

    return Order.objects.filter(status__in=ACTIVE_ORDER_STATUSES).count() >= cap


def maintenance() -> tuple[bool, str, str]:
    f = settings_service.get("features")
    return bool(f.maintenanceMode), f.maintenanceMessage, f.maintenanceMessageSw
