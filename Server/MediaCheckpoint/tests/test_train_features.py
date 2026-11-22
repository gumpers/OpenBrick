"""v3f feature distillation in train.py: the logits are unchanged, and the feature loss behaves.

Needs torch and timm, so it runs in the eval image and is skipped in CI."""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "eval", "student"))
try:
    import timm  # noqa: F401
    import torch
    HAVE = True
except ImportError:
    HAVE = False


@unittest.skipUnless(HAVE, "needs torch and timm (eval image)")
class FeatureDistillationTests(unittest.TestCase):
    def setUp(self):
        import train
        from common import build_student
        self.train = train
        torch.manual_seed(0)
        self.model = build_student("mobilenetv3_large_100").eval()

    def test_student_forward_gives_the_same_logits_as_the_model(self):
        x = torch.randn(2, 3, 224, 224)
        with torch.no_grad():
            logits, feats = self.train.student_forward(self.model, x)
            self.assertTrue(torch.allclose(logits, self.model(x), atol=1e-5))
        self.assertEqual(tuple(feats.shape), (2, self.model.head_hidden_size))
        self.assertEqual(self.model.head_hidden_size, 1280)

    def test_feature_loss(self):
        feats = torch.randn(3, 4)
        proj = torch.nn.Linear(4, 4, bias=False)
        with torch.no_grad():
            proj.weight.copy_(torch.eye(4))
        ft = feats.clone()
        ft[2] = -feats[2]
        fm = torch.tensor([True, True, False])
        self.assertAlmostEqual(float(self.train.feature_loss(proj, feats, ft, fm)), 0.0, places=5,
                               msg="only images with a teacher embedding count")
        self.assertAlmostEqual(float(self.train.feature_loss(proj, feats, ft, torch.tensor([False, False, True]))), 2.0,
                               places=5)
        self.assertEqual(float(self.train.feature_loss(proj, feats, ft, torch.zeros(3, dtype=torch.bool))), 0.0)


@unittest.skipUnless(HAVE, "needs torch and timm (eval image)")
class EmaTests(unittest.TestCase):
    def test_ema_update_averages_parameters_and_copies_buffers(self):
        import train
        model = torch.nn.Sequential(torch.nn.Linear(2, 2), torch.nn.BatchNorm1d(2))
        ema = torch.nn.Sequential(torch.nn.Linear(2, 2), torch.nn.BatchNorm1d(2))
        with torch.no_grad():
            for e in ema.parameters():
                e.fill_(1.0)
            for m in model.parameters():
                m.fill_(3.0)
            model[1].running_mean.fill_(5.0)
        train.ema_update(ema, model, 0.75)
        for e in ema.parameters():
            self.assertTrue(torch.allclose(e, torch.full_like(e, 1.5)), "0.75 * 1 + 0.25 * 3")
        self.assertTrue(torch.equal(ema[1].running_mean, model[1].running_mean))

if __name__ == "__main__":
    unittest.main()
