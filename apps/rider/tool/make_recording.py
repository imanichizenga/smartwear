"""Stitch build/recording/f*.png (from `REC=1 flutter test test/recording_test.dart`) into an animated WebP.

    python3 tool/make_recording.py   → docs/screenshots/rider/delivery-recording.webp   (needs Pillow)
"""
import json
import pathlib

from PIL import Image

here = pathlib.Path(__file__).resolve().parent.parent
src = here / "build" / "recording"
out = here.parent.parent / "docs" / "screenshots" / "rider" / "delivery-recording.webp"
frames = sorted(src.glob("f*.png"))
durations = json.loads((src / "durations.json").read_text())
ims = [Image.open(f).convert("RGB") for f in frames]
ims[0].save(out, save_all=True, append_images=ims[1:], duration=durations[: len(ims)], loop=0, quality=72, method=6)
print(f"{len(ims)} frames, {sum(durations) / 1000:.1f} s → {out} ({out.stat().st_size // 1024} KB)")
