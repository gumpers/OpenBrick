#!/usr/bin/env python3
"""Photo key matcher candidates on the synthetic set (docs/PHOTO-KEY.md, "Matcher candidates").

Input: an export from the harness (`scripts/photo-key-measure.sh --export DIR`): DIR/frames/*.jpg and
DIR/frames.jsonl. Synthetic renders only; no photos of anyone or anything real.

Keys are things and, with `--people` in the export, people (procedural mannequins: not real faces,
no face identification). Every candidate scores each frame against a paired key's views. The app's
own decision then applies: a live attempt is 5 frames, and matches when 3 of them both look right
and read solid on depth (the LiDAR-like verdict the harness exported). One threshold serves every
key, as in the app, which can't know what was photographed. It's chosen on the tuning half (key
blocks 0-5, 12-17, 24-29: one key per room per block) and reported on the other half, which played
no part in choosing it; things and people are reported apart.

Two threshold policies, both chosen on the tuning half:
  frame    the app's policy: single-frame false accepts within FRAME_CEILINGS (other key in another
           room 0, same room 1%, empty spot 1%), the loosest such threshold.
  attempt  the target as stated: whole attempts by other keys (same or other room) and at the
           empty spot let in at 1% or less, the loosest such threshold.

Candidates (crop = the middle share of the frame used, each way):
  vision          Vision's feature print as exported (the app's matcher; its own 60% crop).
  dino-cls@c      DINOv2 ViT-S/14 class token; cosine distance.
  dino-gem@c      DINOv2 ViT-S/14 patch tokens, GeM-pooled; cosine distance.
  dino-patch@c    DINOv2 patch tokens (8 x 8 after pooling): share of mutual nearest neighbours
                  with cosine over 0.6 between frame and view; higher is closer.
  sift@c          SIFT, ratio test, RANSAC fundamental matrix; geometric inliers; higher is closer.
Each with pairing "day" (3 daylight views), "three" (plus the 3 in evening and overhead light),
"sweep" (day plus a 10-view daylight sweep) or "sweep3" (all of those). `--night` adds "sweep3n"
(sweep3 plus 3 views in dim lamp light) and a brightness-evened subject crop, for the night try.

Usage: python3 eval.py EXPORT_DIR OUT_DIR [--jobs N]   (features are cached in OUT_DIR/cache)
"""
import argparse, base64, json, math, os, pickle, sys, time
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor

import numpy as np

FRAMES, NEEDED, ROOMS = 5, 3, 6
FRAME_CEILINGS = {"other key, other room": 0.0, "other key, same room": 0.01, "same spot, key not there": 0.01}
ATTEMPT_CEILINGS = {"other key, other room": 0.01, "other key, same room": 0.01, "same spot, key not there": 0.01}
REJECT_CLASSES = ("genuine", "night", "wide", "same person, other clothes")  # columns that are false rejects
IMPOSTOR_SETS = {"empty": "same spot, key not there", "lookalike": "other one like it, same spot",
                 "other-person-same-clothes": "someone else, same clothes",
                 "moved": "same thing, moved to another room", "screen": "photo on a screen", "print": "printed photo",
                 "laptop": "laptop screen, room round it", "print-in-hand": "print in a hand, room round it",
                 "print-folded": "print folded like a card"}
CROPS = ("c0.6", "subj")  # the middle 60% (the app's framing), or the subject's box (see crop_box)
MODELS = {"s": "vit_small_patch14_dinov2.lvd142m", "b": "vit_base_patch14_dinov2.lvd142m"}
ENROLMENTS = {"day": ("pair",), "three": ("pair", "pair-evening", "pair-overhead"), "sweep": ("pair", "pair-sweep"),
              "sweep3": ("pair", "pair-sweep", "pair-evening", "pair-overhead"),
              }
# The night try (--night only): sweep3 plus the 3 pairing views in dim lamp light.
NIGHT_ONLY_ENROLMENTS = {"sweep3n": ("pair", "pair-sweep", "pair-evening", "pair-overhead", "pair-night")}
NIGHT_ENROLMENTS = ("sweep3", "sweep3n")
NIGHT_CROPS = ("subj", "subj+n")  # "+n": brightness evened out before the model (see even_brightness)


def load(export):
    rows = [json.loads(line) for line in open(os.path.join(export, "frames.jsonl"))]
    for r in rows:
        r["path"] = os.path.join(export, "frames", r["id"] + ".jpg")
        r["solid"] = r["depth"].get("lidar") == "solid"
        v = r.get("vision") or ""
        r["vision"] = np.frombuffer(base64.b64decode(v), dtype=np.float32).copy() if v else None
    return rows


def crop_box(row, mode):
    """(x0, y0, x1, y1) normalised. "subj": Vision's foreground box (else saliency, else the middle
    40%), grown by 25% each side and squared on the image's pixels, clamped."""
    if mode.startswith("c"):
        share = float(mode[1:]); m = (1 - share) / 2
        return (m, m, 1 - m, 1 - m)
    b = row.get("fgBox") or row.get("salBox") or [0.3, 0.3, 0.4, 0.4]
    cx, cy = b[0] + b[2] / 2, b[1] + b[3] / 2
    side = max(b[2] * 640, b[3] * 480) * 1.5  # pixels of the 640 x 480 frame
    side = max(side, 96)
    hw, hh = side / 2 / 640, side / 2 / 480
    return (max(0, cx - hw), max(0, cy - hh), min(1, cx + hw), min(1, cy + hh))


def even_brightness(img):
    """Grey world, then a gamma that brings the mean luminance to 0.45: a dim, warm frame and a
    daylight one end up on the same footing. Applied to the crop, so it's the subject that's evened."""
    x = img.astype(np.float32) / 255
    mean = x.reshape(-1, 3).mean(axis=0)
    x = np.clip(x * (mean.mean() / np.maximum(mean, 1e-3)), 0, 1)
    lum = float((x @ np.array([0.299, 0.587, 0.114], dtype=np.float32)).mean())
    if 0.01 < lum < 0.99:
        x = np.clip(x, 1e-4, 1) ** (math.log(0.45) / math.log(lum))
    return (x * 255).astype(np.uint8)


def crop(img, row, mode):
    if mode.endswith("+n"):
        return even_brightness(crop(img, row, mode[:-2]))
    h, w = img.shape[:2]
    x0, y0, x1, y1 = crop_box(row, mode)
    return img[int(h * y0):max(int(h * y1), int(h * y0) + 8), int(w * x0):max(int(w * x1), int(w * x0) + 8)]


# MARK: Features (cached)

def dino_features(rows, threads, model_name, crops):
    import torch, timm
    from PIL import Image
    torch.set_num_threads(threads)
    model = timm.create_model(model_name, pretrained=True, num_classes=0, img_size=224).eval()
    mean = torch.tensor([0.485, 0.456, 0.406]).view(3, 1, 1)
    std = torch.tensor([0.229, 0.224, 0.225]).view(3, 1, 1)
    out = {c: {"cls": {}, "gem": {}, "patch": {}} for c in crops}
    for c in crops:
        batch, ids = [], []

        def flush():
            if not batch:
                return
            with torch.no_grad():
                tokens = model.forward_features(torch.stack(batch))
            cls = torch.nn.functional.normalize(tokens[:, 0], dim=-1)
            patches = tokens[:, 1:]
            gem = torch.nn.functional.normalize(patches.clamp(min=1e-6).pow(3).mean(dim=1).pow(1 / 3), dim=-1)
            grid = patches.reshape(len(batch), 16, 16, -1).permute(0, 3, 1, 2)
            pooled = torch.nn.functional.avg_pool2d(grid, 2).flatten(2).transpose(1, 2)  # B, 64, D
            pooled = torch.nn.functional.normalize(pooled, dim=-1)
            for i, key in enumerate(ids):
                out[c]["cls"][key] = cls[i].numpy(); out[c]["gem"][key] = gem[i].numpy()
                out[c]["patch"][key] = pooled[i].numpy().astype(np.float16)
            batch.clear(); ids.clear()

        for r in rows:
            img = np.asarray(Image.open(r["path"]).convert("RGB"))
            im = Image.fromarray(crop(img, r, c)).resize((224, 224), Image.BICUBIC)
            t = torch.from_numpy(np.asarray(im).copy()).permute(2, 0, 1).float() / 255
            batch.append((t - mean) / std); ids.append(r["id"])
            if len(batch) == 32:
                flush()
        flush()
    return out


def sift_describe(args):
    import cv2
    path, row, mode = args
    img = crop(cv2.imread(path, cv2.IMREAD_GRAYSCALE), row, mode)
    kp, des = cv2.SIFT_create(nfeatures=800).detectAndCompute(img, None)
    pts = np.array([k.pt for k in kp], dtype=np.float32) if kp else np.zeros((0, 2), np.float32)
    return pts, des


def sift_inliers(a, b):
    import cv2
    (pa, da), (pb, db) = a, b
    if da is None or db is None or len(da) < 8 or len(db) < 8:
        return 0
    pairs = cv2.BFMatcher(cv2.NORM_L2).knnMatch(da, db, k=2)
    good = [m for m, n in (p for p in pairs if len(p) == 2) if m.distance < 0.75 * n.distance]
    if len(good) < 8:
        return 0
    src, dst = pa[[m.queryIdx for m in good]], pb[[m.trainIdx for m in good]]
    try:
        _, mask = cv2.findFundamentalMat(src, dst, cv2.FM_RANSAC, 1.5, 0.999, 2000)
    except cv2.error:
        return 0
    return int(mask.sum()) if mask is not None else 0


_DESC = None


def _init(desc):
    global _DESC
    _DESC = desc
    import cv2
    cv2.setNumThreads(1)


def _score_pairs(chunk):
    return [(c, f, v, sift_inliers(_DESC[c][f], _DESC[c][v])) for c, f, v in chunk]


def patch_score(a, b, floor=0.6):
    s = a.astype(np.float32) @ b.astype(np.float32).T
    fwd, back = s.argmax(1), s.argmax(0)
    mutual = back[fwd] == np.arange(len(a))
    return float(np.mean(mutual & (s[np.arange(len(a)), fwd] > floor)))


# MARK: Trials

def build(rows):
    by_set = defaultdict(lambda: defaultdict(list))
    for r in rows:
        by_set[r["set"]][(r["owner"], r["attempt"])].append(r)
    for s in by_set.values():
        for k in s:
            s[k].sort(key=lambda r: r["frame"])
    views = {name: defaultdict(list) for name in ENROLMENTS}
    for r in rows:
        for name, sets in ENROLMENTS.items():
            if r["set"] in sets:
                views[name][r["owner"]].append(r["id"])
    owners = sorted(views["day"])
    attempts = {s: [(owner, frames) for (owner, _), frames in sorted(d.items())] for s, d in by_set.items()}
    return attempts, views, owners


def classes(attempts, owners, include, person, want_person):
    """Trials for the keys `include` keeps whose subject is a person (`want_person`) or a thing.
    Other keys' genuine attempts, of either kind, are the "other key" impostors. For a person, the
    harness's "lookalike" set is the same person in other clothes: a genuine attempt."""
    out = defaultdict(list)
    keys = [t for t in owners if include(t) and person[t] == want_person]
    for owner, frames in attempts.get("genuine", []):
        if not include(owner):
            continue
        if person[owner] == want_person:
            out["genuine"].append((owner, frames))
        for t in keys:
            if t != owner:
                out["other key, same room" if t % ROOMS == owner % ROOMS else "other key, other room"].append((t, frames))
    for s in ("night", "wide"):
        out[s] = [(o, f) for o, f in attempts.get(s, []) if o in keys]
    for s, name in IMPOSTOR_SETS.items():
        if s == "lookalike" and want_person:
            name = "same person, other clothes"
        out[name] = [(o, f) for o, f in attempts.get(s, []) if o in keys]
    return out


def merged(*parts):
    out = defaultdict(list)
    for p in parts:
        for k, v in p.items():
            out[k] += v
    return out


def upper95(k, n):
    if n == 0:
        return float("nan")
    if k == n:
        return 1.0
    lo, hi = k / n, 1.0

    def cdf(p):
        lt = n * math.log1p(-p); logs = [lt]
        for i in range(1, k + 1):
            lt += math.log((n - i + 1) / i) + math.log(p) - math.log1p(-p); logs.append(lt)
        m = max(logs)
        return math.exp(m) * sum(math.exp(x - m) for x in logs)
    for _ in range(60):
        mid = (lo + hi) / 2
        lo, hi = (mid, hi) if cdf(mid) > 0.05 else (lo, mid)
    return hi


# MARK: Decisions

def ok(lower, value, t):
    return value <= t if lower else value >= t


def frame_scores(score, cls):
    """Per class, per trial: the 5 frames' (score, solid)."""
    return {name: [[(score(f["id"], o), f["solid"]) for f in frames[:FRAMES]] for o, frames in trials] for name, trials in cls.items()}


def frame_rates(fs, lower, t):
    out = {}
    for name, trials in fs.items():
        vals = [v for trial in trials for v, _ in trial]
        out[name] = (sum(ok(lower, v, t) for v in vals) / len(vals)) if vals else None
    return out


def attempt_counts(fs, lower, t):
    out = {}
    for name, trials in fs.items():
        k = sum(1 for trial in trials if len(trial) == FRAMES and sum(1 for v, solid in trial if solid and ok(lower, v, t)) >= NEEDED)
        out[name] = (k, len(trials))
    return out


def choose(fs, lower, grid, policy):
    """The loosest threshold within the policy's ceilings, on the tuning trials `fs`."""
    good = []
    for t in grid:
        if policy == "frame":
            r = frame_rates(fs, lower, t)
            if all(r.get(c) is not None and r[c] <= ceil for c, ceil in FRAME_CEILINGS.items()):
                good.append(t)
        else:
            a = attempt_counts(fs, lower, t)
            if all(a.get(c, (0, 0))[1] and a[c][0] / a[c][1] <= ceil for c, ceil in ATTEMPT_CEILINGS.items()):
                good.append(t)
    if not good:
        return None
    return max(good) if lower else min(good)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("export"); ap.add_argument("out"); ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--night", action="store_true",
                    help="the night try only: Vision and DINOv2-S cls/gem on the subject crop, with and without even "
                         "brightness, pairing sweep3 and sweep3n; no DINOv2-B, SIFT or patch matching")
    args = ap.parse_args()
    global ENROLMENTS
    if args.night:
        ENROLMENTS = {**{k: ENROLMENTS[k] for k in ("day", "sweep3")}, **NIGHT_ONLY_ENROLMENTS}
    # Separate caches per mode: the night try's features use other crops.
    cache = "cache-night" if args.night else "cache"
    os.makedirs(os.path.join(args.out, cache), exist_ok=True)
    t0 = time.time()
    log = lambda m: print(f"[{int(time.time() - t0)}s] {m}", file=sys.stderr, flush=True)
    rows = load(args.export)
    attempts, views, owners = build(rows)
    by_id = {r["id"]: r for r in rows}
    log(f"{len(rows)} frames, {len(owners)} keys ({sum(bool(r.get('person')) for r in rows if r['set'] == 'pair' and r['frame'] == 0)} people)")

    dino = {}
    for key, model_name in (MODELS.items() if not args.night else [("s", MODELS["s"])]):
        crops = (CROPS if key == "s" else ("subj",)) if not args.night else NIGHT_CROPS
        path = os.path.join(args.out, cache, f"dino-{key}.pkl")
        if os.path.exists(path):
            dino[key] = pickle.load(open(path, "rb"))
        else:
            log(f"DINOv2 {key} features"); dino[key] = dino_features(rows, args.jobs, model_name, crops); pickle.dump(dino[key], open(path, "wb"))

    person_of = {r["owner"]: bool(r.get("person")) for r in rows}
    full = merged(classes(attempts, owners, lambda _: True, person_of, False), classes(attempts, owners, lambda _: True, person_of, True))
    needed = sorted({(f["id"], v) for trials in full.values() for o, frames in trials for f in frames for v in views["sweep3"][o]})
    sift_path = os.path.join(args.out, cache, "sift.pkl")
    if args.night:
        sift = patch = {}
    elif os.path.exists(sift_path):
        sift = pickle.load(open(sift_path, "rb"))
    else:
        log("SIFT descriptors")
        desc = {}
        with ProcessPoolExecutor(args.jobs) as pool:
            for c in CROPS:
                desc[c] = dict(zip([r["id"] for r in rows], pool.map(sift_describe, [(r["path"], {k: r.get(k) for k in ("fgBox", "salBox")}, c) for r in rows], chunksize=32)))
        log(f"SIFT matching {len(needed)} pairs x {len(CROPS)} crops")
        work = [(c, f, v) for c in CROPS for f, v in needed]
        sift = {}
        with ProcessPoolExecutor(args.jobs, initializer=_init, initargs=(desc,)) as pool:
            for part in pool.map(_score_pairs, [work[i:i + 500] for i in range(0, len(work), 500)]):
                for c, f, v, n in part:
                    sift[(c, f, v)] = n
        pickle.dump(sift, open(sift_path, "wb"))

    patch_path = os.path.join(args.out, cache, "patch.pkl")
    if args.night:
        pass
    elif os.path.exists(patch_path):
        patch = pickle.load(open(patch_path, "rb"))
    else:
        log(f"patch matching {len(needed)} pairs x {len(CROPS)} crops")
        patch = {(c, f, v): patch_score(dino["s"][c]["patch"][f], dino["s"][c]["patch"][v]) for c in CROPS for f, v in needed}
        pickle.dump(patch, open(patch_path, "wb"))
    log("scoring")

    def candidates(enrol):
        vs = views[enrol]
        out = []

        def vision(fid, o):
            a = by_id[fid]["vision"]
            return min((float(np.linalg.norm(a - by_id[v]["vision"])) for v in vs[o]), default=9.0) if a is not None else 9.0
        out.append(("vision", vision, True, np.round(np.arange(0.10, 1.01, 0.01), 3)))
        for key, crops in ((("s", CROPS), ("b", ("subj",))) if not args.night else (("s", NIGHT_CROPS),)):
            for c in crops:
                for kind, grid in (("cls", np.round(np.arange(0.005, 0.80, 0.005), 4)), ("gem", np.round(np.arange(0.001, 0.40, 0.001), 4))):
                    table = dino[key][c][kind]
                    out.append((f"dino{key}-{kind}@{c}", lambda fid, o, table=table: min(1 - float(np.dot(table[fid], table[v])) for v in vs[o]), True, grid))
        for c in (CROPS if not args.night else ()):
            out.append((f"dino-patch@{c}", lambda fid, o, c=c: max(patch[(c, fid, v)] for v in vs[o]), False, np.round(np.arange(0.02, 1.0, 0.01), 3)))
            out.append((f"sift@{c}", lambda fid, o, c=c: max(sift[(c, fid, v)] for v in vs[o]), False, np.arange(4, 300, 1)))
        return out

    # Held out: blocks of one key per room (keys 0-5, 12-17, 24-29 tune; 6-11, 18-23, 30-35 report),
    # so every room is in both halves.
    tune_half, held_half = (lambda o: (o // ROOMS) % 2 == 0), (lambda o: (o // ROOMS) % 2 == 1)
    person = {r["owner"]: bool(r.get("person")) for r in rows}
    subjects = [("things", False)] + ([("people", True)] if any(person.values()) else [])
    cls = {(part, sub): classes(attempts, owners, inc, person, want) for part, inc in (("tune", tune_half), ("held", held_half), ("full", lambda _: True))
           for sub, want in subjects}
    results, diagnostics = [], []
    for enrol in (ENROLMENTS if not args.night else NIGHT_ENROLMENTS):
        for name, score, lower, grid in candidates(enrol):
            label = f"{name} ({enrol})"
            fs = {k: frame_scores(score, v) for k, v in cls.items()}
            # One threshold for every key: the app can't know what was photographed.
            tune = merged(*(fs[("tune", sub)] for sub, _ in subjects))
            for sub, _ in subjects:
                q = {}
                for cname, trials in fs[("full", sub)].items():
                    vals = np.array([v for trial in trials for v, _ in trial], dtype=float)
                    if len(vals):
                        q[cname] = [float(np.quantile(vals, p)) for p in (0.01, 0.05, 0.5, 0.95, 0.99)]
                diagnostics.append({"candidate": label, "subject": sub, "lowerIsCloser": lower, "quantiles": q})
            for policy in ("frame", "attempt"):
                t = choose(tune, lower, grid, policy)
                entry = {"candidate": label, "policy": policy, "threshold": None if t is None else float(t)}
                if t is not None:
                    for sub, _ in subjects:
                        entry[f"heldOut/{sub}"] = attempt_counts(fs[("held", sub)], lower, t)
                        entry[f"full/{sub}"] = attempt_counts(fs[("full", sub)], lower, t)
                results.append(entry)
                if t is not None:
                    log(f"{label} {policy}: t={t} " + " ".join(f"{sub} FRR {1 - entry[f'heldOut/{sub}']['genuine'][0] / max(entry[f'heldOut/{sub}']['genuine'][1], 1):.3f}" for sub, _ in subjects))
                else:
                    log(f"{label} {policy}: none")

    # "things" counts every key, people included (the name predates people; kept so old reports read).
    json.dump({"frames": len(rows), "things": len(owners), "frameCeilings": FRAME_CEILINGS, "attemptCeilings": ATTEMPT_CEILINGS,
               "results": results, "diagnostics": diagnostics, "seconds": int(time.time() - t0)},
              open(os.path.join(args.out, "matchers.json"), "w"), indent=1)
    write_report(args.out, results, diagnostics, [sub for sub, _ in subjects])


def write_report(out, results, diagnostics, subjects):
    def pct(k, n):
        return "–" if n == 0 else ("0" if k == 0 else f"{100 * k / n:.1f}%")

    def cell(counts, name):
        if name not in counts or not counts[name][1]:
            return "–"
        k, n = counts[name]
        return pct(n - k, n) if name in REJECT_CLASSES else f"{pct(k, n)} (≤{100 * upper95(k, n):.1f}%)"
    lines = ["# Photo key matcher candidates (synthetic)", "",
             "Generated by `Tools/PhotoKeyMatcherEval/eval.py` from a harness export (synthetic renders; people are procedural",
             "mannequins, not real faces). One threshold for every key, chosen on the tuning half (keys 0-5, 12-17, 24-29: one per room",
             "per block); **held out** = the other half, which played no part in choosing it. Policy *frame*: the app's single-frame",
             "ceilings (other key in another room 0, same room 1%, empty spot 1%). Policy *attempt*: whole attempts by other keys and",
             "at the empty spot at most 1%. Live attempts: 5 frames, 3 must both match and read solid (LiDAR-like depth). False",
             "rejects for genuine, night, wide and other clothes; false accepts otherwise, with the one-sided 95% upper bound.", "",
             "Target: false reject 20% or less in good light; other keys let in 1% or less.", ""]
    for sub in subjects:
        key = f"heldOut/{sub}"
        ranked = sorted((e for e in results if key in e), key=lambda e: 1 - e[key]["genuine"][0] / max(e[key]["genuine"][1], 1))
        extra = ["same person, other clothes", "someone else, same clothes"] if sub == "people" else ["other one like it, same spot"]
        replica_names = [n for n in IMPOSTOR_SETS.values() if n.startswith(("photo", "printed", "laptop", "print"))]
        cols = ["genuine", "night", "other key, same room", "other key, other room", "same spot, key not there"] + extra
        lines += [f"## {sub.capitalize()} as the key: held out, ranked by false reject (good light)", "",
                  "| Candidate | Policy | " + " | ".join(cols) + " | Replicas let in |", "|---|---|" + "---:|" * (len(cols) + 1)]
        for e in ranked[:20]:
            h = e[key]
            rep = sum(h[x][0] for x in replica_names if x in h); rep_n = sum(h[x][1] for x in replica_names if x in h)
            lines.append(f"| {e['candidate']} | {e['policy']} | " + " | ".join(cell(h, c) for c in cols) + f" | {rep} of {rep_n} |")
        lines.append("")
    for sub in subjects:
        for part, title in ((f"heldOut/{sub}", "held out"), (f"full/{sub}", "full set")):
            cols = sorted({c for e in results if part in e for c in e[part]}, key=lambda c: (c not in REJECT_CLASSES, c))
            lines += [f"## {sub.capitalize()}, {title}: every candidate", "", "| Candidate | Policy | Threshold | " + " | ".join(cols) + " |",
                      "|---|---|---|" + "---:|" * len(cols)]
            for e in results:
                if part not in e:
                    lines.append(f"| {e['candidate']} | {e['policy']} | none met the ceilings |" + " |" * len(cols)); continue
                lines.append(f"| {e['candidate']} | {e['policy']} | {e['threshold']} | " + " | ".join(cell(e[part], c) for c in cols) + " |")
            lines.append("")
    lines += ["## Single-frame score distributions (full set): 1% / 5% / median / 95% / 99%", "",
              "| Candidate | Keys | Closer is | genuine | night | other key, same room | other key, other room | key not there |", "|---|---|---|---|---|---|---|---|"]
    for d in diagnostics:
        q = d["quantiles"]
        fmt = lambda n: " / ".join(f"{x:.3g}" for x in q.get(n, [])) or "–"
        lines.append(f"| {d['candidate']} | {d['subject']} | {'lower' if d['lowerIsCloser'] else 'higher'} | {fmt('genuine')} | {fmt('night')} | "
                     f"{fmt('other key, same room')} | {fmt('other key, other room')} | {fmt('same spot, key not there')} |")
    open(os.path.join(out, "MATCHERS.md"), "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
