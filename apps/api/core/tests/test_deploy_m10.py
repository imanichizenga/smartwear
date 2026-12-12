"""M10 §3 — production readiness: liveness/readiness, the admin login rate limit per IP, production refusing to
switch to simulated providers, and launch_check."""
from __future__ import annotations

import pytest
from django.core.management import call_command
from django.core.management.base import CommandError
from django.test import override_settings
from rest_framework.test import APIClient

from core import settings_service
from core.exceptions import ApiError

pytestmark = pytest.mark.django_db


def test_healthz_is_liveness_and_readyz_checks_db_redis_and_migrations():
    c = APIClient()
    r = c.get("/healthz")
    assert r.status_code == 200 and r.json()["ok"] is True
    rd = c.get("/readyz").json()
    assert rd["checks"] == {"database": True, "redis": True, "migrations": True} and rd["ok"] is True


def test_admin_login_is_rate_limited_per_ip(admin_user):
    c = APIClient()
    ip = "203.0.113.9"
    codes = [c.post("/v1/admin/auth/login", {"email": f"nobody{i}@example.com", "password": "x"}, format="json", REMOTE_ADDR=ip).status_code for i in range(21)]
    assert codes[:20] == [401] * 20 and codes[20] == 429
    # Another address is unaffected.
    assert c.post("/v1/admin/auth/login", {"email": "nobody@example.com", "password": "x"}, format="json", REMOTE_ADDR="198.51.100.4").status_code == 401



@override_settings(APP_ENV="production", ALLOW_SIMULATION=False)
def test_production_refuses_to_switch_to_simulation():
    settings_service.update("maps.google", {"provider": "google"})
    with pytest.raises(ApiError, match="ALLOW_SIMULATION"):
        settings_service.update("maps.google", {"provider": "simulation"})
    settings_service.update("push", {"provider": "fcm_apns"})
    with pytest.raises(ApiError):
        settings_service.update("push", {"provider": "sandbox"})


@override_settings(APP_ENV="production", ALLOW_SIMULATION=True)
def test_the_override_allows_it():
    settings_service.update("maps.google", {"provider": "google"})
    settings_service.update("maps.google", {"provider": "simulation"})
    assert settings_service.get("maps.google").provider == "simulation"


def test_staging_may_simulate():
    settings_service.update("maps.google", {"provider": "google"})
    settings_service.update("maps.google", {"provider": "simulation"})


@override_settings(APP_ENV="production", ALLOW_SIMULATION=False, DEBUG=False, ALLOWED_HOSTS=["api.example.com", "localhost"])
def test_launch_check_blocks_simulated_production(capsys):
    with pytest.raises(CommandError):
        call_command("launch_check")
    out = capsys.readouterr().out
    assert "no admin yet" in out


@override_settings(APP_ENV="production", ALLOW_SIMULATION=False, DEBUG=False, ALLOWED_HOSTS=["api.example.com", "localhost"])
def test_launch_check_blocks_simulated_providers(capsys, admin_user):
    with pytest.raises(CommandError):
        call_command("launch_check")
    out = capsys.readouterr().out
    assert "still simulated: maps.google, push" in out and "no admin" not in out


@override_settings(APP_ENV="production", ALLOW_SIMULATION=True, DEBUG=False, ALLOWED_HOSTS=["api.example.com", "localhost"], SECURE_HSTS_SECONDS=86400)
def test_launch_check_passes_with_the_override_and_warns_about_hsts(capsys, admin_user):
    call_command("launch_check")
    out = capsys.readouterr().out
    assert "ready (production)" in out and "HSTS is short" in out


def test_rotate_encryption_key_reencrypts_everything_with_the_new_key(settings, capsys, admin_user):
    import base64
    import os

    from accounts.models import AdminUser
    from core.crypto import ENC_PREFIX, decrypt_secret, encrypt_secret

    old_ring = settings_service.key_ring()
    admin = admin_user
    AdminUser.objects.filter(pk=admin.pk).update(totp_secret=encrypt_secret("JBSWY3DPEHPK3PXP", old_ring))
    new = "k9." + base64.b64encode(os.urandom(32)).decode()
    raw_old = os.environ.get("MASTER_ENCRYPTION_KEY") or settings.MASTER_ENCRYPTION_KEY
    with override_settings(MASTER_ENCRYPTION_KEY=f"{new},{raw_old}"):
        settings_service.key_ring.cache_clear()
        settings_service.invalidate()
        call_command("rotate_encryption_key", "--dry-run")
        assert "would re-encrypt" in capsys.readouterr().out
        admin.refresh_from_db()
        assert not admin.totp_secret.startswith(f"{ENC_PREFIX}k9:")
        call_command("rotate_encryption_key")
        out = capsys.readouterr().out
        assert "re-encrypted" in out and "admin_totp" in out
        admin.refresh_from_db()
        assert admin.totp_secret.startswith(f"{ENC_PREFIX}k9:")
        assert decrypt_secret(admin.totp_secret, settings_service.key_ring()) == "JBSWY3DPEHPK3PXP"
        call_command("rotate_encryption_key")
        assert "none left on old keys" in capsys.readouterr().out
    settings_service.key_ring.cache_clear()
    settings_service.invalidate()
