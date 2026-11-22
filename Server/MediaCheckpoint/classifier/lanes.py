"""
Inference lanes for the classifier service. Stdlib only, so it is testable
without the model dependencies.

Two limits:

- `total` inference slots, shared by every request (MAX_CONCURRENT);
- a video lane of at most `video_max` holders, which covers a video's frame
  extraction (ffprobe/ffmpeg) *and* its inference.

`video_max` is always below `total`, so video can never hold every inference
slot: an image needs one free slot and never waits behind more than
`video_max` videos. Bounding the video lane also bounds concurrent ffmpeg
decodes, which before ran unbounded outside the inference semaphore and
competed with image decoding for CPU.

`Stages` records where a request's time went (lane queue, decode, slot wait,
inference) for the log line and the response. Timing only, no content.
"""

from __future__ import annotations

import threading
import time
from contextlib import contextmanager, nullcontext
from typing import Iterator


class Stages:
    """Milliseconds per stage of one request."""

    def __init__(self) -> None:
        self.ms: dict[str, int] = {}
        self._t = time.monotonic()

    def mark(self, stage: str) -> None:
        now = time.monotonic()
        self.ms[stage] = self.ms.get(stage, 0) + int((now - self._t) * 1000)
        self._t = now

    def text(self) -> str:
        return " ".join(f"{k}={v}" for k, v in self.ms.items())


class Lanes:
    def __init__(self, total: int, video_max: int) -> None:
        total = max(1, int(total))
        # With a single slot there is nothing to reserve; video then shares it.
        self.video_max = max(1, min(int(video_max), total - 1)) if total > 1 else 1
        self.total = total
        self._slots = threading.BoundedSemaphore(total)
        self._video = threading.BoundedSemaphore(self.video_max)

    @contextmanager
    def video(self, is_video: bool, stages: Stages) -> Iterator[None]:
        """Held for a video's whole decode and inference; a no-op for images."""
        if not is_video:
            with nullcontext():
                yield
            return
        with self._video:
            stages.mark("queue")
            yield

    @contextmanager
    def infer(self, stages: Stages) -> Iterator[None]:
        with self._slots:
            stages.mark("wait")
            yield
