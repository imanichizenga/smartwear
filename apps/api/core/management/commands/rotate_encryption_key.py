"""Re-encrypt every stored secret with the CURRENT master key (M10 §3, key rotation).

1. Generate a new key and put it FIRST in MASTER_ENCRYPTION_KEY, keeping the old one after a comma:
       MASTER_ENCRYPTION_KEY=k2.<new>,k1.<old>
2. Restart the API and workers (new writes use k2; k1 still decrypts).
3. Run:  manage.py rotate_encryption_key            (idempotent; --dry-run counts only)
4. When it reports 0 left on the old key, remove k1 from MASTER_ENCRYPTION_KEY and restart.

Covers: settings secrets (every group), admin TOTP secrets, rider national IDs and payout details, delivery PINs.
"""
from __future__ import annotations

from django.core.management.base import BaseCommand, CommandError
from django.db import transaction


class Command(BaseCommand):
    help = "Re-encrypt stored secrets with the current MASTER_ENCRYPTION_KEY."

    def add_arguments(self, parser):
        parser.add_argument("--dry-run", action="store_true")

    def handle(self, *args, **o):
        from accounts.models import AdminUser
        from commerce.models import Order
        from core import settings_service
        from core.audit import audit
        from core.crypto import ENC_PREFIX, get_path, is_encrypted, rotate_if_needed, set_path
        from core.models import Setting
        from delivery.models import Rider

        ring = settings_service.key_ring()
        dry = o["dry_run"]
        counts: dict[str, int] = {}

        current = f"{ENC_PREFIX}{ring.current_id}:"

        def stale(v) -> bool:
            return is_encrypted(v) and not str(v).startswith(current)

        try:
            with transaction.atomic():
                for row in Setting.objects.select_for_update():
                    paths = settings_service._secret_paths(row.group)
                    value = dict(row.value or {})
                    hit = 0
                    for p in paths:
                        v = get_path(value, p)
                        if stale(v):
                            set_path(value, p, rotate_if_needed(v, ring))
                            hit += 1
                    if hit:
                        counts["settings"] = counts.get("settings", 0) + hit
                        if not dry:
                            row.value = value
                            row.version += 1
                            row.save(update_fields=["value", "version", "updated_at"])
                            settings_service.invalidate(row.group)
                for model, fields, label in ((AdminUser, ["totp_secret"], "admin_totp"), (Rider, ["national_id", "payout_details"], "rider"), (Order, ["delivery_pin"], "order_pin")):
                    for f in fields:
                        qs = model.objects.exclude(**{f: ""}).exclude(**{f"{f}__startswith": current}).only("pk", f)
                        for obj in qs.iterator(chunk_size=500):
                            v = getattr(obj, f)
                            if not stale(v):
                                continue
                            counts[label] = counts.get(label, 0) + 1
                            if not dry:
                                model.objects.filter(pk=obj.pk).update(**{f: rotate_if_needed(v, ring)})
                if dry:
                    raise _DryRun
        except _DryRun:
            pass
        except Exception as e:
            raise CommandError(f"rotation failed, nothing changed: {e} — is the old key still in MASTER_ENCRYPTION_KEY?") from e
        total = sum(counts.values())
        if not dry and total:
            audit("crypto.rotated", "setting", ring.current_id, meta=counts, actor_type="system")
        verb = "would re-encrypt" if dry else "re-encrypted"
        self.stdout.write(f"{verb} {total} secret(s) with key {ring.current_id}: {counts or 'none left on old keys'}")


class _DryRun(Exception):
    pass
