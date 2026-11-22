"""Gate the capture's use in training (X and Instagram images).

Every capture folder holds a `.still-xcapture` marker. split.py and train.py call `refuse_capture` on
every image folder they use and stop at a capture folder unless STILL_XCAPTURE_TRAINING_APPROVED=yes.
The maintainer gave that approval on 17 November 2026 (APPROVAL below). The variable is set only in the
training units' environment, so every other path still refuses. The frozen X-test (`is_xtest`) is
refused even with the approval. Instagram images were approved the same day under the same rules
(APPROVAL_INSTAGRAM), with their own frozen test split, IG-test, by the same hash rule. Instagram video
frames are not approved and the capture doesn't take them.

Each index row's `source` is "x" or "instagram". Rows from before the field existed are X. A null or
unknown source is excluded from training and from both test splits (fail closed). An Instagram row is
used only when its `kind` is "post": a "thumbnail" is a video poster image, and Instagram video frames
are not approved.

These rules are enforced twice: by xdata.py when it writes training rows, and by train.py on every
capture image it is given (`CaptureCheck`), whatever CSV the image came from. No capture image is
trained on until the child-screen amendment in docs/ON-DEVICE-MODEL.md is merged
(`CHILD_SCREEN_AMENDMENT_MERGED`).
"""
from __future__ import annotations

import hashlib
import json
import math
import os
from functools import lru_cache
from pathlib import Path

MARKER = ".still-xcapture"
APPROVAL = {"date": "2026-11-17", "by": "the maintainer",
            "words": "make it super super good, you can get and use data from my X",
            "scope": "train on X-train; X-test (hash-frozen 20%) never trained on; 30-day retention"}
APPROVAL_INSTAGRAM = {"date": "2026-11-17", "by": "the maintainer", "words": "yes",
                      "scope": "Instagram images (not video frames), the X rules exactly: teacher labels only, "
                               "aggregate reports, 30-day retention, IG-test (hash-frozen 20%) never trained on"}
APPROVALS = {"x": APPROVAL, "instagram": APPROVAL_INSTAGRAM}
TEST_SPLIT = {"x": "xtest", "instagram": "igtest"}
XTEST_CUTOFF = 51  # of 256: 19.9%. The same cut makes X-test and IG-test.
# Set by the PR that merged the child-screen amendment (docs/ON-DEVICE-MODEL.md, "Amendment:
# calibrating the child screen"), 17 November 2026. Before it, no capture or new image trained.
CHILD_SCREEN_AMENDMENT_MERGED = True
# The screen it settled, design (c): a linear probe on CLIP-L/14 image embeddings. Pinned by the
# file's hash: a changed file (weights, thresholds, embedding or CLIP weights) matches no screen result,
# so every image fails closed until a new amendment pins the new file.
SCREEN_FILE = Path(__file__).with_name("child_screen_c.json")
SCREEN_SHA256 = "b60387631461cc3334f7582cbe71dec23488dd74458af57c140f1e807c23d187"
# A teacher score above this (middle band or positive), or no teacher score, uses the strict threshold:
# the counterpart of the pre-registered "half-threshold" rule for teacher-positive and band images.
STRICT_ABOVE_TEACHER = 0.3


@lru_cache(maxsize=1)
def _pinned_bytes() -> bytes | None:
    try:
        body = SCREEN_FILE.read_bytes()
    except OSError:
        return None
    return body if hashlib.sha256(body).hexdigest() == SCREEN_SHA256 else None


def pinned_screen() -> dict | None:
    """A fresh copy of the screen if the file's hash is the pinned one; otherwise None, and every
    image fails closed."""
    body = _pinned_bytes()
    return None if body is None else json.loads(body)


pinned_screen.cache_clear = _pinned_bytes.cache_clear  # tests reset the cached file


def require_pinned_screen() -> dict:
    """For runs that use the screen: refuse at start rather than silently excluding every image."""
    screen = pinned_screen()
    if screen is None:
        raise SystemExit("refusing: the child screen file is missing or doesn't match its pinned hash")
    return screen


def strict_for(teacher_score) -> bool:
    """Strict unless the teacher score is a finite number in [0, 0.3]."""
    if not isinstance(teacher_score, (int, float)) or isinstance(teacher_score, bool):
        return True
    try:
        if not math.isfinite(float(teacher_score)):
            return True
    except OverflowError:
        return True
    if not 0.0 <= teacher_score <= 1.0:
        return True
    return teacher_score > STRICT_ABOVE_TEACHER


def source_of(row: dict) -> str | None:
    """"x" or "instagram"; None (excluded everywhere) for a null or unknown source, or an Instagram
    row that isn't a post image."""
    if "source" not in row:
        return "x"
    src = row["source"]
    if not isinstance(src, str) or src not in APPROVALS:
        return None
    if src == "instagram" and row.get("kind") != "post":
        return None
    return src


def placement(row: dict) -> str:
    """'train', 'xtest', 'igtest' or 'excluded'."""
    src = source_of(row)
    if src is None:
        return "excluded"
    return TEST_SPLIT[src] if is_xtest(row["sha256"]) else "train"


def is_screen_result(entry) -> bool:
    """A result from the pinned screen with a usable score."""
    if not isinstance(entry, dict) or entry.get("screen_sha256") != SCREEN_SHA256:
        return False
    v = entry.get("logit")
    if not isinstance(v, (int, float)) or isinstance(v, bool):
        return False
    try:
        return math.isfinite(float(v))
    except OverflowError:
        return False


def screen_passes(entry: dict | None, strict: bool = True) -> bool:
    """The child screen, failing closed: no result, a result from another screen, an unusable score,
    or a missing or changed screen file all exclude the image."""
    screen = pinned_screen()
    if screen is None or not is_screen_result(entry):
        return False
    try:
        return float(entry["logit"]) < screen["strict_threshold_logit" if strict else "threshold_logit"]
    except (OverflowError, ValueError, TypeError):
        return False


def screen_passes_all(entries: list[dict], strict: bool = True) -> bool:
    """Several screen results for one image (a re-screen appends): it passes only if every result from
    the pinned screen does, and there is at least one."""
    mine = [e for e in entries if isinstance(e, dict) and e.get("screen_sha256") == SCREEN_SHA256]
    return bool(mine) and all(screen_passes(e, strict) for e in mine)


# The most restrictive placement wins when one image has several index rows.
_STRICTNESS = {"excluded": 3, "xtest": 2, "igtest": 2, "train": 0}


def placement_all(rows: list[dict]) -> str:
    """Placement of an image from all its index rows: 'train' only if every row says train."""
    if not rows:
        return "excluded"
    return max((placement(r) for r in rows), key=lambda w: _STRICTNESS[w])


def jsonl_by_sha(path: Path) -> dict[str, list[dict]]:
    """Every row of a JSONL file, grouped by sha256 in file order. Shared by xdata.py and
    CaptureCheck so both read the index and the screen the same way."""
    out: dict[str, list[dict]] = {}
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return out
    for line in lines:
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict) and isinstance(r.get("sha256"), str):
            out.setdefault(r["sha256"], []).append(r)
    return out


def capture_root(folder: str | os.PathLike) -> Path | None:
    """The capture folder holding this path, after resolving symlinks, so a link elsewhere that
    points into the capture is still a capture image."""
    p = Path(os.path.realpath(folder))
    return next((q for q in (p, *p.parents) if (q / MARKER).exists()), None)


class NewImageScreen:
    """The pre-registered child screen for *new* training images that aren't capture images (every
    --extra-split row, e.g. v2b's Open Images extras): no such row trains until the child-screen
    amendment is merged, and then only with a passing screen result in the given screen file(s)
    (JSONL of {"sha256", "screen_sha256", "logit"} from child_calibrate.py screen). Fails closed;
    messages carry no ids."""

    def __init__(self, paths: list[str]) -> None:
        if paths:
            require_pinned_screen()
        self.results: dict[str, list[dict]] = {}
        for path in paths:
            for sha, rows in jsonl_by_sha(Path(path)).items():
                self.results.setdefault(sha, []).extend(rows)

    def passes(self, sha: str, strict: bool = True) -> bool:
        """False (the image is left out and counted) without a passing result. While the amendment
        isn't merged, no new image trains at all: that refuses the run."""
        if not CHILD_SCREEN_AMENDMENT_MERGED:
            raise SystemExit("refusing: new training images (--extra-split) need the child screen settled by the "
                             "child-screen amendment (docs/ON-DEVICE-MODEL.md), which isn't merged")
        return screen_passes_all(self.results.get(sha, []), strict)


def refuse_capture_manifest(manifest: str | os.PathLike, rows: list[dict], purpose: str) -> None:
    """For tools that fit anything other than through train.py (head.py): refuse a manifest that
    lives in a capture folder, or whose rows point at capture images. Messages carry no ids."""
    if capture_root(os.path.dirname(os.path.abspath(manifest))) is not None:
        raise SystemExit(f"refusing {purpose}: the manifest is from the capture")
    if any(r.get("file") and is_capture_file(r["file"]) for r in rows):
        raise SystemExit(f"refusing {purpose}: the manifest lists capture images")


class CaptureCheck:
    """train.py's check on every capture image, independent of the CSV it came from: the gate, a
    known source and kind, the training side of the hash split, and the child screen. Each capture
    folder's index and derived/child.jsonl are read once."""

    def __init__(self) -> None:
        self._roots: dict[Path, tuple[dict, dict]] = {}

    def source(self, folder: str | os.PathLike, sha: str, strict: bool = True) -> str:
        """The image's source if it may be trained on; otherwise SystemExit. No ids in messages."""
        if not CHILD_SCREEN_AMENDMENT_MERGED:
            raise SystemExit("refusing: no capture image is trained on until the child-screen amendment "
                             "(docs/ON-DEVICE-MODEL.md) is merged")
        require_pinned_screen()
        root = capture_root(folder)
        if root is None:
            raise SystemExit("refusing: a capture image's capture folder could not be found")
        if root not in self._roots:
            self._roots[root] = (jsonl_by_sha(root / "index.jsonl"), jsonl_by_sha(root / "derived" / "child.jsonl"))
        index, child = self._roots[root]
        rows = index.get(sha)
        if not rows:
            raise SystemExit("refusing: a capture image in the training rows is not in its capture index")
        where = placement_all(rows)
        if where != "train":
            raise SystemExit(f"refusing: a capture image in the training rows is {where}, never trained on")
        if not screen_passes_all(child.get(sha, []), strict):
            raise SystemExit("refusing: a capture image in the training rows has no passing child screen")
        return source_of(rows[0])


def is_xtest(sha: str) -> bool:
    return int(sha[:2], 16) < XTEST_CUTOFF


def is_capture(folder: str | os.PathLike) -> bool:
    p = Path(folder)
    return any((q / MARKER).exists() for q in (p, *p.parents)) or capture_root(folder) is not None


def is_capture_file(path: str | os.PathLike) -> bool:
    """True for a file in a capture folder, or a symlink to one."""
    return is_capture(os.path.dirname(path)) or capture_root(os.path.dirname(os.path.realpath(path))) is not None


def refuse_capture(folder: str | os.PathLike, purpose: str) -> None:
    if is_capture(folder) and os.environ.get("STILL_XCAPTURE_TRAINING_APPROVED") != "yes":
        raise SystemExit(f"refusing to use the X capture for {purpose}: training on it needs "
                         "STILL_XCAPTURE_TRAINING_APPROVED=yes (set only in the training units)")
