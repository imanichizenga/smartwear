from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("inventory", "0003_store_on_site_registration")]
    operations = [
        migrations.AddField(model_name="store", name="deleted_at", field=models.DateTimeField(null=True, blank=True)),
    ]
