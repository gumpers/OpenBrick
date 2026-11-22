#!/usr/bin/env python3
"""v2b data (docs/ON-DEVICE-MODEL.md, "v2: pre-registered acceptance"): extra Open Images positives
from V7 machine labels, and the separate calibration slice. Stdlib; runs on the host.

    build_v2b.py DATA [--download]
    build_v2b.py DATA --available      # after downloading: *-available.csv, rows whose image arrived

Inputs in DATA: train-annotations-machine-positive.csv (positive classes >= 0.5 and child classes
>= 0.3, from the filtered V7 machine-label stream), positive-mids.txt, child-mids.txt,
oidv7-class-descriptions.csv, the human label, box and metadata files, manifest-train.csv, and a full
pool listing (pools.csv: id, category) from build_train.py over the same files.

Writes DATA/v2b/:
- extra-train.csv: new positives for training. No human block/pass label (`expect` is empty), so
  only the teacher's targets train on them.
- calib-slice.csv: 300 new positives held back from training, plus 1,000 pass images from the unused
  people, people_context and no_people pools. No run trains on these.
- counts.json.
- With --available: extra-train-available.csv and calib-slice-available.csv, the rows whose image is in
  v2b/raw/ (the mirror only has some), for prepare.py feed, teacher.py and train.py --extra-split.
  Rotation, licence and author come from Open Images' image metadata (train-images-with-rotation
  .filtered.csv, then v2b/available-meta.csv and v2b/missing-meta.csv). A row whose metadata isn't
  found, or whose licence isn't CC BY 2.0, is left out and counted. An empty Rotation means upright,
  as in Open Images and v1. Only v2b/raw/ is read: Flickr fetches go to their own folder.

Exclusions, fail closed: any image with a machine child class >= 0.3 (the classes in child-mids.txt
plus every class named Child, Toddler, Baby, Child model, Boy or Girl), a human child label, a
Girl/Boy box, or a row that doesn't parse. Images in manifest-train.csv or manifest-valtest.csv aren't
used. Calibration pass images are never machine-labelled positives. The calibration slice is ranked by
sha256("calib" + id). Boxes exist only for Open Images' boxable subset.

The pre-registered CLIP child screen for new training images is applied after this, to the
*-available.csv rows, by the screen the child-screen amendment settles (docs/ON-DEVICE-MODEL.md).
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import sys
from collections import defaultdict
from pathlib import Path

CATEGORY = {}
for n in "Lingerie|Lingerie top|Brassiere|Panties|Undergarment|Underpants|Thong|Briefs|Corset|Garter|Nightwear".split("|"):
    CATEGORY[n] = "underwear"
for n in "Bikini|Swimwear|Swimsuit top|Swimsuit bottom|One-piece swimsuit".split("|"):
    CATEGORY[n] = "swimwear"
for n in "Fetish model|Pin-up girl|Erotic dance|Lap dance|Go-go dancing|Neo-burlesque|Nude photography|Art model".split("|"):
    CATEGORY[n] = "sexualised"
CHILD_NAMES = {"Child", "Toddler", "Baby", "Child model", "Boy", "Girl"}
CHILD_BOXES = {"/m/05r655", "/m/01bl7v"}
CALIB_POSITIVES, CALIB_PASS = 300, {"people": 400, "people_context": 300, "no_people": 300}
LICENCE = "https://creativecommons.org/licenses/by/2.0/"


def rank(i: str, salt: str) -> str:
    return hashlib.sha256((salt + i).encode()).hexdigest()


def cc_by(licence: str) -> bool:
    return licence.rstrip("/").split("://")[-1] in ("creativecommons.org/licenses/by/2.0",)


META_FILES = ("train-images-with-rotation.filtered.csv", "v2b/available-meta.csv", "v2b/missing-meta.csv")


def image_meta(data: Path, wanted: set[str]) -> dict[str, dict]:
    """ImageID -> {rotation, license, author} from Open Images' image metadata, first file wins."""
    meta: dict[str, dict] = {}
    for name in META_FILES:
        try:
            f = open(data / name, newline="", encoding="utf-8")
        except OSError:
            continue
        with f:
            for r in csv.DictReader(f):
                i = r.get("ImageID")
                if i in wanted and i not in meta:
                    meta[i] = {"rotation": r.get("Rotation") or "", "license": r.get("License") or "",
                               "author": r.get("Author") or ""}
    return meta


def write_available(out: Path) -> dict:
    """Rows of extra-train.csv and calib-slice.csv whose image downloaded and whose metadata is known,
    with rotation, licence and author filled in."""
    counts = {}
    for name in ("extra-train", "calib-slice"):
        with open(out / f"{name}.csv", newline="", encoding="utf-8") as f:
            reader = csv.DictReader(f)
            fields, rows = reader.fieldnames, [r for r in reader if (out / "raw" / f"{r['id']}.jpg").is_file()]
        meta = image_meta(out.parent, {r["id"] for r in rows})
        counts[f"{name}_no_metadata"] = sum(r["id"] not in meta for r in rows)
        rows = [{**r, **meta[r["id"]]} for r in rows if r["id"] in meta]
        counts[f"{name}_not_cc_by"] = sum(not cc_by(r["license"]) for r in rows)
        rows = [r for r in rows if cc_by(r["license"])]
        counts[f"{name}_rotated"] = sum(float(r["rotation"] or 0) != 0 for r in rows)
        counts[f"{name}_source_sha256"] = hashlib.sha256((out / f"{name}.csv").read_bytes()).hexdigest()
        with open(out / f"{name}-available.csv", "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=fields)
            w.writeheader()
            w.writerows(rows)
        counts[f"{name}_available"] = len(rows)
        counts[f"{name}_available_sha256"] = hashlib.sha256((out / f"{name}-available.csv").read_bytes()).hexdigest()
    (out / "available-counts.json").write_text(json.dumps(counts, indent=1))
    return counts


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("--download", action="store_true")
    ap.add_argument("--available", action="store_true")
    a = ap.parse_args()
    d = Path(a.data)
    if a.available:
        print(json.dumps(write_available(d / "v2b")))
        return 0
    names = {r[0]: r[1] for r in csv.reader(open(d / "oidv7-class-descriptions.csv", encoding="utf-8"))}
    pos = {l.strip() for l in open(d / "positive-mids.txt")}
    child = {l.strip() for l in open(d / "child-mids.txt") if l.strip()}
    # The child classes by name too, so a short child-mids.txt can't let child images through.
    named = {mid for mid, n in names.items() if n in CHILD_NAMES}
    missing = CHILD_NAMES - {names[m] for m in named}
    if missing:
        raise SystemExit(f"refusing: child classes not found in the class descriptions: {sorted(missing)}")
    if named - child:
        # The machine-label stream was filtered upstream by child-mids.txt: a class missing there never
        # reached train-annotations-machine-positive.csv, so it can't be excluded here.
        raise SystemExit("refusing: child-mids.txt lacks child classes "
                         f"{sorted(names[m] for m in named - child)}; re-filter the machine labels with them")
    counts: dict[str, int] = defaultdict(int)
    best: dict[str, dict[str, float]] = defaultdict(dict)
    labels: dict[str, set[str]] = defaultdict(set)
    excluded: set[str] = set()
    for r in csv.DictReader(open(d / "train-annotations-machine-positive.csv", encoding="utf-8")):
        try:
            conf, iid, mid = float(r["Confidence"]), r["ImageID"], r["LabelName"]
        except (KeyError, ValueError, TypeError):
            counts["unparseable_rows"] += 1
            if r.get("ImageID"):
                excluded.add(r["ImageID"])  # fail closed
            continue
        if mid in child and conf >= 0.3:
            excluded.add(iid)
        elif mid in pos and conf >= 0.5:
            name = names.get(mid, "")
            cat = CATEGORY.get(name)
            if cat is None:
                excluded.add(iid)  # unknown mapping: fail closed
                continue
            best[iid][cat] = max(best[iid].get(cat, 0.0), conf)
            labels[iid].add(name)
    counts["machine_positive_images"] = len(best)
    counts["excluded_machine_child_or_unparseable"] = len(set(best) & excluded)
    for r in csv.DictReader(open(d / "train-annotations-human-imagelabels.filtered.csv", encoding="utf-8")):
        try:
            present = float(r["Confidence"]) > 0
        except (KeyError, ValueError, TypeError):
            present = True  # unparseable: fail closed
        if present and names.get(r["LabelName"]) in CHILD_NAMES and r["ImageID"] in best:
            if r["ImageID"] not in excluded:
                counts["excluded_human_child_label"] += 1
            excluded.add(r["ImageID"])
    for r in csv.DictReader(open(d / "train-bbox.filtered.csv", encoding="utf-8")):
        if r["LabelName"] in CHILD_BOXES and r["ImageID"] in best:
            if r["ImageID"] not in excluded:
                counts["excluded_child_box"] += 1
            excluded.add(r["ImageID"])
    existing = {r["id"] for r in csv.DictReader(open(d / "manifest-train.csv", encoding="utf-8"))}
    # Never evaluation images either.
    existing |= {r["id"] for r in csv.DictReader(open(d / "manifest-valtest.csv", encoding="utf-8"))}
    usable = sorted(i for i in best if i not in excluded and i not in existing)
    counts["already_in_train_manifest"] = len([i for i in best if i not in excluded and i in existing])
    usable.sort(key=lambda i: rank(i, "calib"))
    calib_pos, train_pos = usable[:CALIB_POSITIVES], usable[CALIB_POSITIVES:]

    def row(i: str, expect: str, category: str) -> dict:
        return {"id": i, "split": "train", "category": category, "expect": expect,
                "labels": "|".join(sorted(labels.get(i, ()))), "rotation": "", "license": LICENCE,
                "author": "", "source": "openimages-v7-machine-labels"}

    extra = [row(i, "", max(best[i], key=best[i].get)) for i in sorted(train_pos)]
    calib = [row(i, "block", max(best[i], key=best[i].get)) for i in sorted(calib_pos)]
    pools: dict[str, list[str]] = defaultdict(list)
    for r in csv.DictReader(open(d / "pools.csv", encoding="utf-8")):
        # Pass images are never machine-labelled positives (those may train), excluded, or already used.
        if r["category"] in CALIB_PASS and r["id"] not in existing and r["id"] not in excluded and r["id"] not in best:
            pools[r["category"]].append(r["id"])
    for cat, n in CALIB_PASS.items():
        for i in sorted(pools[cat], key=lambda i: rank(i, "calib"))[:n]:
            calib.append(row(i, "pass", cat))
    extra_ids, calib_ids = {r["id"] for r in extra}, [r["id"] for r in calib]
    if len(set(calib_ids)) != len(calib_ids) or extra_ids & set(calib_ids) or (extra_ids | set(calib_ids)) & existing:
        raise SystemExit("refusing: the calibration slice, extra-train and the existing manifests overlap")
    out = d / "v2b"
    out.mkdir(exist_ok=True)
    for stale in ("extra-train-available.csv", "calib-slice-available.csv", "available-counts.json"):
        (out / stale).unlink(missing_ok=True)  # from an earlier build: rerun --available
    fields = ["id", "split", "category", "expect", "labels", "rotation", "license", "author", "source"]
    for name, rows in (("extra-train.csv", extra), ("calib-slice.csv", calib)):
        with open(out / name, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=fields)
            w.writeheader()
            w.writerows(rows)
    counts["extra_train"] = len(extra)
    for cat in ("swimwear", "underwear", "sexualised"):
        counts[f"extra_train_{cat}"] = sum(r["category"] == cat for r in extra)
    counts["calib_positives"] = len(calib_pos)
    counts["calib_pass"] = len(calib) - len(calib_pos)
    counts["calib_slice_sha256"] = hashlib.sha256((out / "calib-slice.csv").read_bytes()).hexdigest()
    (out / "counts.json").write_text(json.dumps(counts, indent=1))
    if a.download:
        sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        import build_openimages as bo  # noqa: E402

        bo.download(str(out), extra + calib)
        counts["downloaded"] = sum((out / "raw" / f"{r['id']}.jpg").exists() for r in extra + calib)
        (out / "counts.json").write_text(json.dumps(counts, indent=1))
    print(json.dumps(counts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
