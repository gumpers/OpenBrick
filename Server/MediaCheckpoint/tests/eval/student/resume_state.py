"""Matching a saved training state to the run that wants to resume it (train.py). Stdlib only.

A fingerprint pins the arguments and inputs that shape training. Rules:
- A format change in the fingerprint must not orphan states saved by older code. `normalize`
  upgrades old fingerprints: PR #66 turned `teacher_sha256` from one hash into a list and added
  `extra_split_sha256`; 3f9374e added `explicit_pos_weight` (default 1.0). A v2e state from before
  #66 was rejected for the format alone and overwritten.
- Teacher labels are pinned by `labels_sha256`, the hash of the labels this run actually trains on.
  The teacher cache file is shared and append-only, so its whole-file hash changes whenever another
  run labels new images. When both sides have `labels_sha256`, the file hashes are not compared.
- A real mismatch never destroys a saved state. train.py refuses to start unless told to restart,
  and a restart moves the old run's state and outputs aside (`set_aside_run`) instead of overwriting.
"""
from __future__ import annotations

import hashlib
import json
from datetime import datetime
from pathlib import Path

# What a restart keeps in place: the run's inputs, which the new run may reuse, the pipeline's
# timing log (held open by pipeline.sh), and earlier set-asides. Everything else is an output of
# the old run (weights, run.json, scores, twin scores, calibration, Core ML) and moves, so no step
# of the new run can resume from or report the old run's files.
KEEP = ("split.csv", "split.json", "timings.txt")


def normalize(fingerprint: dict) -> dict:
    fp = dict(fingerprint)
    if isinstance(fp.get("teacher_sha256"), str):
        fp["teacher_sha256"] = [fp["teacher_sha256"]]
    fp.setdefault("extra_split_sha256", [])
    fp.setdefault("explicit_pos_weight", 1.0)
    fp.setdefault("feature_weight", 0.0)
    fp.setdefault("ema_decay", 0.0)
    fp.setdefault("select", "best")
    return fp


def differing_keys(saved: dict | None, current: dict) -> list[str]:
    """Keys whose values differ after normalizing both sides; empty means the state matches."""
    if not isinstance(saved, dict):
        return ["fingerprint"]
    a, b = normalize(saved), normalize(current)
    skip = {"teacher_sha256"} if "labels_sha256" in a and "labels_sha256" in b else set()
    if "labels_sha256" not in a:
        skip.add("labels_sha256")  # an older state: its teacher file hash pins the labels instead
    return sorted(k for k in set(a) | set(b) if k not in skip and a.get(k) != b.get(k))


def labels_sha256(items: list[tuple[str, list[float]]]) -> str:
    """Hash of (image sha256, soft targets) in training order: exactly the labels the run uses."""
    h = hashlib.sha256()
    for image, soft in items:
        h.update(json.dumps([image, [round(float(v), 6) for v in soft]]).encode())
    return h.hexdigest()


def decide(saved: dict | None, current: dict, restart: bool) -> tuple[str, list[str]]:
    """'resume', 'refuse' or 'restart', with the differing keys."""
    differ = differing_keys(saved, current)
    if not differ:
        return "resume", []
    return ("restart" if restart else "refuse"), differ


def set_aside_run(out: Path, now: datetime) -> Path:
    """Move the old run's state and outputs into out/set-aside-<time>/, so a restart never deletes
    or mixes them with the new run's files."""
    target = out / f"set-aside-{now:%Y%m%dT%H%M%S}"
    n = 1
    while target.exists():
        target = out / f"set-aside-{now:%Y%m%dT%H%M%S}-{n}"
        n += 1
    target.mkdir()
    state = out / "train-state.pt"
    for path in sorted(out.iterdir()):
        if path.name in KEEP or path.name.startswith("set-aside-") or path == state:
            continue
        path.rename(target / path.name)
    # Last: if a rename above fails, the state is still in place and the next attempt refuses again.
    if state.exists():
        state.rename(target / state.name)
    return target
