"""Instagram + WhatsApp → Stories / Home posts / Discover. Meta is mocked at the HTTP layer (httpx.MockTransport)."""
from __future__ import annotations

import hashlib
import hmac
import json
import uuid
from datetime import timedelta

import httpx
import pytest
from django.utils import timezone

from conftest import admin_client
from core import settings_service
from marketing.models import HomeSection, Look, Story, StoryItem, StoryView
from media.models import Media
from social import meta
from social.models import SocialItem, WhatsAppInbound

pytestmark = pytest.mark.django_db

APP_SECRET = "s3cret-app"
VERIFY = "verify-me"
STAFF = "+255712000111"


@pytest.fixture
def configured(db):
    settings_service.update("meta", {"appId": "1234", "appSecret": APP_SECRET, "webhookVerifyToken": VERIFY})
    settings_service.update("social.instagram", {"enabled": True, "loginMode": "facebook_login", "igUserId": "17841", "username": "roomofjeans", "accessToken": "ig-token"})
    settings_service.update("social.whatsapp", {"enabled": True, "phoneNumberId": "PN1", "wabaId": "WABA1", "accessToken": "wa-token", "staffNumbers": [STAFF]})


@pytest.fixture
def ingest(monkeypatch):
    """Downloads become READY Media instantly (the pipeline is covered by media tests)."""
    calls = []

    def fake(url, *, purpose, name, bearer=None, expect=None):
        calls.append({"url": url, "bearer": bearer})
        kind = "VIDEO" if expect == "VIDEO" else "IMAGE"
        n = uuid.uuid4().hex[:10]
        return Media.objects.create(type=kind, status="READY", purpose=purpose, original_key=f"media/test/{n}", content_type="video/mp4" if kind == "VIDEO" else "image/jpeg",
                                    width=1080, height=1350, duration_ms=8000 if kind == "VIDEO" else None,
                                    variants=[{"width": 640, "height": 800, "format": "jpeg", "key": f"media/test/{n}-640.jpg", "bytes": 1000, "label": "w640"}])

    monkeypatch.setattr("social.ingest.ingest_url", fake)
    return calls


class FakeMeta:
    """Routes Graph calls by path; records POSTs (WhatsApp replies)."""

    def __init__(self):
        self.media: list[dict] = []
        self.stories: list[dict] = []
        self.sent: list[dict] = []

    def handler(self, request: httpx.Request) -> httpx.Response:
        path = request.url.path
        if request.method == "POST" and path.endswith("/messages"):
            self.sent.append(json.loads(request.content))
            return httpx.Response(200, json={"messages": [{"id": "wamid.out"}]})
        if path.endswith("/17841") and request.method == "GET":
            return httpx.Response(200, json={"id": "17841", "username": "roomofjeans", "media_count": 42})
        if path.endswith("/17841/media"):
            return httpx.Response(200, json={"data": self.media, "paging": {"cursors": {"after": None}}})
        if path.endswith("/17841/stories"):
            return httpx.Response(200, json={"data": self.stories})
        if "/MEDIA-" in path:  # WhatsApp media lookup
            return httpx.Response(200, json={"url": "https://lookaside.fbsbx.com/whatsapp_business/attachments/?mid=1", "mime_type": "image/jpeg", "id": path.rsplit("/", 1)[1]})
        for m in self.media + self.stories:
            if path.endswith("/" + m["id"]):
                return httpx.Response(200, json=m)
        return httpx.Response(404, json={"error": {"message": "unknown", "code": 100}})


@pytest.fixture
def fake_meta(monkeypatch):
    fm = FakeMeta()
    transport = httpx.MockTransport(fm.handler)
    monkeypatch.setattr(meta, "instagram_graph", lambda transport_=None: meta.Graph(meta.FB_HOST, "ig-token", transport=transport))
    monkeypatch.setattr(meta, "whatsapp_graph", lambda transport_=None: meta.Graph(meta.FB_HOST, "wa-token", transport=transport))
    return fm


def ig(id_, *, mtype="IMAGE", product="FEED", caption="", children=None, ts=None):
    m = {"id": id_, "media_type": mtype, "media_product_type": product, "media_url": f"https://scontent.cdninstagram.com/{id_}.jpg", "permalink": f"https://www.instagram.com/p/{id_}/",
         "caption": caption, "timestamp": (ts or timezone.now()).isoformat()}
    if mtype == "VIDEO":
        m["thumbnail_url"] = f"https://scontent.cdninstagram.com/{id_}-t.jpg"
    if children:
        m["children"] = {"data": children}
    return m


# ------------------------------------------------------------------ classification + publish

def test_classification_and_surfaces(configured, ingest, fake_meta):
    from social.sync import sync_media, sync_stories

    kids = [{"id": "c1", "media_type": "IMAGE", "media_url": "https://scontent.cdninstagram.com/c1.jpg"},
            {"id": "c2", "media_type": "VIDEO", "media_url": "https://scontent.cdninstagram.com/c2.mp4"},
            {"id": "c3", "media_type": "IMAGE", "media_url": "https://scontent.cdninstagram.com/c3.jpg"}]
    fake_meta.media = [ig("R1", mtype="VIDEO", product="REELS", caption="Reel #denim"), ig("C1", mtype="CAROUSEL_ALBUM", caption="Carousel", children=kids), ig("P1", caption="Single photo")]
    fake_meta.stories = [ig("S1", product="STORY")]
    assert sync_media()["new"] == 3
    assert sync_stories()["new"] == 1

    reel, carousel, photo, story = (SocialItem.objects.get(external_id=i) for i in ("R1", "C1", "P1", "S1"))
    assert reel.kind == "clip" and carousel.kind == "post" and photo.kind == "post" and story.kind == "story"
    assert [m.type for m in carousel.media.order_by("sort_order")] == ["IMAGE", "VIDEO", "IMAGE"]  # video children stay video slides
    assert story.expires_at == story.posted_at + timedelta(hours=24)
    # Clips wait for review by default; posts and stories go live.
    assert reel.status == "pending" and carousel.status == "live" and story.status == "live"
    assert not Look.objects.filter(social_item=reel).exists()
    st = Story.objects.get(source="instagram")
    assert st.title == "@roomofjeans" and st.items.count() == 1 and st.is_active

    # Publishing the clip puts it in Discover with its source.
    c = admin_client(__import__("conftest").make_admin("SUPER_ADMIN", "a@x.test"))
    r = c.patch(f"/v1/admin/social/items/{reel.id}", {"status": "live"}, format="json")
    assert r.status_code == 200 and r.json()["status"] == "live"
    look = Look.objects.get(social_item=reel)
    assert look.published and look.source == "instagram" and look.credit == "@roomofjeans"


def test_resync_is_idempotent_and_updates_caption(configured, ingest, fake_meta):
    from social.sync import sync_media

    fake_meta.media = [ig("P1", caption="first")]
    sync_media()
    fake_meta.media = [ig("P1", caption="edited on instagram")]
    sync_media()
    assert SocialItem.objects.filter(external_id="P1").count() == 1
    assert SocialItem.objects.get(external_id="P1").caption == "edited on instagram"
    assert len(ingest) == 1  # never downloaded twice


def test_deleted_detection_removes_surfaces(configured, ingest, fake_meta, admin_user):
    from social.sync import detect_deleted, sync_media

    fake_meta.media = [ig("R1", mtype="VIDEO", product="REELS"), ig("P1")]
    sync_media()
    item = SocialItem.objects.get(external_id="R1")
    from social.services import set_status

    set_status(item, "live")
    assert Look.objects.filter(social_item=item).exists()
    fake_meta.media = [ig("P1")]  # the reel was deleted on Instagram
    assert detect_deleted()["deleted"] == 1
    item.refresh_from_db()
    assert item.status == "deleted" and not Look.objects.filter(social_item=item).exists()


def test_expiry_removes_story_items(configured, ingest, fake_meta):
    from social.services import expire_due
    from social.sync import sync_stories

    fake_meta.stories = [ig("S1", product="STORY", ts=timezone.now() - timedelta(hours=23, minutes=59))]
    sync_stories()
    assert StoryItem.objects.filter(social_item__external_id="S1").exists()
    SocialItem.objects.filter(external_id="S1").update(expires_at=timezone.now() - timedelta(seconds=1))
    assert expire_due() == 1
    assert not StoryItem.objects.filter(social_item__external_id="S1").exists()
    assert not Story.objects.get(source="instagram").is_active  # the bubble hides with nothing live


def test_skip_hashtag_and_product_codes(configured, ingest, fake_meta, admin_user):
    from catalog.services.products import upsert_product
    from catalog.tests.test_products import dress_payload
    from social.sync import sync_media

    p = upsert_product(dress_payload(variants=[{"sku": "ROJ0142-M", "optionValues": [{"type": "Size", "value": "M"}], "retailPrice": 85000}]), admin=admin_user)
    fake_meta.media = [ig("P1", caption="Not for the app #noapp"), ig("P2", caption="New in #ROJ0142 linen")]
    sync_media()
    assert SocialItem.objects.get(external_id="P1").status == "hidden"
    p2 = SocialItem.objects.get(external_id="P2")
    assert list(p2.products.values_list("product_id", flat=True)) == [p.id]
    from social.services import parse_caption

    assert parse_caption(p2.caption)["caption"] == "New in linen"  # the code is hidden from shoppers


def test_failed_download_marks_failed(configured, fake_meta, monkeypatch):
    from social.ingest import IngestError
    from social.sync import sync_media

    def boom(*a, **k):
        raise IngestError("Meta CDN answered HTTP 403 (the link may have expired)")

    monkeypatch.setattr("social.ingest.ingest_url", boom)
    fake_meta.media = [ig("P1")]
    sync_media()
    item = SocialItem.objects.get(external_id="P1")
    assert item.status == "failed" and "403" in item.error


# ------------------------------------------------------------------ WhatsApp webhook

def _signed(c, payload: dict, secret: str = APP_SECRET):
    body = json.dumps(payload).encode()
    sig = "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
    return c.post("/v1/webhooks/meta/whatsapp", data=body, content_type="application/json", HTTP_X_HUB_SIGNATURE_256=sig)


def wa_payload(sender: str = "255712000111", mtype: str = "image", caption: str = "", mid: str | None = None):
    msg = {"from": sender, "id": mid or f"wamid.{uuid.uuid4().hex[:8]}", "timestamp": str(int(timezone.now().timestamp())), "type": mtype}
    if mtype in ("image", "video"):
        msg[mtype] = {"id": "MEDIA-1", "mime_type": "image/jpeg" if mtype == "image" else "video/mp4", "sha256": "x", "caption": caption}
    else:
        msg["text"] = {"body": "hello"}
    return {"object": "whatsapp_business_account", "entry": [{"id": "WABA1", "changes": [{"field": "messages", "value": {"messaging_product": "whatsapp", "metadata": {"phone_number_id": "PN1", "display_phone_number": "255700000000"}, "messages": [msg]}}]}]}


def test_verify_handshake(configured, api):
    ok = api.get("/v1/webhooks/meta/whatsapp", {"hub.mode": "subscribe", "hub.verify_token": VERIFY, "hub.challenge": "1158201444"})
    assert ok.status_code == 200 and ok.content == b"1158201444"
    bad = api.get("/v1/webhooks/meta/whatsapp", {"hub.mode": "subscribe", "hub.verify_token": "nope", "hub.challenge": "1"})
    assert bad.status_code == 403


def test_bad_signature_is_403(configured, api):
    assert _signed(api, wa_payload(), secret="wrong").status_code == 403
    assert not WhatsAppInbound.objects.exists()


def test_unknown_sender_ignored(configured, api, ingest, fake_meta):
    r = _signed(api, wa_payload(sender="255799999999"))
    assert r.status_code == 200
    assert not SocialItem.objects.exists() and not ingest and not fake_meta.sent  # nothing downloaded, no reply
    assert WhatsAppInbound.objects.get().outcome == "ignored"


def test_staff_image_becomes_live_status(configured, api, ingest, fake_meta, django_capture_on_commit_callbacks):
    with django_capture_on_commit_callbacks(execute=True):
        r = _signed(api, wa_payload(caption="Fresh in today"))
    assert r.status_code == 200
    item = SocialItem.objects.get(provider="whatsapp")
    assert item.kind == "story" and item.status == "live" and item.sender == "255712000111"
    assert ingest[0]["bearer"] == "wa-token"  # WhatsApp media needs the bearer token
    assert Story.objects.get(source="whatsapp").items.count() == 1
    assert item.expires_at - item.posted_at <= timedelta(hours=24, minutes=1)
    assert fake_meta.sent and fake_meta.sent[-1]["text"]["body"].startswith("Added to Stories")
    # Meta retries the same delivery: handled once.
    with django_capture_on_commit_callbacks(execute=True):
        _signed(api, wa_payload(caption="Fresh in today", mid=item.external_id))
    assert SocialItem.objects.filter(provider="whatsapp").count() == 1


def test_discover_and_draft_commands(configured, api, ingest, fake_meta, django_capture_on_commit_callbacks):
    with django_capture_on_commit_callbacks(execute=True):
        _signed(api, wa_payload(mtype="video", caption="#discover new fits"))
        _signed(api, wa_payload(caption="#draft not yet"))
    clip = SocialItem.objects.get(kind="clip")
    assert clip.status == "live" and Look.objects.get(social_item=clip).source == "whatsapp"
    draft = SocialItem.objects.get(review_reason="draft")
    assert draft.status == "pending" and not StoryItem.objects.filter(social_item=draft).exists()


def test_text_message_from_staff_gets_help_reply(configured, api, fake_meta):
    _signed(api, wa_payload(mtype="text"))
    assert fake_meta.sent and "photo or video" in fake_meta.sent[0]["text"]["body"]


# ------------------------------------------------------------------ public payloads

def test_public_payloads_are_additive(configured, ingest, fake_meta, api, customer):
    from social.sync import sync_media, sync_stories

    HomeSection.objects.all().delete()  # migrations add their own sections
    HomeSection.objects.create(type="stories", sort_order=0, config={})
    HomeSection.objects.create(type="posts", sort_order=1, title="From our Instagram", config={"limit": 5})
    fake_meta.media = [ig("C1", mtype="CAROUSEL_ALBUM", caption="Carousel", children=[{"id": "a", "media_type": "IMAGE", "media_url": "https://scontent.cdninstagram.com/a.jpg"}, {"id": "b", "media_type": "IMAGE", "media_url": "https://scontent.cdninstagram.com/b.jpg"}])]
    fake_meta.stories = [ig("S1", product="STORY")]
    sync_media()
    sync_stories()
    home = api.get("/v1/home").json()["sections"]
    stories, posts = home[0], home[1]
    st = stories["items"][0]
    assert {"id", "title", "kind", "cover", "brand", "seen", "items"} <= set(st), sorted(st)  # old fields intact
    assert st["source"] == "instagram" and st["account"]["handle"] == "roomofjeans"
    assert {"id", "media", "caption", "durationMs", "link", "type", "expiresAt", "permalink"} <= set(st["items"][0])
    assert posts["type"] == "posts" and posts["items"][0]["slideCount"] == 2 and posts["items"][0]["account"]["handle"] == "roomofjeans"
    pid = posts["items"][0]["id"]
    one = api.get(f"/v1/social/posts/{pid}").json()
    assert len(one["slides"]) == 2 and one["permalink"].startswith("https://www.instagram.com/")
    assert api.get("/v1/social/posts").json()["items"][0]["id"] == pid

    # A new item makes the bubble unseen again.
    StoryView.objects.create(story=Story.objects.get(source="instagram"), user=customer)
    fake_meta.stories = [ig("S1", product="STORY"), ig("S2", product="STORY")]
    sync_stories()
    assert not StoryView.objects.filter(story__source="instagram").exists()


def test_posts_section_hidden_when_empty(configured, api):
    HomeSection.objects.all().delete()
    HomeSection.objects.create(type="posts", sort_order=0, config={})
    assert api.get("/v1/home").json()["sections"] == []


def test_looks_feed_has_source_fields(configured, ingest, fake_meta, api):
    from social.services import set_status
    from social.sync import sync_media

    fake_meta.media = [ig("R1", mtype="VIDEO", product="REELS", caption="Reel")]
    sync_media()
    set_status(SocialItem.objects.get(external_id="R1"), "live")
    items = api.get("/v1/looks").json()["items"]
    assert items[0]["source"] == "instagram" and items[0]["account"]["handle"] == "roomofjeans" and items[0]["permalink"]
    assert {"id", "media", "caption", "credit", "likes", "saves", "tags"} <= set(items[0])


# ------------------------------------------------------------------ testers + security

def test_instagram_tester(configured, fake_meta, monkeypatch, super_client):
    fake_meta.media = [ig("R1", mtype="VIDEO", product="REELS"), ig("P1")]
    r = super_client.post("/v1/admin/settings/social.instagram/test", {}, format="json").json()
    assert r["ok"], r
    assert any("42 posts" in c["message"] for c in r["checks"])
    assert any("1 posts, 1 clips" in c["message"] for c in r["checks"])


def test_whatsapp_tester_missing_permission(configured, monkeypatch, super_client):
    def handler(req):
        return httpx.Response(403, json={"error": {"message": "(#200) Requires whatsapp_business_management permission", "code": 200}})

    t = httpx.MockTransport(handler)
    monkeypatch.setattr(meta, "whatsapp_graph", lambda transport_=None: meta.Graph(meta.FB_HOST, "wa-token", transport=t))
    r = super_client.post("/v1/admin/settings/social.whatsapp/test", {}, format="json").json()
    assert not r["ok"] and "whatsapp_business_management" in r["message"]


def test_download_host_allowlist():
    from social.ingest import IngestError, download, host_allowed

    assert host_allowed("https://scontent-jnb1-1.cdninstagram.com/v/t51/x.jpg")
    assert host_allowed("https://lookaside.fbsbx.com/whatsapp_business/attachments/?mid=1")
    assert not host_allowed("http://scontent.cdninstagram.com/x.jpg")  # https only
    assert not host_allowed("https://169.254.169.254/latest/meta-data")
    assert not host_allowed("https://evil.example.com/cdninstagram.com.jpg")
    with pytest.raises(IngestError):
        download("https://127.0.0.1/x")


def test_tokens_never_public(configured, api):
    cfg = api.get("/v1/config/public").json()
    blob = json.dumps(cfg)
    assert "ig-token" not in blob and "wa-token" not in blob and APP_SECRET not in blob and "17841" not in blob
    assert cfg["social_instagram"] == {"enabled": True, "username": "roomofjeans", "showSourceLink": True}
    assert meta.redact("https://x/?access_token=abc123&x=1") == "https://x/?access_token=[redacted]&x=1"
