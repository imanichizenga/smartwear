"""M10 §2: public legal documents (drafts, placeholders, safe HTML), versioned acceptance per app, and the public
phone + OTP account deletion that the Play Console data-deletion form points to."""
from __future__ import annotations

import re

import httpx
import pytest
import respx

from accounts.models import User
from commerce.models import SavedPlace
from commerce.tests.test_order_lifecycle import MIKOCHENI, world  # noqa: F401 - fixture
from conftest import rider_client, user_client
from core import settings_service
from legal.models import LegalAcceptance

pytestmark = pytest.mark.django_db
SMS = "https://apisms.beem.africa/v1/send"


def _sms_code(api, path: str, phone: str) -> str:
    settings_service.update("sms.beem", {"apiKey": "key-123", "secretKey": "secret-3fA9", "senderId": "ROJ"})
    sent: dict = {}
    with respx.mock:
        respx.post(SMS).mock(side_effect=lambda r: (sent.__setitem__("body", r.read().decode()), httpx.Response(200, json={"successful": True, "code": 100}))[1])
        assert api.post(path, {"phone": phone}, format="json").status_code == 200
    return re.search(r"\b(\d{6})\b", sent["body"]).group(1)


def test_public_documents_are_drafts_filled_in_both_languages(api):
    settings_service.update("branding", {"supportEmail": "hello@roomofjeans.co.tz", "supportPhone": "+255 754 000 111", "publicWebUrl": "https://roomofjeans.co.tz"})
    idx = api.get("/v1/legal").json()["items"]
    assert [d["slug"] for d in idx] == ["privacy", "terms", "rider-terms", "delivery-returns", "cookies"]
    en = api.get("/v1/legal/privacy").json()
    assert en["draft"] is True and "lawyer in Tanzania" in en["draftNotice"]
    assert "Personal Data Protection Act, 2022" in en["markdown"]
    assert "{{" not in en["markdown"]  # placeholders filled
    assert "hello@roomofjeans.co.tz" in en["html"] and "https://roomofjeans.co.tz/account/delete" in en["html"]
    assert "90 days" in en["markdown"] and "48 hours" in en["markdown"]  # the real retention values
    assert "not recorded" in en["markdown"] and "Snippe" in en["markdown"] and "LiveKit" in en["markdown"]
    sw = api.get("/v1/legal/terms", {"locale": "sw"}).json()
    assert sw["locale"] == "sw" and sw["title"] == "Masharti ya Huduma" and "Rasimu" in sw["draftNotice"]
    assert api.get("/v1/legal/nope").status_code == 404


def test_html_is_sanitised(api):
    settings_service.update("legal", {"cookieNotice": {"en": "Hi <script>alert(1)</script> <img src=x onerror=alert(2)> [bad](javascript:alert(3)) [ok](/legal/privacy) **bold**", "draft": False}})
    d = api.get("/v1/legal/cookies").json()
    assert "script" not in d["html"] and "alert" not in d["html"] and "onerror" not in d["html"] and "javascript" not in d["html"]
    assert '<a href="/legal/privacy">ok</a>' in d["html"] and "<strong>bold</strong>" in d["html"]
    assert d["draft"] is False and d["draftNotice"] is None


def test_acceptance_is_versioned_per_app(customer):
    c = user_client(customer)
    st = c.get("/v1/me/legal").json()
    assert {i["key"] for i in st["pending"]} == {"termsOfService", "privacyPolicy"} and st["pending"][0]["reason"] == "new"
    assert c.post("/v1/me/legal", {"app": "web"}, format="json").json()["pending"] == []
    assert LegalAcceptance.objects.filter(user=customer, app="web").count() == 2
    # A new Terms version → pending again, as "updated"; the Privacy Policy stays accepted.
    settings_service.update("legal", {"termsOfService": {"version": 2, "updatedAt": "2027-01-15"}})
    st = c.get("/v1/me/legal").json()
    assert [(i["key"], i["reason"]) for i in st["pending"]] == [("termsOfService", "updated")]
    c.post("/v1/me/legal", {"documents": ["termsOfService"]}, format="json")
    assert c.get("/v1/me/legal").json()["pending"] == []
    assert LegalAcceptance.objects.get(user=customer, document="termsOfService", version=2).app == "customer"


def test_riders_accept_rider_terms(db):
    from delivery.models import Rider

    r = Rider.objects.create(user=User.objects.create(phone="+255754600222", name="Juma"), status="ACTIVE")
    c = rider_client(r.user)
    assert {i["key"] for i in c.get("/v1/me/legal").json()["pending"]} == {"riderTerms", "privacyPolicy"}
    c.post("/v1/me/legal", {"documents": ["termsOfService", "riderTerms", "privacyPolicy"]}, format="json")
    assert set(LegalAcceptance.objects.filter(user=r.user).values_list("document", flat=True)) == {"riderTerms", "privacyPolicy"}  # not the shop terms


def test_sign_in_records_consent(api):
    code = _sms_code(api, "/v1/auth/otp/request", "+255713222333")
    r = api.post("/v1/auth/otp/verify", {"phone": "+255713222333", "code": code, "acceptLegal": True, "client": "web"}, format="json")
    assert r.status_code == 200
    u = User.objects.get(phone="+255713222333")
    assert set(LegalAcceptance.objects.filter(user=u, app="web").values_list("document", flat=True)) == {"termsOfService", "privacyPolicy"}


def test_public_account_deletion_by_phone_and_code(api, customer):
    SavedPlace.objects.create(user=customer, kind="home", label="Home", address="Mikocheni B", location="SRID=4326;POINT(39.24 -6.77)")
    code = _sms_code(api, "/v1/account/delete/request", customer.phone)
    wrong = "000000" if code != "000000" else "111111"
    assert api.post("/v1/account/delete/confirm", {"phone": customer.phone, "code": wrong}, format="json").status_code == 400
    assert User.objects.get(id=customer.id).deleted_at is None
    r = api.post("/v1/account/delete/confirm", {"phone": customer.phone, "code": code}, format="json")
    assert r.json() == {"ok": True, "deleted": True, "status": "deleted", "rider": False}
    customer.refresh_from_db()
    assert customer.deleted_at is not None and customer.phone is None and customer.name == ""
    assert not SavedPlace.objects.filter(user=customer).exists()
    # A login code can't be used to delete, and a number with no account answers the same way.
    code = _sms_code(api, "/v1/account/delete/request", "+255719000000")
    assert api.post("/v1/account/delete/confirm", {"phone": "+255719000000", "code": code}, format="json").json() == {"ok": True, "deleted": False, "status": "none"}


def test_deletion_waits_for_active_orders_then_anonymises_them(world):  # noqa: F811
    from commerce.models import Order

    cust = world["customer"]
    c = user_client(cust)
    c.post("/v1/cart/items", {"variantId": str(world["variant"].id), "qty": 1}, format="json")
    o = c.post("/v1/orders", {"lat": MIKOCHENI[0], "lng": MIKOCHENI[1], "deliveryOptionId": "standard", "deliveryNotes": "Blue gate"}, format="json").json()
    r = c.delete("/v1/me")
    assert r.status_code == 409 and r.json()["code"] == "active_orders"
    Order.objects.filter(id=o["id"]).update(status="DELIVERED")
    assert c.delete("/v1/me").json() == {"ok": True, "status": "deleted"}
    row = Order.objects.get(id=o["id"])
    assert (row.contact_name, row.contact_phone, row.delivery_notes, row.destination) == ("", "", "", None)
    assert row.total > 0 and row.items.exists()  # the accounting record stays


def test_riders_request_deletion_on_the_public_page(api):
    from delivery.models import Rider

    r = Rider.objects.create(user=User.objects.create(phone="+255754600333", name="Asha"), status="ACTIVE")
    code = _sms_code(api, "/v1/account/delete/request", "+255754600333")
    out = api.post("/v1/account/delete/confirm", {"phone": "+255754600333", "code": code}, format="json").json()
    # Nothing owed, no deliveries: erased at once (a rider still owed money gets "requested": see test_rider_offboarding).
    assert out == {"ok": True, "deleted": True, "status": "deleted", "rider": True}
    r.refresh_from_db()
    assert r.deletion_source == "web" and r.data_erased_at is not None


def test_admin_preview_renders_like_the_public_page(super_client):
    r = super_client.post("/v1/admin/legal/preview", {"markdown": "## Hi\n\nWrite to {{email}} or {{emial}}. <script>x</script>"}, format="json").json()
    assert r["html"].startswith("<h2>Hi</h2>") and "script" not in r["html"]
    assert r["unknownPlaceholders"] == ["emial"]


def test_partial_update_keeps_the_draft_text():
    """Publishing a version (version + date only) or saving a blank language never empties the document."""
    from core import settings_service

    settings_service.update("legal", {"termsOfService": {"version": 2, "updatedAt": "2027-01-15", "sw": "  "}})
    d = settings_service.get("legal").termsOfService
    assert d.version == 2
    assert "## " in d.en and "## " in d.sw


def test_index_gives_the_public_urls_the_apps_open(client):
    from core import settings_service

    settings_service.update("branding", {"publicWebUrl": "https://roomofjeans.co.tz/"})
    r = client.get("/v1/legal?locale=sw").json()
    assert r["items"][0]["url"] == "https://roomofjeans.co.tz/legal/privacy?lang=sw"
    assert r["deleteUrl"] == "https://roomofjeans.co.tz/account/delete?lang=sw"
