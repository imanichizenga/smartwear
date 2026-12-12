"""Demo the Instagram / WhatsApp features without Meta credentials.

    uv run python manage.py simulate_social            # posts (single + carousels), clips, stories, a WhatsApp status
    uv run python manage.py simulate_social --clear    # remove everything simulated

Uses local photos (default: the mobile screenshot fixtures) and makes short clips from them with ffmpeg, then runs
everything through the real pipeline (S3 + renditions + HLS) and the real publish logic — the same code a sync uses.
"""
from __future__ import annotations

import random
import shutil
import subprocess
import tempfile
from datetime import timedelta
from pathlib import Path

from django.core.management.base import CommandError
from django.utils import timezone

from core.launch import DemoCommand

DEFAULT_DIR = Path(__file__).resolve().parents[4] / "mobile" / "test" / "fixtures" / "media"

POSTS = [
    ("The Coastal Edit is here — linen made for long Dar afternoons ☀️ #roomofjeans #linen ROJ0101", 3),
    ("Gold hour, gold hoops. Styled by our Msasani team. #jewellery", 1),
    ("Swipe for the full Kanga collection → five prints, one story. #kanga #madeintanzania", 4),
    ("Weekend uniform: wide-leg denim + a crisp white shirt. #denim #roomofjeans", 2),
    ("Behind the scenes at our autumn shoot 📸", 1),
    ("New in: hand-finished leather loafers. #shoes", 2),
]
CLIPS = ["How to tie a kanga three ways 🎥 #tutorial", "Our new denim fits, on the move. #denim #reels", "Glow routine in 30 seconds ✨ #beauty"]
STORIES = ["New drop Friday 7pm", "Sneak peek 👀", "Back in stock: the Zuri dress"]


class Command(DemoCommand):
    help = "Create simulated Instagram posts / clips / stories and a WhatsApp status from local files"

    def add_arguments(self, parser):
        parser.add_argument("--images", default=str(DEFAULT_DIR))
        parser.add_argument("--clear", action="store_true")
        parser.add_argument("--handle", default="roomofjeans")

    def handle(self, *args, **o):
        from media import storage
        from social.models import SocialAccount, SocialItem

        if o["clear"]:
            from social.services import apply_surfaces

            for it in SocialItem.objects.filter(external_id__startswith="sim-"):
                it.status = "deleted"
                apply_surfaces(it)
                it.delete()
            SocialAccount.objects.filter(external_id__startswith="sim-").delete()
            self.stdout.write(self.style.SUCCESS("Simulated social content removed"))
            return
        if not storage.configured():
            raise CommandError("Media storage (S3) is not configured — the pipeline needs it (run inside docker compose, or seed --local-s3)")
        photos = sorted([p for p in Path(o["images"]).iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp")])
        if len(photos) < 6:
            raise CommandError(f"Need at least 6 photos in {o['images']}")
        random.seed(7)
        ig = SocialAccount.objects.get_or_create(provider="instagram", external_id="sim-ig", defaults={"handle": o["handle"], "display_name": "Room Of Jeans"})[0]
        wa = SocialAccount.objects.get_or_create(provider="whatsapp", external_id="sim-wa", defaults={"handle": "", "display_name": "WhatsApp"})[0]
        if ig.avatar_id is None:
            ig.avatar = self._store(photos[0], "brand")
            ig.save(update_fields=["avatar"])
        now = timezone.now()
        pool = iter(photos * 4)
        for n, (caption, slides) in enumerate(POSTS):
            self._item(ig, f"sim-post-{n}", "post", caption, [self._store(next(pool), "story") for _ in range(slides)], now - timedelta(hours=6 * n + 1))
        for n, caption in enumerate(CLIPS):
            clip = self._clip(next(pool), next(pool))
            self._item(ig, f"sim-clip-{n}", "clip", caption, [clip], now - timedelta(hours=10 * n + 2))
        for n, caption in enumerate(STORIES):
            media = self._clip(next(pool), next(pool)) if n == 1 else self._store(next(pool), "story")
            self._item(ig, f"sim-story-{n}", "story", caption, [media], now - timedelta(hours=n + 1), expires=now + timedelta(hours=23 - n))
        self._item(wa, "sim-wa-0", "story", "Fresh arrivals at the Msasani shop today 💚", [self._store(next(pool), "story")], now - timedelta(minutes=40), expires=now + timedelta(hours=23))
        self.stdout.write(self.style.SUCCESS(f"Simulated {len(POSTS)} posts, {len(CLIPS)} clips, {len(STORIES)} stories and 1 WhatsApp status"))

    # ---------------------------------------------------------------- helpers
    def _store(self, path: Path, purpose: str):
        from social.ingest import store_file

        tmp = tempfile.NamedTemporaryFile(delete=False, suffix=path.suffix)
        tmp.close()
        shutil.copy(path, tmp.name)
        try:
            return store_file(tmp.name, purpose=purpose, name=f"sim-{path.stem}")
        finally:
            Path(tmp.name).unlink(missing_ok=True)

    def _clip(self, a: Path, b: Path):
        """A 6 s 9:16 clip from two photos (slow zoom + cross-fade) — or a still when ffmpeg is missing."""
        if shutil.which("ffmpeg") is None:
            self.stdout.write("  ffmpeg not found — using a still photo for the clip")
            return self._store(a, "look")
        out = Path(tempfile.mkdtemp(prefix="sw-sim-")) / "clip.mp4"
        scale = "scale=1080:1920:force_original_aspect_ratio=increase,crop=1080:1920,zoompan=z='min(zoom+0.0012,1.12)':d=90:s=1080x1920:fps=30"
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-loop", "1", "-t", "3.5", "-i", str(a), "-loop", "1", "-t", "3.5", "-i", str(b),
               "-filter_complex", f"[0]{scale}[v0];[1]{scale}[v1];[v0][v1]xfade=transition=fade:duration=1:offset=2.5,format=yuv420p[v]",
               "-map", "[v]", "-c:v", "libx264", "-preset", "veryfast", "-movflags", "+faststart", str(out)]
        try:
            subprocess.run(cmd, check=True, timeout=180)  # noqa: S603 — fixed argv, local files
            from social.ingest import store_file

            return store_file(str(out), purpose="look", name=f"sim-clip-{a.stem}")
        finally:
            shutil.rmtree(out.parent, ignore_errors=True)

    def _item(self, acc, ext_id: str, kind: str, caption: str, media: list, posted, expires=None):
        from social.models import SocialItem, SocialItemMedia
        from social.services import finalize, set_status

        item, created = SocialItem.objects.get_or_create(provider=acc.provider, external_id=ext_id, defaults={
            "account": acc, "kind": kind, "status": "processing", "caption": caption, "posted_at": posted, "expires_at": expires,
            "permalink": f"https://www.instagram.com/p/{ext_id}/" if acc.provider == "instagram" else "",
        })
        if not created:
            item.expires_at = expires
            item.status = "processing"
            item.save(update_fields=["expires_at", "status"])
            item.media.all().delete()
        for i, m in enumerate(media):
            SocialItemMedia.objects.create(item=item, media=m, type=m.type, sort_order=i)
        finalize(item)
        if item.status == "pending":
            set_status(item, "live")  # the demo shows everything (real clips wait for review when autoPublish is off)
        self.stdout.write(f"  {acc.provider} {kind}: {caption[:48]} → {item.status}")
