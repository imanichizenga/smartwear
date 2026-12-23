"""Download shared files only from Google's fixed download endpoint."""
import re
import tempfile
import time
from email.message import Message
from urllib.parse import parse_qs, urlsplit

import httpx

from core import settings_service
from core.exceptions import ApiError

from . import storage
from .pipeline import sniff


def drive_id(link):
    try:
        url = urlsplit(link if isinstance(link, str) else "")
        if url.scheme == "https" and url.netloc == "drive.google.com":
            match = re.fullmatch(r"/file/d/([\w-]{10,160})(?:/view|/preview)?/?", url.path, re.ASCII)
            if match:
                return match[1]
            if url.path in ("/open", "/uc"):
                value = parse_qs(url.query).get("id", [""])[0]
                if re.fullmatch(r"[\w-]{10,160}", value, re.ASCII):
                    return value
    except ValueError:
        pass
    raise ApiError.bad_request("Use individual https://drive.google.com/file/d/…/view links.")


def download_shared(media, file_id):
    cfg = settings_service.get("storage.s3")
    params = {"id": file_id, "export": "download", "confirm": "t"}
    started = time.monotonic()
    with tempfile.NamedTemporaryFile() as tmp:
        with httpx.stream("GET", "https://drive.usercontent.google.com/download", params=params,
                          follow_redirects=False, timeout=30, headers={"Accept-Encoding": "identity"}) as response:
            response.raise_for_status()
            chunks = response.iter_bytes(chunk_size=65536)
            first = next(chunks, b"")
            kind = sniff(first[:64])
            if not kind or kind[0] not in ("IMAGE", "VIDEO"):
                raise ValueError("Expected a downloadable image or video")
            media.type, media.content_type = kind
            limit = cfg.maxImageBytes if media.type == "IMAGE" else cfg.maxVideoBytes
            if len(first) > limit or int(response.headers.get("content-length", "0")) > limit:
                raise ValueError("File too large")
            tmp.write(first)
            for chunk in chunks:
                if tmp.tell() + len(chunk) > limit or time.monotonic() - started > 300:
                    raise ValueError("Drive download exceeded limits")
                tmp.write(chunk)
            meta = Message()
            meta["Content-Disposition"] = response.headers.get("content-disposition", "")
            media.original_name = (meta.get_filename() or media.original_name).replace("\x00", "")[:200]
            media.bytes = media.declared_bytes = tmp.tell()
        tmp.flush()
        storage.upload_file(tmp.name, media.original_key, media.content_type, "private, no-store")
    media.status = "UPLOADED"
    media.save(update_fields=["type", "content_type", "original_name", "bytes", "declared_bytes", "status", "updated_at"])
