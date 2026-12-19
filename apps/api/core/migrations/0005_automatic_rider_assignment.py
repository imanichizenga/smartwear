from django.db import migrations, transaction


def enable_auto(apps, schema_editor):
    setting = apps.get_model("core", "Setting")
    row = setting.objects.filter(group="delivery.dispatch").first()
    if row and row.value.get("mode") in ("manual", "hybrid"):
        row.value = {**row.value, "mode": "auto"}
        row.version += 1
        row.save(update_fields=["value", "version", "updated_at"])

        def invalidate():
            from core.settings_service import CHANNEL, REDIS_KEY, redis_client

            client = redis_client()
            client.delete(REDIS_KEY.format(group=row.group))
            client.publish(CHANNEL, row.group)

        transaction.on_commit(invalidate, robust=True)


class Migration(migrations.Migration):
    dependencies = [("core", "0004_launch_switches")]
    operations = [migrations.RunPython(enable_auto, migrations.RunPython.noop)]
