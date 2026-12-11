"""The five public documents: registry, placeholder filling, Markdown → safe HTML, and who must accept what."""
from __future__ import annotations

import re
from dataclasses import dataclass
from html import escape

import markdown as md

from core import settings_service

DRAFT_NOTICE = {
    "en": "Draft — have this reviewed by a lawyer in Tanzania before launch.",
    "sw": "Rasimu — ipitiwe na mwanasheria nchini Tanzania kabla ya kuzinduliwa.",
}


@dataclass(frozen=True)
class Doc:
    key: str  # field in Settings → Legal
    slug: str  # /legal/<slug> on the web
    title_en: str
    title_sw: str


DOCS: list[Doc] = [
    Doc("privacyPolicy", "privacy", "Privacy Policy", "Sera ya Faragha"),
    Doc("termsOfService", "terms", "Terms of Service", "Masharti ya Huduma"),
    Doc("riderTerms", "rider-terms", "Rider terms", "Masharti ya Wasafirishaji"),
    Doc("deliveryAndReturnsPolicy", "delivery-returns", "Delivery and returns", "Usafirishaji na marejesho"),
    Doc("cookieNotice", "cookies", "Cookie notice", "Taarifa ya vidakuzi"),
]
BY_SLUG = {d.slug: d for d in DOCS}
BY_KEY = {d.key: d for d in DOCS}

#: What each app's users accept (at sign-in, and again when a new version is published).
REQUIRED = {
    "customer": ["termsOfService", "privacyPolicy"],
    "web": ["termsOfService", "privacyPolicy"],
    "rider": ["riderTerms", "privacyPolicy"],
}


def _values() -> dict[str, str]:
    legal = settings_service.get("legal")
    brand = settings_service.get("branding")
    from delivery.tasks import PING_RETENTION_DAYS

    web = (brand.publicWebUrl or "").rstrip("/")
    return {
        "brand": brand.storeName,
        "company": legal.companyName or brand.storeName,
        "address": legal.address or "Tanzania",
        "email": legal.privacyEmail or brand.supportEmail or "—",
        "phone": brand.supportPhone or "—",
        "deleteUrl": f"{web}/account/delete" if web else "/account/delete",
        "pingDays": str(PING_RETENTION_DAYS),
        "chatHours": str(settings_service.get("delivery.dispatch").chatReadOnlyAfterHours),
    }


def fill(text: str, values: dict[str, str] | None = None) -> str:
    v = values or _values()
    return re.sub(r"\{\{(\w+)\}\}", lambda m: v.get(m[1], m[0]), text)


_ALLOWED = {"h2", "h3", "h4", "p", "br", "strong", "em", "ul", "ol", "li", "a", "blockquote", "hr", "table", "thead", "tbody", "tr", "th", "td"}


def to_html(markdown_text: str) -> str:
    """Markdown → HTML, then an allow-list pass: tags in _ALLOWED only, no attributes except safe link hrefs.
    Raw HTML typed into the editor is escaped by the sanitiser, never rendered."""
    from html.parser import HTMLParser

    raw = md.markdown(markdown_text, extensions=["tables", "sane_lists"], output_format="html")
    out: list[str] = []
    hidden = [0]  # inside <script>/<style>: drop the text too

    class P(HTMLParser):
        def handle_starttag(self, tag, attrs):
            if tag in ("script", "style"):
                hidden[0] += 1
                return
            if tag not in _ALLOWED:
                return
            if tag == "a":
                href = (dict(attrs).get("href") or "").strip()
                if href.startswith(("https://", "http://", "/", "mailto:", "tel:", "#")):
                    ext = href.startswith(("https://", "http://"))
                    out.append(f'<a href="{escape(href, quote=True)}"{" rel=\"noopener noreferrer\"" if ext else ""}>')
                    return
                out.append("<a>")
                return
            out.append(f"<{tag}>")

        def handle_endtag(self, tag):
            if tag in ("script", "style"):
                hidden[0] = max(0, hidden[0] - 1)
            elif tag in _ALLOWED and tag not in ("br", "hr"):
                out.append(f"</{tag}>")

        def handle_data(self, data):
            if not hidden[0]:
                out.append(escape(data, quote=False))

    P(convert_charrefs=True).feed(raw)
    return "".join(out)


def public_url(slug: str, locale: str = "en") -> str:
    """The page on the public website (what the apps open). Relative when no website address is set."""
    web = (settings_service.get("branding").publicWebUrl or "").rstrip("/")
    path = "/account/delete" if slug == "delete" else f"/legal/{slug}"
    return f"{web}{path}{'?lang=sw' if locale == 'sw' else ''}"


def document(doc: Doc, locale: str) -> dict:
    d = getattr(settings_service.get("legal"), doc.key)
    sw = locale == "sw" and bool(d.sw.strip())
    text = fill(d.sw if sw else d.en)
    return {
        "key": doc.key,
        "slug": doc.slug,
        "title": doc.title_sw if sw else doc.title_en,
        "locale": "sw" if sw else "en",
        "version": d.version,
        "updatedAt": d.updatedAt,
        "draft": d.draft,
        "draftNotice": DRAFT_NOTICE["sw" if sw else "en"] if d.draft else None,
        "url": public_url(doc.slug, locale),
        "markdown": text,
        "html": to_html(text),
    }


def index(locale: str = "en") -> list[dict]:
    legal = settings_service.get("legal")
    return [
        {"key": d.key, "slug": d.slug, "title": d.title_sw if locale == "sw" else d.title_en, "version": getattr(legal, d.key).version, "updatedAt": getattr(legal, d.key).updatedAt, "draft": getattr(legal, d.key).draft, "url": public_url(d.slug, locale)}
        for d in DOCS
    ]


def status(user, app: str, locale: str = "en") -> dict:
    """What this user has accepted for their app, and what is still to accept (new versions or never accepted)."""
    from .models import LegalAcceptance

    legal = settings_service.get("legal")
    rows = {}
    for a in LegalAcceptance.objects.filter(user=user, document__in=REQUIRED.get(app, REQUIRED["customer"])).order_by("version"):
        rows[a.document] = a.version
    items = []
    for key in REQUIRED.get(app, REQUIRED["customer"]):
        doc, cur = BY_KEY[key], getattr(legal, key).version
        got = rows.get(key)
        items.append({"key": key, "slug": doc.slug, "title": doc.title_sw if locale == "sw" else doc.title_en, "version": cur, "acceptedVersion": got, "pending": got is None or got < cur, "reason": "new" if got is None else ("updated" if got < cur else None), "url": public_url(doc.slug, locale)})
    return {"items": items, "pending": [i for i in items if i["pending"]]}


def accept(user, app: str, keys: list[str] | None = None) -> list[dict]:
    from .models import LegalAcceptance

    legal = settings_service.get("legal")
    allowed = REQUIRED.get(app, REQUIRED["customer"])
    for key in [k for k in (keys or allowed) if k in allowed]:
        LegalAcceptance.objects.get_or_create(user=user, document=key, version=getattr(legal, key).version, defaults={"app": app})
    return status(user, app)["items"]
