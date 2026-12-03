"""Room Of Jeans becomes the default brand.

* `branding.brandVersion` is set to "roomofjeans" when it was never saved.
* `branding.storeName` changes from "SmartWear" to "Room Of Jeans" ONLY while it still equals the old default;
  a name an admin typed is never overwritten.

Bumps the row version (the admin form's optimistic lock) when anything changes. The settings cache is
invalidated on the next process start / TTL; `post_migrate` callers can also call settings_service.invalidate().
"""
from django.db import migrations

LEGACY_STORE_NAME = "SmartWear"
NEW_STORE_NAME = "Room Of Jeans"


def forwards(apps, schema_editor):
    Setting = apps.get_model("core", "Setting")
    row = Setting.objects.filter(group="branding").first()
    if row is None:
        # Never saved: the schema defaults (roomofjeans, "Room Of Jeans") already apply.
        return
    value = dict(row.value or {})
    changed = False
    if not value.get("brandVersion"):
        value["brandVersion"] = "roomofjeans"
        changed = True
    if value.get("storeName", LEGACY_STORE_NAME) == LEGACY_STORE_NAME:
        value["storeName"] = NEW_STORE_NAME
        changed = True
    if changed:
        row.value = value
        row.version += 1
        row.save(update_fields=["value", "version", "updated_at"])


def backwards(apps, schema_editor):
    # Data-only and safe to keep: going back leaves the values (the old code ignores brandVersion).
    pass


class Migration(migrations.Migration):
    dependencies = [("core", "0001_initial")]
    operations = [migrations.RunPython(forwards, backwards)]
