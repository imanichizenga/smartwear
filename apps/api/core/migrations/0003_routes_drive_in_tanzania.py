"""Maps §4: rider routes use DRIVE in Tanzania.

Google doesn't offer TWO_WHEELER routing in Tanzania (developers.google.com/maps/documentation/routes/coverage-two-wheeled,
checked Dec 2026), so every TWO_WHEELER request failed and was retried as DRIVE. A saved `routesTravelMode` of
TWO_WHEELER becomes DRIVE while the region is Tanzania; other regions and other modes are left alone.
"""
from django.db import migrations


def forwards(apps, schema_editor):
    Setting = apps.get_model("core", "Setting")
    row = Setting.objects.filter(group="maps.google").first()
    if row is None:
        return
    value = dict(row.value or {})
    if value.get("routesTravelMode") == "TWO_WHEELER" and str(value.get("regionCode", "tz")).lower() == "tz":
        value["routesTravelMode"] = "DRIVE"
        row.value = value
        row.version = (row.version or 1) + 1
        row.save(update_fields=["value", "version", "updated_at"])


class Migration(migrations.Migration):
    dependencies = [("core", "0002_branding_room_of_jeans")]
    operations = [migrations.RunPython(forwards, migrations.RunPython.noop)]
