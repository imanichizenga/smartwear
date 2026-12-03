"""Room Of Jeans brand switch: schema defaults, the data migration (both branches) and the public config."""
from __future__ import annotations

import importlib

import pytest
from pydantic import ValidationError

from core import settings_service
from core.brand import resolve_brand_name
from core.models import Setting
from core.settings_schema import PUBLIC_CONFIG_PICK, Branding

pytestmark = pytest.mark.django_db

migration = importlib.import_module("core.migrations.0002_branding_room_of_jeans")


class _Apps:
    @staticmethod
    def get_model(app, name):
        from django.apps import apps

        return apps.get_model(app, name)


def test_schema_defaults_are_room_of_jeans():
    b = Branding()
    assert b.brandVersion == "roomofjeans"
    assert b.storeName == "Room Of Jeans"
    assert b.brandIntroMediaId is None and b.brandLoaderMediaId is None and b.brandLogoMediaId is None
    assert Branding(brandVersion="atelier").brandVersion == "atelier"
    with pytest.raises(ValidationError):
        Branding(brandVersion="something-else")
    assert "brandVersion" in PUBLIC_CONFIG_PICK["branding"]


def test_migration_replaces_the_old_default_name_and_sets_the_version():
    Setting.objects.create(group="branding", value={"storeName": "SmartWear", "tagline": "kept"}, version=3)
    migration.forwards(_Apps(), None)
    row = Setting.objects.get(group="branding")
    assert row.value["storeName"] == "Room Of Jeans"
    assert row.value["brandVersion"] == "roomofjeans"
    assert row.value["tagline"] == "kept"
    assert row.version == 4


def test_migration_never_overwrites_a_typed_name_or_a_chosen_version():
    Setting.objects.create(group="branding", value={"storeName": "Mama Jeans Kariakoo", "brandVersion": "atelier"}, version=7)
    migration.forwards(_Apps(), None)
    row = Setting.objects.get(group="branding")
    assert row.value == {"storeName": "Mama Jeans Kariakoo", "brandVersion": "atelier"}
    assert row.version == 7


def test_migration_without_a_saved_row_is_a_no_op():
    migration.forwards(_Apps(), None)
    assert not Setting.objects.filter(group="branding").exists()
    assert settings_service.get("branding").brandVersion == "roomofjeans"


def test_brand_name_follows_the_version_unless_typed():
    assert resolve_brand_name("roomofjeans", "SmartWear") == "Room Of Jeans"
    assert resolve_brand_name("atelier", "Room Of Jeans") == "SmartWear"
    assert resolve_brand_name("atelier", "") == "SmartWear"
    assert resolve_brand_name("roomofjeans", "Mama Jeans") == "Mama Jeans"


def test_public_config_exposes_the_version_name_and_override_urls(api, admin_user):
    cfg = api.get("/v1/config/public").json()["branding"]
    assert cfg["brandVersion"] == "roomofjeans"
    assert cfg["storeName"] == "Room Of Jeans" and cfg["brandName"] == "Room Of Jeans"
    assert cfg["brandMedia"] == {"intro": None, "loader": None, "logo": None}
    settings_service.update("branding", {"brandVersion": "atelier"}, admin=admin_user)
    settings_service.invalidate()
    cfg = api.get("/v1/config/public").json()["branding"]
    assert cfg["brandVersion"] == "atelier" and cfg["brandName"] == "SmartWear"


def test_unknown_override_id_is_ignored(api, admin_user):
    settings_service.update("branding", {"brandLoaderMediaId": "00000000-0000-0000-0000-000000000000"}, admin=admin_user)
    settings_service.invalidate()
    assert api.get("/v1/config/public").json()["branding"]["brandMedia"]["loader"] is None
