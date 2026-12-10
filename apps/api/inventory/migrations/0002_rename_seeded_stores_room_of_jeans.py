"""Rebrand: the seeded stores were named "SmartWear …". Rename each one only while it still has its old default
name (matched by seed code and exact name), so stores an owner already renamed are never touched."""
from django.db import migrations

RENAMES = {
    "masaki": ("SmartWear Masaki", "Room Of Jeans · Masaki"),
    "mlimani": ("SmartWear Mlimani City", "Room Of Jeans · Mlimani City"),
    "kariakoo": ("SmartWear Kariakoo", "Room Of Jeans · Kariakoo"),
    "mbezi": ("SmartWear Mbezi Beach", "Room Of Jeans · Mbezi Beach"),
}


def forwards(apps, schema_editor):
    Store = apps.get_model("inventory", "Store")
    for code, (old, new) in RENAMES.items():
        Store.objects.filter(code=code, name=old).update(name=new)


def backwards(apps, schema_editor):
    Store = apps.get_model("inventory", "Store")
    for code, (old, new) in RENAMES.items():
        Store.objects.filter(code=code, name=new).update(name=old)


class Migration(migrations.Migration):
    dependencies = [("inventory", "0001_initial")]
    operations = [migrations.RunPython(forwards, backwards)]
