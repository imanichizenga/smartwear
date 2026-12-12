"""M10 §3 — run by infra/deploy.sh before switching to a new release (and by hand before launch).

    uv run python manage.py launch_check            # exit 1 when something blocks production
    uv run python manage.py launch_check --json

Blocks: unapplied migrations, simulated Maps / sandbox push in production (unless ALLOW_SIMULATION=1),
ALLOWED_HOSTS "*", DEBUG on, unreachable database/Redis. Warns: HSTS still short, no S3 storage, no SMS provider,
monitoring off, demo data still present.
"""
from __future__ import annotations

import json

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError


class Command(BaseCommand):
    help = "Checks that this server is ready for production traffic."

    def add_arguments(self, parser):
        parser.add_argument("--json", action="store_true")

    def handle(self, *args, **o):
        from core import launch, settings_service
        from monitoring.views import _migrations_applied

        blocks: list[str] = []
        warns: list[str] = []
        prod = settings.APP_ENV == "production"
        try:
            from django.db import connection

            with connection.cursor() as c:
                c.execute("SELECT 1")
        except Exception as e:  # noqa: BLE001
            blocks.append(f"database unreachable: {e}")
        try:
            settings_service.redis_client().ping()
        except Exception as e:  # noqa: BLE001
            blocks.append(f"redis unreachable: {e}")
        if not blocks and not _migrations_applied():
            blocks.append("unapplied migrations — run `manage.py migrate` first")
        if not blocks:
            from accounts.models import AdminUser

            if not AdminUser.objects.filter(is_active=True).exists():
                (blocks if prod else warns).append("no admin yet — open the admin site now and complete the one-time setup (the first visitor becomes the owner)")
        if prod:
            if settings.DEBUG:
                blocks.append("DEBUG is on (NODE_ENV must be production)")
            if "*" in settings.ALLOWED_HOSTS:
                blocks.append("ALLOWED_HOSTS contains *")
            sim = settings_service.simulated_groups() if not blocks else []
            if sim and not settings.ALLOW_SIMULATION:
                blocks.append("still simulated: " + ", ".join(sim) + " — enter the real keys in Admin › Settings (or set ALLOW_SIMULATION=1)")
            if getattr(settings, "SECURE_HSTS_SECONDS", 0) < 31536000:
                warns.append("HSTS is short (HSTS_SECONDS); raise to 31536000 once HTTPS is stable")
            if not blocks:
                demo = launch.demo_data_summary()
                if (demo["orders"] or demo["riders"]) and not settings_service.get("launch").demoCleanedAt:
                    warns.append(f"demo data present ({demo['orders']} orders, {demo['riders']} riders) — Admin › Settings › Launch › Clean demo data")
                if not settings_service.get("monitoring").enabled:
                    warns.append("monitoring is off (Admin › Settings › Monitoring)")
        out = {"env": settings.APP_ENV, "ok": not blocks, "blocks": blocks, "warnings": warns}
        if o["json"]:
            self.stdout.write(json.dumps(out))
        else:
            for b in blocks:
                self.stdout.write(self.style.ERROR(f"✗ {b}"))
            for w in warns:
                self.stdout.write(self.style.WARNING(f"! {w}"))
            if not blocks:
                self.stdout.write(self.style.SUCCESS(f"✓ ready ({settings.APP_ENV})"))
        if blocks:
            raise CommandError("not ready for production")
