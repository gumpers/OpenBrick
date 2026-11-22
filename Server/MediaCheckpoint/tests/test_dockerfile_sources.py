"""Every runtime file in checkpoint/ must be copied into the image.

The image lists its files explicitly, so a new module that is imported by the
addon but missing from the COPY line passes unit tests (which import from the
source tree) and then fails at container start.
"""

from __future__ import annotations

import os
import re
import unittest

CHECKPOINT = os.path.join(os.path.dirname(__file__), "..", "checkpoint")
# Build-only or entrypoint files handled by their own COPY lines.
NOT_IN_APP_COPY = {"Dockerfile", "entrypoint.sh"}


class DockerfileSourcesTests(unittest.TestCase):
    def test_every_checkpoint_runtime_file_is_copied(self):
        with open(os.path.join(CHECKPOINT, "Dockerfile"), encoding="utf-8") as f:
            dockerfile = f.read()
        copied: set[str] = set()
        for line in dockerfile.splitlines():
            m = re.match(r"\s*COPY\s+(.+?)\s+/app/\s*$", line)
            if m:
                copied.update(m.group(1).split())
        runtime = {
            name for name in os.listdir(CHECKPOINT)
            if not name.startswith((".", "__")) and name not in NOT_IN_APP_COPY
            and os.path.isfile(os.path.join(CHECKPOINT, name))
        }
        self.assertEqual(sorted(runtime - copied), [], "add these to the Dockerfile COPY line")
        self.assertEqual(sorted(copied - runtime), [], "COPY lists files that do not exist")


if __name__ == "__main__":
    unittest.main()
