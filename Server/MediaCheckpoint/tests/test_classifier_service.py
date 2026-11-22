"""Classifier startup behavior. Run in the classifier image if needed."""

import asyncio
import os
import sys
import unittest

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", os.path.join(os.path.dirname(__file__), "..", "classifier")))
try:
    import service
    HAVE_SERVICE = True
except ImportError:
    HAVE_SERVICE = False


@unittest.skipUnless(HAVE_SERVICE, "requires the classifier dependencies")
class ClassifierStartupTests(unittest.TestCase):
    def test_warmup_runs_each_backbone_before_serving(self):
        calls = []

        def backbone(images):
            calls.append(len(images))
            return [{"score": 0.0}]

        previous = service.WARM_MODEL
        service.WARM_MODEL = True
        try:
            app = service.make_app([], {"a": backbone, "b": backbone}, {})
            async def start():
                async with app.router.lifespan_context(app):
                    pass
            asyncio.run(start())
        finally:
            service.WARM_MODEL = previous
        self.assertEqual(calls, [1, 1])


if __name__ == "__main__":
    unittest.main()
