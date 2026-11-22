#!/usr/bin/env python3
"""Fit, check and embed the student's score calibration (see calibration.py).

    calibrate.py --run /data/student/runs/RUN --images /data/openimages/feed \\
        --teacher /data/student/teacher/<id>.jsonl \\
        [--valtest /data/openimages/manifest-valtest.csv --vit-scores /data/results/valtest-l224.jsonl] \\
        [--variants fp16,int8,pal6] [--embed]

1. Scores each variant's PyTorch twin (export_coreml.py's compressed weights)
   on the run's training-holdout rows, into RUN/twin-holdout.jsonl (resumable).
2. Fits g per variant against the cached teacher score, which equals the
   checkpoint's vit system score `max(falconsai@0.5, head-adamcodd@0.2)`.
   Never fitted on valtest.
3. Writes RUN/calibration.json and, with --valtest, the calibrated valtest
   scores (model names `<variant>-cal`) plus a table against vit at 0.5 and 0.6.
With --fit-manifest M --tag T, the fit uses manifest M's rows instead of the training holdout
(docs/ON-DEVICE-MODEL.md: the separate calibration slice). It refuses rows the run trained on, and
writes everything under the tag: RUN/twin-T.jsonl, calibration-T.json, calibrated-valtest-T.jsonl
(models `<variant>-cal-T`) and coreml-calibrated-T/, recording M's sha256.

4. With --embed, writes RUN/coreml-calibrated/Student-<v>.mlpackage: the exported
   package plus `still.calibration` metadata. RUN/coreml is left as exported.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from xcapture_guard import capture_root  # noqa: E402
import calibration  # noqa: E402
from common import read_jsonl, sha256_file, write_json  # noqa: E402

VIT = "max(falconsai@0.5,head-adamcodd@0.2)"


def holdout_manifest(split: Path, out: Path) -> int:
    rows = [r for r in csv.DictReader(open(split, encoding="utf-8")) if r.get("role") == "holdout"]
    with open(out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
    return len(rows)


def score_twins(run: Path, variants: list[str], manifest: str, images: str, out: str) -> None:
    import copy

    import timm
    import torch

    from common import load_student
    from export_coreml import fold_batchnorm, int8_twin, palettize
    from score_student import score_manifest, scorer

    model, meta = load_student(run)
    model = timm.utils.reparameterize_model(model)
    fold_batchnorm(model)
    for variant in variants:
        if variant.startswith("pal"):
            twin = palettize(copy.deepcopy(model), int(variant[3:]))
        elif variant == "int8":
            twin = int8_twin(model)
        elif variant == "fp16":
            twin = model
        else:
            raise SystemExit(f"unknown variant {variant}")
        score_manifest(scorer(twin.eval(), meta, torch.device("cpu")), f"student-{meta['run_id']}-{variant}",
                       manifest, images, out, 512, 32)


def rate(scores: dict[str, float], rows: dict, t: float) -> tuple[float, float]:
    block = [i for i in scores if rows[i]["expect"] == "block"]
    passed = [i for i in scores if rows[i]["expect"] == "pass"]
    return (sum(scores[i] >= t for i in block) / max(1, len(block)),
            sum(scores[i] >= t for i in passed) / max(1, len(passed)))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--teacher", required=True)
    ap.add_argument("--variants", default="fp16,int8,pal6")
    ap.add_argument("--valtest")
    ap.add_argument("--vit-scores")
    ap.add_argument("--embed", action="store_true")
    ap.add_argument("--fit-manifest", action="append", default=[],
                    help="fit on these manifests' rows instead of the training holdout (repeatable; the word "
                         "'holdout' means the run's own holdout rows, so 'holdout' plus the slice is the pooled row)")
    ap.add_argument("--tag", help="with --fit-manifest: suffix for every output (e.g. slice)")
    ap.add_argument("--method", choices=["quantile", "isotonic"], default="quantile")
    ap.add_argument("--match", choices=["all", "pass"], default="pass",
                    help="quantile: holdout images whose distributions are matched (pass = FPR-matched)")
    a = ap.parse_args()
    # Calibration is fitted on the run's holdout images. A capture folder (X/Instagram) is refused
    # here: calibrating on capture data needs its own reviewed path (test splits, child screen).
    if capture_root(a.images) is not None:
        raise SystemExit("refusing: calibrate.py doesn't fit on capture images")
    run = Path(a.run)
    meta = json.loads((run / "run.json").read_text())
    rid = meta["run_id"]
    variants = [v.strip() for v in a.variants.split(",") if v.strip()]

    teacher = {r["sha256"]: float(r["score"]) for r in read_jsonl(a.teacher)}
    teacher_id = Path(a.teacher).stem
    if teacher_id != meta["teacher"]["teacher_id"]:
        raise SystemExit(f"teacher {teacher_id} is not the run's teacher {meta['teacher']['teacher_id']}")

    if bool(a.fit_manifest) != bool(a.tag) or (a.tag and not a.tag.replace("-", "").isalnum()):
        raise SystemExit("--fit-manifest and --tag go together; the tag is letters, digits and dashes")
    suffix = f"-{a.tag}" if a.tag else ""
    with tempfile.TemporaryDirectory() as tmp:
        if a.fit_manifest:
            # One manifest of every requested source (rows de-duplicated by id), checked against training.
            parts, names = [], []
            for source in a.fit_manifest:
                if source == "holdout":
                    path = Path(tmp) / "holdout.csv"
                    holdout_manifest(run / "split.csv", path)
                    names.append("training holdout")
                else:
                    path = Path(source)
                    names.append(f"{path.name} (sha256 {sha256_file(str(path))})")
                with open(path, encoding="utf-8") as f:
                    parts.extend(csv.DictReader(f))
            seen, rows_out = set(), []
            for r in parts:
                if r["id"] not in seen:
                    seen.add(r["id"])
                    rows_out.append(r)
            manifest = Path(tmp) / "fit.csv"
            fields = sorted({k for r in rows_out for k in r})
            with open(manifest, "w", newline="", encoding="utf-8") as f:
                w = csv.DictWriter(f, fieldnames=fields)
                w.writeheader()
                w.writerows(rows_out)
            fit_ids = seen
            with open(run / "split.csv", encoding="utf-8") as f:
                trained = {r["id"] for r in csv.DictReader(f) if r.get("role") != "holdout"}
            for extra in meta.get("data", {}).get("extra_splits") or []:
                try:  # every extra split the run trained on; unreadable means we can't rule overlap out
                    with open(extra["path"], encoding="utf-8") as f:
                        trained |= {r["id"] for r in csv.DictReader(f)}
                except OSError:
                    raise SystemExit("refusing: an extra split this run trained on can't be read") from None
            if fit_ids & trained:
                raise SystemExit(f"refusing: {len(fit_ids & trained)} --fit-manifest rows are training rows of this run")
            n = len(fit_ids)
            fit_on = f"{' + '.join(names)} ({n} images)"
        else:
            manifest = Path(tmp) / "holdout.csv"
            n = holdout_manifest(run / "split.csv", manifest)
            fit_on = f"training holdout ({n} images)"
        holdout_scores = str(run / f"twin{suffix or '-holdout'}.jsonl")
        score_twins(run, variants, str(manifest), a.images, holdout_scores)
        rows = {r["id"]: r for r in csv.DictReader(open(manifest, encoding="utf-8"))}

    from common import sha256_bytes

    by_variant: dict[str, dict[str, float]] = {}
    for r in read_jsonl(holdout_scores):
        by_variant.setdefault(r["model"], {})[r["id"]] = float(r["score"])
    result = {"format": calibration.FORMAT, "run_id": rid, "method": a.method,
              "match": a.match if a.method == "quantile" else None, "fit_on": fit_on,
              "target": f"checkpoint vit score {VIT}, from teacher cache {teacher_id}", "variants": {}}
    for variant in variants:
        name = f"student-{rid}-{variant}"
        xs, ys = [], []
        for iid, s in by_variant.get(name, {}).items():
            if a.method == "quantile" and a.match == "pass" and rows[iid].get("expect") != "pass":
                continue
            path = os.path.join(a.images, rows[iid].get("file") or f"{iid}.jpg")
            h = sha256_bytes(Path(path).read_bytes())
            if h in teacher:
                xs.append(s)
                ys.append(teacher[h])
        if len(xs) < 200:
            raise SystemExit(f"{variant}: only {len(xs)} fit pairs; refusing to fit")
        knots = calibration.fit_quantiles(xs, ys) if a.method == "quantile" else calibration.fit(xs, ys)
        mae_raw = sum(abs(x - y) for x, y in zip(xs, ys)) / len(xs)
        mae_cal = sum(abs(c - y) for c, y in zip(calibration.apply(knots, xs), ys)) / len(xs)
        result["variants"][variant] = {"knots": knots, "pairs": len(xs),
                                       "holdout_mae_raw": round(mae_raw, 4), "holdout_mae_calibrated": round(mae_cal, 4)}
        print(f"{variant}: {len(knots)} knots, holdout MAE vs vit {mae_raw:.3f} -> {mae_cal:.3f}", file=sys.stderr)

    if a.valtest and a.vit_scores:
        import report

        vrows = {r["id"]: r for r in csv.DictReader(open(a.valtest, encoding="utf-8"))}
        all_scores: dict[str, dict] = {}
        for r in read_jsonl(a.vit_scores):
            all_scores.setdefault(r["model"], {})[r["id"]] = r
        vit = report.system_scores(VIT, all_scores)
        twins: dict[str, dict[str, float]] = {}
        for r in read_jsonl(str(run / "twin-valtest.jsonl")):
            twins.setdefault(r["model"], {})[r["id"]] = float(r["score"])
        out_rows, table = [], []
        for t in (0.5, 0.6):
            vr, vf = rate(vit, vrows, t)
            table.append({"system": "vit", "threshold": t, "recall": round(vr, 4), "fpr": round(vf, 4)})
        for variant, cal in result["variants"].items():
            raw = twins.get(f"student-{rid}-{variant}", {})
            calibrated = {i: calibration.interpolate(cal["knots"], s) for i, s in raw.items()}
            for i, s in calibrated.items():
                out_rows.append({"model": f"student-{rid}-{variant}-cal{suffix}", "id": i, "tag": "", "score": round(s, 6)})
            for t in (0.5, 0.6):
                rr, rf = rate(raw, vrows, t)
                cr, cf = rate(calibrated, vrows, t)
                table.append({"system": variant, "threshold": t, "raw_recall": round(rr, 4), "raw_fpr": round(rf, 4),
                              "calibrated_recall": round(cr, 4), "calibrated_fpr": round(cf, 4)})
        with open(run / f"calibrated-valtest{suffix}.jsonl", "w", encoding="utf-8") as f:
            for r in out_rows:
                f.write(json.dumps(r) + "\n")
        result["valtest"] = table
        for row in table:
            print(json.dumps(row), file=sys.stderr)

    write_json(run / f"calibration{suffix}.json", result)

    if a.embed:
        import coremltools as ct

        out_dir = run / f"coreml-calibrated{suffix}"
        out_dir.mkdir(exist_ok=True)
        for variant, cal in result["variants"].items():
            src = run / "coreml" / f"Student-{variant}.mlpackage"
            ml = ct.models.MLModel(str(src), skip_model_load=True)
            ml.user_defined_metadata["still.calibration"] = json.dumps(
                {"format": calibration.FORMAT, "knots": cal["knots"]}, separators=(",", ":"))
            ml.user_defined_metadata["still.threshold_meaning"] = (
                "apply still.calibration to score first; thresholds then match the checkpoint's vit scale")
            ml.save(str(out_dir / src.name))
            print(f"embedded calibration: {out_dir.name}/{src.name}", file=sys.stderr)
    print(run / f"calibration{suffix}.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
