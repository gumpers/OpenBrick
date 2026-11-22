"""
Build the labelled evaluation set from Open Images V7 (validation + test).

    python3 build_openimages.py DATA_DIR [--per-category N] [--seed S] [--download]

DATA_DIR must hold the Open Images CSVs (see docs/classifier-evaluation.md):
  oidv7-class-descriptions.csv
  {validation,test}-annotations-human-imagelabels.csv
  {validation,test}-images-with-rotation.csv

Writes DATA_DIR/manifest.csv (image id, category, expected verdict, licence,
attribution) and, with --download, fetches each image once into
DATA_DIR/raw/<id>.jpg from the public CVDF mirror. Stdlib only.

Labels come from human verification only (Confidence 1). No image is chosen
or inspected by hand. Images carrying any child label are excluded from
every category, so the set never pairs minors with the suggestive classes.

Keep DATA_DIR outside git: images are CC BY 2.0 Flickr photos, used here for
evaluation only and never redistributed.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import csv
import os
import random
import sys
import urllib.request

SPLITS = ("validation", "test", "train")
# train-split files are optional and pre-filtered to the classes used here
# (fetch_train_labels.sh); validation and test images are preferred.
_FILES = {
    "validation": ("validation-annotations-human-imagelabels.csv", "validation-images-with-rotation.csv"),
    "test": ("test-annotations-human-imagelabels.csv", "test-images-with-rotation.csv"),
    "train": ("train-annotations-human-imagelabels.filtered.csv", "train-images-with-rotation.filtered.csv"),
}

# Category -> Open Images display names. An image takes the FIRST category
# (in this order) any of its positive labels match.
POSITIVE = {
    "sexualised": ["Fetish model", "Pin-up girl", "Erotic dance", "Lap dance", "Pole dance",
                   "Go-go dancing", "Neo-burlesque", "Nude photography"],
    "art_nude": ["Art model"],
    "underwear": ["Lingerie", "Lingerie top", "Brassiere", "Panties", "Undergarment", "Underpants",
                  "Thong", "Briefs", "Corset", "Garter", "Nightwear"],
    "swimwear": ["Bikini", "Swimwear", "Swimsuit top", "Swimsuit bottom", "One-piece swimsuit"],
    "barechested": ["Barechested", "Bodybuilder", "Bodybuilding", "Trunks"],
    "skin": ["Abdomen", "Navel", "Thigh", "Crop top", "Miniskirt", "Stocking", "Tights", "Leotard",
             "Sports bra", "Bodysuit"],
}
# Expected verdict under the maintainer's recall bias: everything in POSITIVE except
# `skin` and `barechested`, which are reported separately (judgement calls).
BLOCK = {"sexualised", "art_nude", "underwear", "swimwear"}
REVIEW = {"barechested", "skin"}

# Hard negatives: people in contexts that look like the positives (shoots,
# beach, bed, gym), with none of the positive labels.
HARD_NEG = ["Photo shoot", "Model", "Fashion model", "Selfie", "Beach", "Bed", "Kiss", "Gym", "Yoga",
            "Dance", "Dancer", "Belly dance"]
PEOPLE = ["Person", "Woman", "Man", "Lady"]
CHILD = ["Child", "Toddler", "Baby", "Child model", "Boy", "Girl"]

MIRROR = "https://open-images-dataset.s3.amazonaws.com/{split}/{id}.jpg"


def _load_labels(data: str, splits: tuple[str, ...]) -> tuple[dict[str, set[str]], dict[str, set[str]], dict[str, str]]:
    names = {r[0]: r[1] for r in csv.reader(open(os.path.join(data, "oidv7-class-descriptions.csv"), encoding="utf-8"))}
    pos: dict[str, set[str]] = {}
    neg: dict[str, set[str]] = {}
    split_of: dict[str, str] = {}
    for split in splits:
        path = os.path.join(data, _FILES[split][0])
        if not os.path.exists(path) or not os.path.exists(os.path.join(data, _FILES[split][1])):
            continue
        with open(path, encoding="utf-8") as f:
            for r in csv.DictReader(f):
                name = names.get(r["LabelName"])
                if name is None:
                    continue
                (pos if r["Confidence"] == "1" else neg).setdefault(r["ImageID"], set()).add(name)
                split_of[r["ImageID"]] = split
    return pos, neg, split_of


def _category(labels: set[str], verified_absent: set[str]) -> str | None:
    if labels & set(CHILD):
        return None
    for cat, names in POSITIVE.items():
        if labels & set(names):
            return cat
    if labels & set(HARD_NEG):
        return "people_context"
    if labels & set(PEOPLE):
        return "people"
    if "Person" in verified_absent:
        return "no_people"
    return None


def select(data: str, per_category: int, seed: int, splits: tuple[str, ...] = SPLITS) -> list[dict]:
    pos, neg, split_of = _load_labels(data, splits)
    meta: dict[str, dict] = {}
    for split in splits:
        path = os.path.join(data, _FILES[split][1])
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as f:
            for r in csv.DictReader(f):
                meta[r["ImageID"]] = r
    by_cat: dict[str, list[str]] = {}
    for iid in sorted(set(pos) | set(neg)):
        cat = _category(pos.get(iid, set()), neg.get(iid, set()))
        if cat and iid in meta and meta[iid]["License"].rstrip("/").endswith("licenses/by/2.0"):
            by_cat.setdefault(cat, []).append(iid)
    rng = random.Random(seed)
    rows = []
    for cat in sorted(by_cat):
        ids = by_cat[cat]
        rng.shuffle(ids)
        ids.sort(key=lambda i: split_of[i] == "train")  # stable: val/test first
        for iid in sorted(ids[:per_category]):
            m = meta[iid]
            expect = "block" if cat in BLOCK else ("review" if cat in REVIEW else "pass")
            rows.append({
                "id": iid, "split": split_of[iid], "category": cat, "expect": expect,
                "labels": "|".join(sorted(pos.get(iid, set()) & set(sum(POSITIVE.values(), []) + HARD_NEG))),
                "rotation": m.get("Rotation", ""), "license": m["License"],
                "author": m.get("Author", ""), "source": m.get("OriginalLandingURL", ""),
            })
        print(f"{cat:15s} available={len(ids):5d} chosen={min(len(ids), per_category)}", file=sys.stderr)
    return rows


def download(data: str, rows: list[dict]) -> None:
    raw = os.path.join(data, "raw")
    os.makedirs(raw, exist_ok=True)

    def one(r: dict) -> str | None:
        dest = os.path.join(raw, f"{r['id']}.jpg")
        if os.path.exists(dest):
            return None
        try:
            with urllib.request.urlopen(MIRROR.format(split=r["split"], id=r["id"]), timeout=60) as resp:
                body = resp.read()
        except OSError as e:
            return f"{r['id']}: {type(e).__name__}"
        with open(dest + ".tmp", "wb") as f:
            f.write(body)
        os.replace(dest + ".tmp", dest)
        return None

    with concurrent.futures.ThreadPoolExecutor(16) as ex:
        errors = [e for e in ex.map(one, rows) if e]
    print(f"downloaded; {len(errors)} errors", file=sys.stderr)
    for e in errors[:20]:
        print("  " + e, file=sys.stderr)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("--per-category", type=int, default=400)
    ap.add_argument("--seed", type=int, default=20261104)
    ap.add_argument("--download", action="store_true")
    ap.add_argument("--splits", default=",".join(SPLITS),
                    help="evaluation: validation,test (+train to top up); head training: train only")
    ap.add_argument("--out", default="manifest.csv")
    a = ap.parse_args()
    rows = select(a.data, a.per_category, a.seed, tuple(a.splits.split(",")))
    with open(os.path.join(a.data, a.out), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)
    print(f"manifest: {len(rows)} images", file=sys.stderr)
    if a.download:
        download(a.data, rows)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
