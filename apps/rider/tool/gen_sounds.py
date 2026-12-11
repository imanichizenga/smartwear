"""Synthesises the Rider app's assignment sounds (original tones, 22.05 kHz mono 16-bit WAV, < 1 s each).

    python3 apps/rider/tool/gen_sounds.py

Writes assets/sounds/{chime,bell,horn}.wav (played in the app, chosen in Admin → Settings → Rider app) and
android/app/src/main/res/raw/job.wav (the "Assignments" notification channel sound; the server names it job.wav).
"""
import math
import struct
import wave
from pathlib import Path

RATE = 22050
ROOT = Path(__file__).resolve().parent.parent


def tone(freqs, dur, decay, partials=(1.0,), attack=0.008):
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, t / attack) * math.exp(-t * decay)
        v = 0.0
        for f in freqs:
            for k, amp in enumerate(partials, start=1):
                v += amp * math.sin(2 * math.pi * f * k * t)
        out.append(v * env / (len(freqs) * sum(partials)))
    return out


def seq(*parts, gap=0.04):
    out = []
    for p in parts:
        out += p + [0.0] * int(RATE * gap)
    return out


def write(path: Path, samples, gain=0.85):
    path.parent.mkdir(parents=True, exist_ok=True)
    peak = max(abs(s) for s in samples) or 1
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(s / peak * gain * 32767)) for s in samples))


chime = seq(tone([1318.5], 0.22, 9, (1, 0.3)), tone([1760.0], 0.45, 6, (1, 0.3)))
bell = tone([880.0, 1108.7], 0.9, 4.5, (1, 0.5, 0.25, 0.12))
horn = seq(tone([392.0, 494.0], 0.16, 3, (1, 0.6, 0.4, 0.3), attack=0.02), tone([392.0, 494.0], 0.3, 3, (1, 0.6, 0.4, 0.3), attack=0.02), gap=0.06)

for name, s in (("chime", chime), ("bell", bell), ("horn", horn)):
    write(ROOT / "assets" / "sounds" / f"{name}.wav", s)
write(ROOT / "android" / "app" / "src" / "main" / "res" / "raw" / "job.wav", chime)
print("sounds written")
