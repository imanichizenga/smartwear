from django.db import migrations


def to_menu(apps, schema_editor):
    """The categories move into the Home header's menu: existing category bars switch to style "menu"
    (an admin can bring the inline row back by picking chips or circles)."""
    HomeSection = apps.get_model("marketing", "HomeSection")
    for s in HomeSection.objects.filter(type="category_bar"):
        s.config = {**(s.config or {}), "style": "menu"}
        s.save(update_fields=["config"])


def to_chips(apps, schema_editor):
    HomeSection = apps.get_model("marketing", "HomeSection")
    for s in HomeSection.objects.filter(type="category_bar"):
        s.config = {**(s.config or {}), "style": "chips"}
        s.save(update_fields=["config"])


class Migration(migrations.Migration):
    dependencies = [("marketing", "0004_social_sources")]
    operations = [migrations.RunPython(to_menu, to_chips)]
