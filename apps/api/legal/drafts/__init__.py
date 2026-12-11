"""Seed drafts for the legal documents (M10 §2). Markdown, English and Swahili, with {{placeholders}} filled from
Settings → Legal and Branding when a page is served. They are drafts: have them reviewed by a lawyer in Tanzania
before launch, then edit them in Admin → Settings → Legal and untick "Draft"."""
from __future__ import annotations

from functools import cache
from pathlib import Path

_DIR = Path(__file__).parent


@cache
def draft(slug: str, locale: str) -> str:
    return (_DIR / f"{slug}.{locale}.md").read_text(encoding="utf-8").strip() + "\n"
