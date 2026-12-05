from django.db import migrations


def forwards(apps, schema_editor):
    """The posts rail now mixes Instagram and Facebook and shows no heading; drop the Instagram-only title."""
    HomeSection = apps.get_model("marketing", "HomeSection")
    HomeSection.objects.filter(type="posts", title="From our Instagram").update(title="Our posts", title_sw="Machapisho yetu")


def backwards(apps, schema_editor):
    HomeSection = apps.get_model("marketing", "HomeSection")
    HomeSection.objects.filter(type="posts", title="Our posts").update(title="From our Instagram", title_sw="Kutoka Instagram yetu")


class Migration(migrations.Migration):
    dependencies = [("marketing", "0006_facebook_source")]
    operations = [migrations.RunPython(forwards, backwards)]
