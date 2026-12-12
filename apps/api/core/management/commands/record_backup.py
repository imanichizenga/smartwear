"""Called by infra/scripts/backup.sh after a dump reached S3: records the time so System health shows it and the
monitoring check alerts when backups stop (monitoring.backupMaxAgeHours)."""
from __future__ import annotations

from django.core.management.base import BaseCommand
from django.utils import timezone


class Command(BaseCommand):
    help = "Record a successful database backup (time, size, location)."

    def add_arguments(self, parser):
        parser.add_argument("--uri", default="")
        parser.add_argument("--bytes", type=int, default=0)

    def handle(self, *args, **o):
        from core import settings_service
        from core.audit import audit

        at = timezone.now().isoformat()
        settings_service.update("monitoring", {"lastBackupAt": at})
        audit("backup.completed", "backup", o["uri"][-120:], meta={"bytes": o["bytes"], "at": at}, actor_type="system")
        self.stdout.write(f"recorded backup at {at}")
