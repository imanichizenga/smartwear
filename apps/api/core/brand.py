"""The brand every surface shows (Admin → Settings → Business & branding).

`brandVersion` picks Room Of Jeans (default) or the classic SmartWear Atelier brand. `brand_name()` is the name
used in server-rendered text (SEO titles, notification fallbacks): an admin-typed `storeName` wins; the two
built-in defaults follow the version, so switching versions switches the name too (same rule as
packages/brand/src/version.ts `resolveBrandName`).
"""
from __future__ import annotations

from typing import Any

BRAND_NAMES = {"roomofjeans": "Room Of Jeans", "atelier": "SmartWear"}
OVERRIDE_FIELDS = {"intro": "brandIntroMediaId", "loader": "brandLoaderMediaId", "logo": "brandLogoMediaId"}


def resolve_brand_name(version: str, store_name: str | None) -> str:
    s = (store_name or "").strip()
    if not s or s in BRAND_NAMES.values():
        return BRAND_NAMES.get(version, BRAND_NAMES["roomofjeans"])
    return s


def brand_name() -> str:
    from . import settings_service

    b = settings_service.get("branding")
    return resolve_brand_name(b.brandVersion, b.storeName)  # type: ignore[attr-defined]


def brand_media_urls(branding: dict[str, Any]) -> dict[str, str | None]:
    """Uploaded overrides → URLs of the ORIGINAL files (the image pipeline would flatten an animated WebP)."""
    ids = {k: branding.get(f) for k, f in OVERRIDE_FIELDS.items()}
    out: dict[str, str | None] = {k: None for k in ids}
    wanted = [i for i in ids.values() if i]
    if not wanted:
        return out
    from media.models import Media
    from media.storage import public_url

    try:
        rows = {str(m.id): m for m in Media.objects.filter(id__in=wanted).exclude(status__in=["UPLOADING", "FAILED"])}
    except Exception:  # noqa: BLE001 - a malformed id must never break the public config
        return out
    for k, mid in ids.items():
        m = rows.get(str(mid)) if mid else None
        out[k] = (public_url(m.original_key) or None) if m else None
    return out
