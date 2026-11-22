"""Resuming a training run on the GPU restores its RNG state (train.py, PR #71).

Needs torch and CUDA, so it runs in the eval image on the PC's GPU and is skipped in CI."""
import os
import random
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "eval", "student"))
try:
    import torch
    HAVE_CUDA = torch.cuda.is_available()
except ImportError:
    HAVE_CUDA = False


@unittest.skipUnless(HAVE_CUDA, "needs torch with CUDA (eval image on the GPU)")
class GPUResumeTests(unittest.TestCase):
    def test_rng_state_saved_on_cpu_restores_after_a_cuda_map_location_load(self):
        import train

        torch.manual_seed(7)
        random.seed(7)
        saved = {"torch_rng": torch.get_rng_state(), "python_rng": random.getstate()}
        expected = (torch.rand(3), random.random())
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "state.pt")
            torch.save(saved, path)
            state = torch.load(path, map_location=torch.device("cuda"), weights_only=False)
        self.assertEqual(state["torch_rng"].device.type, "cuda", "the load really moved it to the GPU")
        torch.manual_seed(999)
        random.seed(999)
        train.restore_rng_state(state)
        got = (torch.rand(3), random.random())
        self.assertTrue(torch.equal(got[0], expected[0]))
        self.assertEqual(got[1], expected[1])


if __name__ == "__main__":
    unittest.main()
