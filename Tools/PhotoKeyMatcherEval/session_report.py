#!/usr/bin/env python3
"""Reads photo key session logs and reports each matcher on real photos.

A log is scores only: per attempt, 5 frames, each with Vision and DINOv2-S distances to the
nearest paired view (pairings "day" and "sweep3"), a depth verdict and an off-surface share.

For each matcher and pairing, at each threshold of a grid, an attempt is let in when at least 3
frames are at or under the threshold and read solid (the app's rule). Reports, per case, how many
attempts were let in, at the log's own thresholds and at the loosest threshold that lets in no
impostor attempt in the session, with the real thing's refusals there.

Usage: python3 session_report.py LOG.jsonl [--out REPORT.md]
Run it once per log: a thing and a person as the key are separate logs and separate reports.
"""
import argparse, json, sys

NEEDED = 3


def load(paths):
    header, records = None, []
    for path in paths:
        with open(path) as f:
            for i, line in enumerate(f):
                row = json.loads(line)
                if i == 0 and "log" in row:
                    header = header or row
                else:
                    records.append(row)
    return header, records


def let_in(record, matcher, pairing, threshold):
    count = 0
    for frame in record["frames"]:
        d = frame[matcher].get(pairing)
        if d is not None and d <= threshold and frame["depth"] == "solid":
            count += 1
    return count >= NEEDED


def genuine(case):
    """The real key (PhotoKeySessionCase.isGenuine): the thing or the person."""
    return case.startswith("D3 ") or case.startswith("P1 ")


def impostor(case):
    """A false accept if let in (isImpostor). D8, the thing moved, is recorded, not judged."""
    return not genuine(case) and not case.startswith("D8 ")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("logs", nargs="+", help="one log; several only if they're the same key's session split across files")
    ap.add_argument("--out")
    args = ap.parse_args()
    header, records = load(args.logs)
    if not records:
        sys.exit("no attempts in the logs")
    cases = sorted({r["case"] for r in records})
    if any(c.startswith("D") for c in cases) and any(c.startswith("P") for c in cases):
        print("warning: this log mixes the thing's cases (D) and a person's (P); they're separate keys, "
              "so the safe threshold below mixes them too. Keep them in separate logs.", file=sys.stderr)
    t = (header or {}).get("thresholds", {})
    matchers = [("vision", "day", t.get("vision", 0.46), [x / 100 for x in range(10, 101)]),
                ("vision", "sweep3", t.get("vision", 0.46), [x / 100 for x in range(10, 101)]),
                ("dino", "day", t.get("dinoFramePolicy", 0.085), [x / 1000 for x in range(5, 401)]),
                ("dino", "sweep3", t.get("dinoFramePolicy", 0.085), [x / 1000 for x in range(5, 401)]),
                # The synthetic set's looser (attempt-policy) threshold, for comparison.
                ("dino", "sweep3", t.get("dinoAttemptPolicy", 0.11), [x / 1000 for x in range(5, 401)])]
    lines = ["# Photo key session: real photos", "",
             f"Logs: {', '.join(args.logs)}. Depth: {(header or {}).get('depth', '?')}. "
             f"{len(records)} attempts. Scores only; no images.", ""]
    for matcher, pairing, logged, grid in matchers:
        usable = [r for r in records if any(f[matcher].get(pairing) is not None for f in r["frames"])]
        if not usable:
            lines += [f"## {matcher}, {pairing} pairing (logged at {logged})", "", "No scores (model not loaded?).", ""]
            continue
        impostors = [r for r in usable if impostor(r["case"])]
        safe = [x for x in grid if not any(let_in(r, matcher, pairing, x) for r in impostors)]
        loosest = max(safe) if safe and impostors else None
        note = (f"loosest threshold with no impostor attempt let in: {loosest}" if impostors
                else "no impostor attempts in this log, so no safe threshold")
        lines += [f"## {matcher}, {pairing} pairing (logged at {logged})", "",
                  f"Logged threshold {logged}; {note}. D8 (the thing moved) is recorded, not judged.", "",
                  "| Case | Attempts | Let in at logged | Let in at loosest safe |", "|---|---:|---:|---:|"]
        for case in cases:
            rs = [r for r in usable if r["case"] == case]
            if not rs:
                continue
            a = sum(let_in(r, matcher, pairing, logged) for r in rs)
            b = sum(let_in(r, matcher, pairing, loosest) for r in rs) if loosest is not None else "–"
            lines.append(f"| {case} | {len(rs)} | {a} | {b} |")
        lines.append("")
    text = "\n".join(lines) + "\n"
    if args.out:
        open(args.out, "w").write(text)
    print(text)


if __name__ == "__main__":
    main()
