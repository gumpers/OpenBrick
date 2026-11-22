"""Age-signal evaluation (eval/student/age_signal.py): t_a fitting and the combine rule (stdlib)."""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "eval", "student"))
import age_signal as ag  # noqa: E402


class FitTaTests(unittest.TestCase):
    def test_releases_at_most_what_the_bar_allows(self):
        # 1,000 children, all excluded by (c): the bar (99.5%) allows releasing 5.
        cal = [(True, 0.99 - i * 0.001) for i in range(10)] + [(True, None)] * 990
        t = ag.fit_t_a(cal)
        released = sum(ex and p is not None and p >= t for ex, p in cal)
        self.assertEqual(released, 5)
        self.assertGreaterEqual((sum(ex for ex, _ in cal) - released) / len(cal), ag.CAL)

    def test_nothing_to_release_when_c_is_already_at_the_bar(self):
        cal = [(True, 0.99)] * 995 + [(False, None)] * 5  # exactly 99.5% excluded by (c)
        t = ag.fit_t_a(cal)
        self.assertFalse(any(ex and p >= t for ex, p in cal if p is not None))

    def test_no_threshold_when_c_misses_the_bar(self):
        self.assertIsNone(ag.fit_t_a([(True, 0.5)] * 990 + [(False, None)] * 10))


class CombineTests(unittest.TestCase):
    def test_only_lowers_exclusion_where_faces_all_look_adult(self):
        rows = [{"logit": 5.0, "faces": 2, "min_adult_a": 0.95},   # excluded by (c), adult faces: let back
                {"logit": 5.0, "faces": 1, "min_adult_a": 0.5},    # a face below t_a: stays excluded
                {"logit": 5.0, "faces": 0},                        # no face: stays excluded
                {"logit": 5.0, "faces": None},                     # unreadable: stays excluded
                {"logit": -5.0, "faces": 1, "min_adult_a": 0.01}]  # not excluded by (c): never added
        out = [ex for _, ex in ag.combined(rows, "min_adult_a", 0.0, 0.9)]
        self.assertEqual(out, [False, True, True, True, False])
        self.assertEqual([ex for _, ex in ag.combined(rows, "min_adult_a", 0.0, None)], [True, True, True, True, False],
                         "no t_a: (c) unchanged")


class AdditiveTests(unittest.TestCase):
    def test_additive_rule_fails_closed(self):
        r = {"logit": -9.0, "faces": 1, "min_adult_a": 0.9}
        self.assertFalse(ag.additive_excluded(r, "min_adult_a", 0.0, 0.2), "adult face, (c) below: kept")
        self.assertTrue(ag.additive_excluded({**r, "min_adult_a": 0.7}, "min_adult_a", 0.0, 0.2), "P(minor) 0.3 > 0.2")
        self.assertTrue(ag.additive_excluded({**r, "faces": 0}, "min_adult_a", 0.0, 0.2), "no face: excluded")
        self.assertTrue(ag.additive_excluded({**r, "faces": None}, "min_adult_a", 0.0, 0.2), "no result: excluded")
        self.assertTrue(ag.additive_excluded({**r, "logit": 1.0}, "min_adult_a", 0.0, 0.2), "(c) excludes")

    def test_best_point_respects_the_child_bar(self):
        rows = [{"group": "child", "logit": 1.0, "faces": 1, "min_adult_a": 0.1}] * 200 + \
               [{"group": "people", "logit": 1.0, "faces": 1, "min_adult_a": 0.95}] * 10
        best = ag.best_operating_point(rows, "min_adult_a", [0.0, 2.0], [0.1, 0.5], 0.0)
        self.assertEqual(best[2], 1.0, "a looser (c) lets the adult faces back; the child faces stay out")

if __name__ == "__main__":
    unittest.main()
