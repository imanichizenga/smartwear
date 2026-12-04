"""Download a Meta media URL into our S3 and run it through the media pipeline.

Instagram/WhatsApp media URLs are temporary CDN links — we always copy the bytes, never hot-link. Only Meta CDN hosts
are fetched (no SSRF), sizes are capped while streaming, and the type is decided by magic bytes, not headers.
"""
from __future__ import annotations

import logging
import os
import tempfile
import uuid
from urllib.parse import urlparse

import httpx

from media import pipeline, storage
from media.models import Media

logger = logging.getLogger("smartwear.social")

ALLOWED_HOST_SUFFIXES = (".cdninstagram.com", ".fbcdn.net", ".fbsbx.com", ".facebook.com", ".instagram.com", ".whatsapp.net")
ALLOWED_HOSTS = {"lookaside.fbsbx.com", "lookaside.instagram.com", "scontent.cdninstagram.com"}
MAX_IMAGE = 25 * 1024 * 1024
MAX_VIDEO = 300 * 1024 * 1024
EXT = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic", "image/avif": "avif", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm"}


class IngestError(Exception):
    pass


def host_allowed(url: str) -> bool:
    try:
        u = urlparse(url)
    except ValueError:
        return False
    host = (u.hostname or "").lower()
    if u.scheme != "https" or not host:
        return False
    return host in ALLOWED_HOSTS or any(host.endswith(s) for s in ALLOWED_HOST_SUFFIXES)


def download(url: str, *, bearer: str | None = None, expect: str | None = None, transport: httpx.BaseTransport | None = None) -> str:
    """Stream to a temp file and return its path. `expect` = IMAGE / VIDEO sets the size cap up front."""
    if not host_allowed(url):
        raise IngestError(f"Refusing to download from {urlparse(url).hostname or 'an unknown host'} (not a Meta CDN)")
    cap = MAX_VIDEO if expect != "IMAGE" else MAX_IMAGE
    fd, path = tempfile.mkstemp(prefix="sw-social-")
    headers = {"Authorization": f"Bearer {bearer}"} if bearer else {}
    try:
        with httpx.Client(timeout=httpx.Timeout(30.0, read=120.0), transport=transport, follow_redirects=False) as c, c.stream("GET", url, headers=headers) as r:
            if r.status_code in (301, 302, 303, 307, 308):
                nxt = r.headers.get("location") or ""
                os.close(fd)
                os.unlink(path)
                if not host_allowed(nxt):
                    raise IngestError("Redirected away from Meta's CDN")
                return download(nxt, bearer=None, expect=expect, transport=transport)
            if r.status_code >= 400:
                raise IngestError(f"Meta CDN answered HTTP {r.status_code} (the link may have expired)")
            declared = int(r.headers.get("content-length") or 0)
            if declared > cap:
                raise IngestError(f"File is too large ({declared // 1_048_576} MB)")
            total = 0
            with os.fdopen(fd, "wb") as f:
                for chunk in r.iter_bytes(1 << 16):
                    total += len(chunk)
                    if total > cap:
                        raise IngestError(f"File is larger than {cap // 1_048_576} MB")
                    f.write(chunk)
        return path
    except httpx.HTTPError as e:
        _rm(path)
        raise IngestError(f"Download failed: {e.__class__.__name__}") from e
    except IngestError:
        _rm(path)
        raise


def _rm(path: str) -> None:
    try:
        os.unlink(path)
    except OSError:
        pass


def store_file(path: str, *, purpose: str, name: str) -> Media:
    """Sniffed type → S3 `uploads/…` → Media(UPLOADED) → pipeline (renditions, ThumbHash, HLS + poster)."""
    with open(path, "rb") as f:
        head = f.read(64)
    sniffed = pipeline.sniff(head)
    if sniffed is None or sniffed[0] not in ("IMAGE", "VIDEO"):
        raise IngestError("Not a photo or video")
    kind, mime = sniffed
    size = os.path.getsize(path)
    if kind == "IMAGE" and size > MAX_IMAGE:
        raise IngestError("Photo is larger than 25 MB")
    mid = uuid.uuid4()
    key = f"{storage.key_prefix()}/uploads/{purpose}/social/{mid}/{name}.{EXT.get(mime, 'bin')}"
    storage.upload_file(path, key, mime, cache_control="private, max-age=0")
    m = Media.objects.create(id=mid, type=kind, status="UPLOADED", purpose=purpose, original_key=key, original_name=f"{name}.{EXT.get(mime, 'bin')}"[:200], content_type=mime, declared_bytes=size)
    try:
        pipeline.process(str(m.id))
    except pipeline.PipelineError as e:
        raise IngestError(f"Could not process the {kind.lower()}: {e}") from e
    m.refresh_from_db()
    return m


def ingest_url(url: str, *, purpose: str, name: str, bearer: str | None = None, expect: str | None = None) -> Media:
    path = download(url, bearer=bearer, expect=expect)
    try:
        return store_file(path, purpose=purpose, name=name)
    finally:
        _rm(path)
