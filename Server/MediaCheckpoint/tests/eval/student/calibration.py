"""Score calibration for the on-device student: pure Python, no torch.

The student's raw score and the checkpoint's `vit` score rank images
similarly but sit on different scales: v1's operating point at 15% FPR is
0.346 for the student and 0.431 for vit. A user-facing threshold (the device
default is 0.6) must mean the same on both backends, so the student ships
with a monotone map g, fitted so that g(student score) approximates the vit
score on the training holdout.

Two ways to fit g, both monotone, compressed to at most MAX_KNOTS
piecewise-linear knots and anchored at (0, 0) and (1, 1). Neither changes
which image scores higher, so recall at a given false-positive rate is
unchanged; they change only what a threshold means.

- `fit_quantiles` (the default): equipercentile matching. Student quantile q
  maps to the target's quantile q, so a threshold flags the same share of
  images on both backends. Fitted on pass images only (`--match pass`), it
  matches false-positive rates.
- `fit` (isotonic regression, pool-adjacent-violators): least-squares
  E[target | student]. It regresses toward the mean, which pulls scores away
  from the tails a threshold sits in. On v1 it widened the FPR gap to vit
  (8.0% against 13.5% at 0.5), so it is kept only for comparison.

The same table format is read by StillMedia's ScoreCalibration (Swift),
which refuses a table that breaks any rule in `validate`.
"""
from __future__ import annotations

import bisect

MAX_KNOTS = 32
FORMAT = "still.calibration.v1"


def pav(xs: list[float], ys: list[float]) -> tuple[list[float], list[float]]:
    """Isotonic (non-decreasing) least-squares fit of ys on xs.

    Returns (block_x, block_y): one point per pooled block, x the block's
    mean input and y its fitted value, both sorted.
    """
    if len(xs) != len(ys) or not xs:
        raise ValueError("pav needs equal, non-empty inputs")
    pairs = sorted(zip(xs, ys))
    # Each block: [sum_x, sum_y, count]
    blocks: list[list[float]] = []
    for x, y in pairs:
        blocks.append([x, y, 1.0])
        while len(blocks) > 1 and blocks[-2][1] / blocks[-2][2] > blocks[-1][1] / blocks[-1][2]:
            sx, sy, n = blocks.pop()
            blocks[-1][0] += sx
            blocks[-1][1] += sy
            blocks[-1][2] += n
    return [b[0] / b[2] for b in blocks], [b[1] / b[2] for b in blocks]


def interpolate(knots: list[list[float]], x: float) -> float:
    """Piecewise-linear value of the knots at x, clamped to [0, 1]."""
    x = min(1.0, max(0.0, x))
    xs = [k[0] for k in knots]
    i = bisect.bisect_right(xs, x)
    if i <= 0:
        return knots[0][1]
    if i >= len(knots):
        return knots[-1][1]
    (x0, y0), (x1, y1) = knots[i - 1], knots[i]
    return y0 if x1 == x0 else y0 + (y1 - y0) * (x - x0) / (x1 - x0)


def fit(student: list[float], target: list[float], max_knots: int = MAX_KNOTS) -> list[list[float]]:
    """Knots for g: isotonic fit, sampled at student-score quantiles, anchored."""
    bx, by = pav(student, target)
    inner = max(0, max_knots - 2)
    # Sample at evenly spaced quantiles of the fitted blocks' inputs.
    picks = sorted({round(i * (len(bx) - 1) / max(1, inner - 1)) for i in range(inner)}) if inner and len(bx) > 1 else []
    knots = [[0.0, 0.0]]
    for i in picks:
        x, y = round(bx[i], 6), round(by[i], 6)
        if 0.0 < x < 1.0:
            knots.append([x, y])
    knots.append([1.0, 1.0])
    # Enforce the rules exactly: strictly increasing x, non-decreasing y in [0, 1].
    out = [knots[0]]
    for x, y in knots[1:]:
        if x <= out[-1][0]:
            continue
        out.append([x, min(1.0, max(out[-1][1], y))])
    out[-1] = [1.0, 1.0]
    validate(out)
    return out


def _quantile(sorted_values: list[float], q: float) -> float:
    if not sorted_values:
        raise ValueError("empty sample")
    pos = q * (len(sorted_values) - 1)
    lo = int(pos)
    hi = min(lo + 1, len(sorted_values) - 1)
    return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (pos - lo)


def fit_quantiles(student: list[float], target: list[float], max_knots: int = MAX_KNOTS) -> list[list[float]]:
    """Knots mapping each student quantile to the same target quantile.

    The samples needn't be paired or the same size. Inner knots sit at evenly
    spaced quantile levels, so the map is densest where most images score.
    """
    xs, ys = sorted(student), sorted(target)
    inner = max(0, max_knots - 2)
    knots = [[0.0, 0.0]]
    for k in range(1, inner + 1):
        q = k / (inner + 1)
        x, y = round(_quantile(xs, q), 6), round(_quantile(ys, q), 6)
        if 0.0 < x < 1.0 and x > knots[-1][0]:
            knots.append([x, min(1.0, max(knots[-1][1], y))])
    knots.append([1.0, 1.0])
    validate(knots)
    return knots


def validate(knots: list[list[float]]) -> None:
    """The rules StillMedia enforces. Raises ValueError on the first broken one."""
    if not (2 <= len(knots) <= MAX_KNOTS):
        raise ValueError(f"needs 2 to {MAX_KNOTS} knots, got {len(knots)}")
    if knots[0] != [0.0, 0.0] or knots[-1] != [1.0, 1.0]:
        raise ValueError("must start at (0, 0) and end at (1, 1)")
    for (x0, y0), (x1, y1) in zip(knots, knots[1:]):
        if not x1 > x0:
            raise ValueError("x must strictly increase")
        if y1 < y0:
            raise ValueError("y must not decrease")
        if not (0.0 <= y1 <= 1.0):
            raise ValueError("y must stay within [0, 1]")


def apply(knots: list[list[float]], scores: list[float]) -> list[float]:
    return [interpolate(knots, s) for s in scores]
