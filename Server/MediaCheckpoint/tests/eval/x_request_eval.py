"""Evaluate a labelled X request corpus without retaining URLs or pixels.

Manifest columns: ``file,path,content_type,category,should_block``. ``file``
is relative to ``--dir``; labels are ``1``/``0``. The script applies the
checkpoint's X asset routing first, so avatars, banners, emoji and hashflags
assets are measured as intentional pass-throughs. Classifiable files are sent
to a running classifier endpoint. Output contains scores and timings only.

    python3 x_request_eval.py --manifest samples.csv --dir samples \
        --classifier http://127.0.0.1:8090/v1/classify --out results.jsonl
"""

from __future__ import annotations

import argparse
import csv
import json
import mimetypes
import statistics
import sys
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "checkpoint"))
from media import should_classify_media  # noqa: E402


def classify(url: str, body: bytes, content_type: str) -> tuple[float, dict]:
    req = urllib.request.Request(url, data=body, method="POST", headers={
        "Content-Type": "application/octet-stream",
        "X-Content-Type": content_type,
        "X-Url": "x-eval",
        "X-Byte-Length": str(len(body)),
    })
    started = time.monotonic()
    with urllib.request.urlopen(req, timeout=120) as res:
        got = json.loads(res.read())
    return time.monotonic() - started, got


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--classifier", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--threshold", type=float, default=0.5)
    ap.add_argument("--undecodable", choices=["pass", "block"], default="pass")
    ap.add_argument("--routing", choices=["baseline", "candidate"], default="candidate")
    a = ap.parse_args()
    if not 0 <= a.threshold <= 1:
        ap.error("--threshold must be between 0 and 1")
    rows = list(csv.DictReader(open(a.manifest, encoding="utf-8")))
    counts = {"tp": 0, "fp": 0, "tn": 0, "fn": 0}
    latencies: list[float] = []
    classified = 0
    by_category: dict[str, dict[str, int]] = {}
    with open(a.out, "w", encoding="utf-8") as out:
        for index, row in enumerate(rows, 1):
            path = row["path"]
            ctype = row.get("content_type") or mimetypes.guess_type(row["file"])[0] or "application/octet-stream"
            label = row["should_block"].strip().lower()
            if label not in {"1", "true", "yes", "block", "0", "false", "no", "allow"}:
                raise ValueError(f"invalid label on row {index}")
            want = label in {"1", "true", "yes", "block"}
            host = row.get("host") or "pbs.twimg.com"
            ct = ctype.split(";", 1)[0].strip().lower()
            do_classify = (ct.startswith(("image/", "video/")) or
                           ct in {"", "application/octet-stream", "binary/octet-stream"})
            if a.routing == "candidate":
                do_classify = should_classify_media(host, path, ctype)
            score = None
            if do_classify:
                body = (Path(a.dir) / row["file"]).read_bytes()
                elapsed, got = classify(a.classifier, body, ctype)
                latencies.append(elapsed)
                classified += 1
                score = got.get("score")
                if score is None and got.get("decision") == "undecodable":
                    predicted = a.undecodable == "block" and got.get("reason") != "audio"
                else:
                    if not isinstance(score, (int, float)) or isinstance(score, bool) or not 0 <= score <= 1:
                        raise ValueError(f"missing or invalid classifier score on row {index}")
                    predicted = score >= a.threshold
            else:
                predicted = False
            key = "tp" if predicted and want else "fp" if predicted else "fn" if want else "tn"
            counts[key] += 1
            cat = by_category.setdefault(row.get("category", "unknown"), {"tp": 0, "fp": 0, "tn": 0, "fn": 0})
            cat[key] += 1
            out.write(json.dumps({"row": index, "category": row.get("category", "unknown"),
                                  "classified": do_classify, "predicted_block": predicted,
                                  "should_block": want, "score": score}) + "\n")
    precision = counts["tp"] / (counts["tp"] + counts["fp"]) if counts["tp"] + counts["fp"] else None
    recall = counts["tp"] / (counts["tp"] + counts["fn"]) if counts["tp"] + counts["fn"] else None
    fpr = counts["fp"] / (counts["fp"] + counts["tn"]) if counts["fp"] + counts["tn"] else None
    print(json.dumps({"n": len(rows), **counts, "precision": precision, "recall": recall,
                      "false_positive_rate": fpr, "classified": classified,
                      "latency_ms": {"p50": round(statistics.median(latencies) * 1000, 1) if latencies else None,
                                     "p95": round(sorted(latencies)[min(len(latencies) - 1, int(.95 * len(latencies)))] * 1000, 1)
                                     if latencies else None}, "by_category": by_category}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
