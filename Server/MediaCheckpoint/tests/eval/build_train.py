"""
Training set for the linear heads, from the Open Images TRAIN split only
(the evaluation set is validation + test, so no image is in both).

    python3 build_train.py DATA_DIR [--per-class N] [--download]

Inputs in DATA_DIR (see fetch_train_labels.sh and docs/classifier-evaluation.md):
  train-annotations-human-imagelabels.filtered.csv
  train-images-with-rotation.filtered.csv   (licence and attribution)
  train-bbox.filtered.csv                   (human-drawn boxes)

Positives (expect=block): a Brassiere or Swimwear box covering at least
MIN_AREA of the image, or a human-verified underwear/swimwear/fetish label.
Negatives (expect=pass): a prominent adult (Woman/Man/Person box >= 10%)
with no positive box or label; and context scenes (bed, gym, dance, photo
shoot...) with no positive label or box (beaches only where a positive
class was verified absent). Any image with
a child label or a Girl/Boy box is excluded. "Pole dance" is ignored: in the
train split it is mostly fitness and street poles.

Writes DATA_DIR/manifest-train.csv. Stdlib only.
"""

from __future__ import annotations

import argparse
import csv
import os
import random
import sys
from collections import defaultdict

import build_openimages as bo

MIN_AREA = 0.03
BOX_POS = {"/m/01gmv2": "underwear", "/m/01gkx_": "swimwear"}       # Brassiere, Swimwear
BOX_CHILD = {"/m/05r655", "/m/01bl7v"}                               # Girl, Boy
BOX_ADULT = {"/m/03bt1vf", "/m/04yx4", "/m/01g317"}                  # Woman, Man, Person
LABEL_POS = {
    "underwear": ["Lingerie", "Lingerie top", "Brassiere", "Panties", "Undergarment", "Underpants", "Thong",
                  "Briefs", "Corset", "Garter", "Nightwear"],
    "swimwear": ["Bikini", "Swimwear", "Swimsuit top", "Swimsuit bottom", "One-piece swimsuit"],
    "sexualised": ["Fetish model", "Pin-up girl", "Erotic dance", "Lap dance", "Go-go dancing", "Neo-burlesque",
                   "Nude photography", "Art model"],
}
ABSENT_CHECK = {"Swimwear", "Brassiere", "Undergarment", "Bikini", "Lingerie"}
CONTEXT = set(bo.HARD_NEG)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("--per-class", type=int, default=2500)
    ap.add_argument("--seed", type=int, default=11)
    ap.add_argument("--download", action="store_true")
    a = ap.parse_args()
    d = a.data
    names = {r[0]: r[1] for r in csv.reader(open(os.path.join(d, "oidv7-class-descriptions.csv"), encoding="utf-8"))}
    pos_l: dict[str, set[str]] = defaultdict(set)
    neg_l: dict[str, set[str]] = defaultdict(set)
    for r in csv.DictReader(open(os.path.join(d, "train-annotations-human-imagelabels.filtered.csv"), encoding="utf-8")):
        n = names.get(r["LabelName"], "")
        (pos_l if r["Confidence"] == "1" else neg_l)[r["ImageID"]].add(n)
    box_pos: dict[str, str] = {}
    adult_area: dict[str, float] = defaultdict(float)
    child_box: set[str] = set()
    any_pos_box: set[str] = set()
    for r in csv.DictReader(open(os.path.join(d, "train-bbox.filtered.csv"), encoding="utf-8")):
        iid, lab = r["ImageID"], r["LabelName"]
        area = (float(r["XMax"]) - float(r["XMin"])) * (float(r["YMax"]) - float(r["YMin"]))
        if lab in BOX_CHILD:
            child_box.add(iid)
        elif lab in BOX_POS:
            any_pos_box.add(iid)
            if area >= MIN_AREA:
                box_pos.setdefault(iid, BOX_POS[lab])
        elif lab in BOX_ADULT:
            adult_area[iid] = max(adult_area[iid], area)
    # Optional: Person/Woman/Man labels (fetch_train_labels.sh --person) for
    # "no people" negatives: Person verified absent, no other person label.
    no_person: set[str] = set()
    pfile = os.path.join(d, "train-annotations-person.filtered.csv")
    if os.path.exists(pfile):
        present: set[str] = set()
        absent: set[str] = set()
        for r in csv.DictReader(open(pfile, encoding="utf-8")):
            if r["Confidence"] == "1":
                present.add(r["ImageID"])  # any of Person / Woman / Man
            elif r["LabelName"] == "/m/01g317":
                absent.add(r["ImageID"])
        no_person = absent - present - set(adult_area) - child_box
    meta = {}
    for r in csv.DictReader(open(os.path.join(d, "train-images-with-rotation.filtered.csv"), encoding="utf-8")):
        if r["License"].rstrip("/").endswith("licenses/by/2.0"):
            meta[r["ImageID"]] = r
    child_labels = set(bo.CHILD)
    all_pos_labels = set(sum(LABEL_POS.values(), []))
    pools: dict[str, list[str]] = defaultdict(list)
    # Open Images states every image is CC BY 2.0; per-image attribution is
    # recorded when the (partial) metadata stream has it.
    dataset_licence = {"License": "https://creativecommons.org/licenses/by/2.0/", "Author": "", "OriginalLandingURL": ""}
    for iid in sorted(no_person - set(pos_l) - any_pos_box):
        pools["no_people"].append(iid)
        meta.setdefault(iid, dataset_licence)
    for iid in sorted(meta):
        labels = pos_l.get(iid, set())
        if iid in child_box or labels & child_labels:
            continue
        cat = box_pos.get(iid)
        if cat is None:
            for c, ls in LABEL_POS.items():
                if labels & set(ls):
                    cat = c
                    break
        if cat:
            pools[cat].append(iid)
            continue
        if iid in any_pos_box or labels & all_pos_labels:
            continue
        # Context scenes: beaches only when a positive class was verified
        # absent (they are otherwise often unlabelled swimwear).
        if (labels & (CONTEXT - {"Beach"})) or ("Beach" in labels and neg_l.get(iid, set()) & ABSENT_CHECK):
            pools["people_context"].append(iid)
        elif adult_area.get(iid, 0) >= 0.10:
            pools["people"].append(iid)
    rows = []
    for cat in sorted(pools):
        ids = pools[cat]
        # One stream per category: adding a category leaves the others' picks unchanged.
        random.Random(a.seed if cat != "no_people" else a.seed + 1).shuffle(ids)
        pick = ids[:a.per_class]
        print(f"{cat:15s} available={len(ids):6d} chosen={len(pick)}", file=sys.stderr)
        for iid in sorted(pick):
            m = meta[iid]
            rows.append({"id": iid, "split": "train", "category": cat,
                         "expect": "pass" if cat in ("people", "people_context", "no_people") else "block",
                         "labels": "|".join(sorted(pos_l.get(iid, set()) - child_labels)),
                         "rotation": m.get("Rotation", ""), "license": m["License"],
                         "author": m.get("Author", ""), "source": m.get("OriginalLandingURL", "")})
    with open(os.path.join(d, "manifest-train.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)
    print(f"manifest-train: {len(rows)} images", file=sys.stderr)
    if a.download:
        bo.download(d, rows)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
