"""
Classifier benchmark: latency and score agreement between backends.

    python3 bench.py DIR NAME=URL [NAME=URL ...] [--repeat N]

POSTs every file in DIR (images or videos) to each backend's /v1/classify
per docs/classifier-contract.md and prints p50/p95 latency per backend (images
and videos separately) and,
for two or more backends, the score differences and verdict disagreements
against the first. Stdlib only. Use a labelled set to measure accuracy;
on an unlabelled set this measures speed and drift only.
"""

import json
import mimetypes
import os
import statistics
import sys
import time
import urllib.request


def post(url: str, body: bytes, ctype: str) -> tuple[float, dict]:
    req = urllib.request.Request(url, data=body, method="POST", headers={
        "Content-Type": "application/octet-stream", "X-Content-Type": ctype,
        "X-Url": "bench", "X-Byte-Length": str(len(body))})
    t = time.monotonic()
    with urllib.request.urlopen(req, timeout=120) as r:
        data = json.loads(r.read())
    return time.monotonic() - t, data


def _kind(name: str) -> str:
    ctype = mimetypes.guess_type(name)[0] or ""
    return "image" if ctype.startswith("image/") else "video"


def main(argv: list[str]) -> int:
    repeat = 1
    if "--repeat" in argv:
        i = argv.index("--repeat")
        repeat = int(argv[i + 1])
        del argv[i:i + 2]
    folder, targets = argv[0], [a.split("=", 1) for a in argv[1:]]
    files = sorted(os.path.join(folder, f) for f in os.listdir(folder))
    if not files:
        print(f"no files in {folder}", file=sys.stderr)
        return 2
    results: dict[str, dict[str, tuple[list[float], dict]]] = {n: {} for n, _ in targets}
    for path in files:
        ctype = mimetypes.guess_type(path)[0] or "application/octet-stream"
        body = open(path, "rb").read()
        for name, url in targets:
            post(url, body, ctype)  # warm-up, not timed
            times, data = [], {}
            for _ in range(repeat):
                dt, data = post(url, body, ctype)
                times.append(dt)
            results[name][os.path.basename(path)] = (times, data)
    for name, _ in targets:
        for kind in ("image", "video"):
            lat = sorted(t for f, (times, _) in results[name].items()
                         for t in times if _kind(f) == kind)
            if not lat:
                continue
            p95 = lat[min(len(lat) - 1, int(0.95 * len(lat)))]
            print(f"{name} {kind}: n={len(lat)} p50={statistics.median(lat) * 1000:.0f} ms "
                  f"p95={p95 * 1000:.0f} ms max={lat[-1] * 1000:.0f} ms")
    if len(targets) > 1:
        base = targets[0][0]
        for name, _ in targets[1:]:
            diffs, flips = [], []
            for f, (_, d) in results[name].items():
                b = results[base][f][1]
                if b.get("score") is not None and d.get("score") is not None:
                    diffs.append(abs(b["score"] - d["score"]))
                if b.get("decision") != d.get("decision"):
                    flips.append(f"{f}: {b.get('decision')} -> {d.get('decision')}")
            if diffs:
                print(f"{name} vs {base}: mean |score diff|={statistics.mean(diffs):.4f} max={max(diffs):.4f}")
            print(f"{name} vs {base}: {len(flips)} verdict disagreements of {len(results[name])}")
            for line in flips:
                print("  " + line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
