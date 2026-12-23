from django.db import migrations, models


def copy_home_store(apps, schema_editor):
    Rider = apps.get_model("delivery", "Rider")
    for r in Rider.objects.exclude(home_store=None):
        r.stores.add(r.home_store_id)


class Migration(migrations.Migration):

    dependencies = [
        ("delivery", "0010_location_lost"),
        ("inventory", "0003_store_on_site_registration"),
    ]

    operations = [
        migrations.AddField(
            model_name="rider",
            name="stores",
            field=models.ManyToManyField(blank=True, related_name="assigned_riders", to="inventory.store"),
        ),
        migrations.RunPython(copy_home_store, migrations.RunPython.noop),
    ]
