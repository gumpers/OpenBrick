"""Score calibration for the on-device student (eval/student/calibration.py)."""
import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "eval" / "student"))
import calibration  # noqa: E402


class CalibrationTests(unittest.TestCase):
    def test_pav_is_non_decreasing_and_pools_violators(self):
        bx, by = calibration.pav([0.1, 0.2, 0.3, 0.4], [0.2, 0.1, 0.4, 0.3])
        self.assertEqual(by, sorted(by))
        self.assertEqual(len(bx), 2)
        self.assertAlmostEqual(by[0], 0.15)
        self.assertAlmostEqual(by[1], 0.35)

    def test_fit_recovers_a_monotone_scale_change(self):
        rng = random.Random(7)
        xs = [rng.random() for _ in range(2000)]
        # The student's 0.35 should mean the checkpoint's 0.5: y = min(1, x / 0.7).
        ys = [min(1.0, x / 0.7) for x in xs]
        knots = calibration.fit(xs, ys)
        calibration.validate(knots)
        self.assertLessEqual(len(knots), calibration.MAX_KNOTS)
        self.assertAlmostEqual(calibration.interpolate(knots, 0.35), 0.5, delta=0.03)
        self.assertEqual(calibration.interpolate(knots, 0.0), 0.0)
        self.assertEqual(calibration.interpolate(knots, 1.0), 1.0)

    def test_fit_never_reorders_images(self):
        rng = random.Random(3)
        xs = [rng.random() for _ in range(500)]
        ys = [min(1.0, max(0.0, x + rng.gauss(0, 0.2))) for x in xs]
        knots = calibration.fit(xs, ys)
        out = calibration.apply(knots, sorted(xs))
        self.assertEqual(out, sorted(out))

    def test_quantile_map_matches_threshold_shares(self):
        rng = random.Random(11)
        student = [rng.betavariate(1, 4) for _ in range(3000)]
        target = [rng.betavariate(2, 3) for _ in range(2500)]  # different size, not paired
        knots = calibration.fit_quantiles(student, target)
        calibration.validate(knots)
        mapped = calibration.apply(knots, student)
        for t in (0.3, 0.5, 0.6, 0.8):
            share_student = sum(v >= t for v in mapped) / len(mapped)
            share_target = sum(v >= t for v in target) / len(target)
            self.assertAlmostEqual(share_student, share_target, delta=0.03, msg=f"threshold {t}")

    def test_quantile_map_is_monotone_and_anchored(self):
        rng = random.Random(5)
        knots = calibration.fit_quantiles([rng.random() ** 3 for _ in range(400)], [rng.random() for _ in range(400)])
        self.assertEqual(knots[0], [0.0, 0.0])
        self.assertEqual(knots[-1], [1.0, 1.0])
        out = calibration.apply(knots, [i / 100 for i in range(101)])
        self.assertEqual(out, sorted(out))

    def test_validate_rejects_every_broken_rule(self):
        bad = [
            [[0.0, 0.0]],
            [[0.0, 0.1], [1.0, 1.0]],
            [[0.0, 0.0], [0.5, 0.6], [0.5, 0.7], [1.0, 1.0]],
            [[0.0, 0.0], [0.5, 0.6], [0.6, 0.5], [1.0, 1.0]],
            [[0.0, 0.0], [0.5, 1.2], [1.0, 1.0]],
            [[0.0, 0.0]] + [[i / 40, i / 40] for i in range(1, 40)] + [[1.0, 1.0]],
        ]
        for knots in bad:
            with self.subTest(knots=knots[:3]):
                with self.assertRaises(ValueError):
                    calibration.validate(knots)

    def test_interpolate_clamps_inputs(self):
        knots = [[0.0, 0.0], [0.5, 0.8], [1.0, 1.0]]
        self.assertEqual(calibration.interpolate(knots, -1), 0.0)
        self.assertEqual(calibration.interpolate(knots, 2), 1.0)
        self.assertAlmostEqual(calibration.interpolate(knots, 0.25), 0.4)


if __name__ == "__main__":
    unittest.main()
