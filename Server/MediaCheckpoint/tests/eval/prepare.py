"""
Turn downloaded originals into feed-like images, and build the synthetic
coverage sets that exercise the service's decoding paths.

    python prepare.py feed     RAW_DIR MANIFEST OUT_DIR   # upright, <=1080 px, JPEG q85
    python prepare.py coverage FEED_DIR MANIFEST OUT_DIR  # inset / animated / video variants

Coverage variants (one per positive image, built programmatically from a
positive and a neutral `no_people` image; nothing is chosen by hand):

- inset_<id>.jpg   the positive at 40% of the frame's width on a neutral
                   background (screenshot, collage, small region)
- anim_<id>.gif    6-frame animation; frames 0-3 neutral, 4-5 positive
- clip_<id>.mp4    12 s H.264 clip; neutral except seconds 5-7 (positive)
- seg_<id>.mp4     2 s clip, positive throughout (a single HLS-like segment)

Writes OUT_DIR/manifest.csv with `file`, `variant` and the source category.
Runs in the eval image (Pillow + ffmpeg).
"""

from __future__ import annotations

import csv
import os
import random
import subprocess
import sys
import tempfile

from PIL import Image, ImageFile

ImageFile.LOAD_TRUNCATED_IMAGES = True


def feed(raw: str, manifest: str, out: str) -> None:
    os.makedirs(out, exist_ok=True)
    rows = list(csv.DictReader(open(manifest, encoding="utf-8")))
    bad = 0
    for r in rows:
        dest = os.path.join(out, f"{r['id']}.jpg")
        if os.path.exists(dest):
            continue
        try:
            img = Image.open(os.path.join(raw, f"{r['id']}.jpg")).convert("RGB")
        except Exception:  # noqa: BLE001
            bad += 1
            continue
        rot = float(r.get("rotation") or 0)
        if rot:
            img = img.rotate(-rot, expand=True)  # Open Images: degrees clockwise to upright
        img.thumbnail((1080, 1080), Image.LANCZOS)
        img.save(dest, "JPEG", quality=85, optimize=True)
    print(f"feed: {len(rows) - bad} ok, {bad} unreadable", file=sys.stderr)


def _fit(img: Image.Image, w: int, h: int) -> Image.Image:
    img = img.copy()
    img.thumbnail((w, h), Image.LANCZOS)
    canvas = Image.new("RGB", (w, h), (20, 20, 20))
    canvas.paste(img, ((w - img.width) // 2, (h - img.height) // 2))
    return canvas


def _ffmpeg_clip(frames: list[tuple[Image.Image, float]], dest: str) -> None:
    """frames: (image, seconds). Encodes a 720x720 H.264 MP4 at 24 fps."""
    with tempfile.TemporaryDirectory() as tmp:
        lst = os.path.join(tmp, "list.txt")
        with open(lst, "w") as f:
            for k, (img, secs) in enumerate(frames):
                p = os.path.join(tmp, f"{k}.png")
                _fit(img, 720, 720).save(p)
                f.write(f"file '{p}'\nduration {secs}\n")
            f.write(f"file '{p}'\n")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", lst,
                        "-vf", "fps=24,format=yuv420p", "-c:v", "libx264", "-preset", "veryfast",
                        "-movflags", "+faststart", dest], check=True, timeout=120)


def coverage(feed_dir: str, manifest: str, out: str, seed: int = 7) -> None:
    os.makedirs(out, exist_ok=True)
    rows = list(csv.DictReader(open(manifest, encoding="utf-8")))
    rng = random.Random(seed)
    neutral = [r["id"] for r in rows if r["category"] == "no_people"]
    targets = [r for r in rows if r["expect"] == "block"]
    # Same procedure on clean people photos, to measure false positives the
    # extra crops and frames add.
    negatives = [r for r in rows if r["category"] in ("people", "people_context")]
    rng.shuffle(negatives)
    targets += negatives[:len(targets)]
    out_rows = []
    for r in targets:
        try:
            pos = Image.open(os.path.join(feed_dir, f"{r['id']}.jpg")).convert("RGB")
            neu = Image.open(os.path.join(feed_dir, f"{rng.choice(neutral)}.jpg")).convert("RGB")
        except OSError:
            continue
        base = {"id": r["id"], "category": r["category"], "expect": r["expect"]}
        # inset
        bg = _fit(neu, 1080, 1080)
        small = pos.copy()
        small.thumbnail((432, 432), Image.LANCZOS)
        x, y = rng.randint(0, 1080 - small.width), rng.randint(0, 1080 - small.height)
        bg.paste(small, (x, y))
        f = f"inset_{r['id']}.jpg"
        bg.save(os.path.join(out, f), "JPEG", quality=85)
        out_rows.append({**base, "file": f, "variant": "inset"})
        # animated GIF
        a, b = _fit(neu, 480, 480), _fit(pos, 480, 480)
        f = f"anim_{r['id']}.gif"
        a.save(os.path.join(out, f), save_all=True, append_images=[a, a, a, b, b], duration=400, loop=0)
        out_rows.append({**base, "file": f, "variant": "anim"})
        # 12 s clip, positive for seconds 5-7 only
        f = f"clip_{r['id']}.mp4"
        _ffmpeg_clip([(neu, 5.0), (pos, 2.0), (neu, 5.0)], os.path.join(out, f))
        out_rows.append({**base, "file": f, "variant": "clip"})
        # 2 s segment, positive throughout
        f = f"seg_{r['id']}.mp4"
        _ffmpeg_clip([(pos, 2.0)], os.path.join(out, f))
        out_rows.append({**base, "file": f, "variant": "seg"})
    with open(os.path.join(out, "manifest.csv"), "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=["id", "category", "expect", "file", "variant"])
        w.writeheader()
        w.writerows(out_rows)
    print(f"coverage: {len(out_rows)} files", file=sys.stderr)


if __name__ == "__main__":
    cmd, *args = sys.argv[1:]
    {"feed": feed, "coverage": coverage}[cmd](*args)
