import pytest

from catalog.tests.test_products import ready_image
from media.models import Media

pytestmark = pytest.mark.django_db


def test_admin_can_rename_and_delete_unused_media(super_client):
    m = ready_image()
    path = f"/v1/media/{m.pk}"
    assert super_client.patch(path, {"originalName": "Blue jeans", "alt": "Denim"}, format="json").status_code == 200
    m.refresh_from_db()
    assert m.original_name == "Blue jeans" and m.alt == "Denim"
    assert super_client.delete(path).status_code == 200
    assert not Media.objects.filter(pk=m.pk, deleted_at=None).exists()


def test_import_validates_entire_batch_and_deduplicates(super_client):
    path = "/v1/admin/media/drive"
    link = "https://drive.google.com/file/d/abcdefgh123456/view?usp=sharing"
    assert super_client.post(path, {"links": [link, "https://example.org/file/d/abcdefgh123456/view"]}, format="json").status_code == 400
    assert not Media.objects.filter(status="PROCESSING").exists()
    assert super_client.post(path, {"links": [link, link]}, format="json").json()["count"] == 1
    assert Media.objects.filter(status="PROCESSING", purpose="product").count() == 1


def test_shared_download_checks_file_type_before_upload(monkeypatch):
    import httpx
    from media import drive

    m = ready_image()
    payloads = [b"<html>Access denied</html>", b"\xff\xd8\xff" + bytes(90)]
    def stream(method, url, **kwargs):
        assert url == "https://drive.usercontent.google.com/download" and not kwargs["follow_redirects"]
        return httpx.Client(transport=httpx.MockTransport(lambda req: httpx.Response(200, content=payloads.pop(0)))).stream(method, url)
    monkeypatch.setattr(drive.httpx, "stream", stream)
    uploads = []
    monkeypatch.setattr(drive.storage, "upload_file", lambda *args: uploads.append(args))
    with pytest.raises(ValueError):
        drive.download_shared(m, "aaaaaaaaaaaa")
    assert not uploads
    drive.download_shared(m, "aaaaaaaaaaaa")
    assert m.status == "UPLOADED" and m.content_type == "image/jpeg" and len(uploads) == 1
