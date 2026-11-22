"""Opt-in capture of X and Instagram post images for the on-device student's evaluation set.

The maintainer approved this on 17 November 2026 for evaluation and calibration, with 30-day retention and no human review (7 days at first; 30 from the same day). Training on it
was approved separately the same day. Rules this module keeps:

- Off by default. It's on only when XCAPTURE_DIR is set (the docker-compose.xcapture.yml override)
  and that folder exists, is a directory and is writable. Otherwise it does nothing.
- Never on the request path, and it never changes a decision. `offer` copies the bytes into a
  bounded queue and returns at once; a full queue drops the item and counts it. A background
  thread does all disk work. Every exception is swallowed and counted.
- Only what the checkpoint already classified: pbs.twimg.com post images and video thumbnails,
  and Instagram images (never Instagram video frames, never profile pictures). The caller decides
  that. Instagram images were approved on 17 November 2026 under exactly the X rules.
- Stores the image under its SHA-256 (mode 0600) and one index line: sha256, content type, bytes,
  captured_at and the checkpoint's score and explicit flag. No URL, path, account or client IP.
- Stops at the item or byte cap, and below a free-disk floor (50 GiB by default) checked before every
  write. No rotation; deletion is scripts/xcapture_retention.py's job (30 days).
- Each index row says where the image came from without identifying anyone: the checkpoint's device
  id (`device`, e.g. "device-1"), whether it was a video thumbnail or a post image (`kind`), and the
  platform (`source`: "x" or "instagram"; anything else is stored as null). Rows written before
  `source` existed are X. Training excludes rows whose source is null or unknown (fail closed), and
  keeps a separate frozen test split per source.
"""
from __future__ import annotations

import fcntl
import hashlib
import shutil
import json
import logging
import os
import queue
import threading
import time

log = logging.getLogger("still.xcapture")

INDEX = "index.jsonl"
# Present in every capture folder. Training scripts refuse any image folder that has it
# (eval and calibration only, never training, unless the maintainer approves separately).
MARKER = ".still-xcapture"
SOURCES = ("x", "instagram")
# Which client fetched the image (CAPTURE_CLIENTS in the checkpoint): the maintainer's phone, a
# desktop browser, or the feed scroller (autoscroll/). Anything else is stored as null.
CLIENTS = ("phone", "desktop", "scroller")
EXTENSIONS = {"image/jpeg": ".jpg", "image/png": ".png", "image/webp": ".webp", "image/gif": ".gif"}


class Capture:
    def __init__(self, directory: str | None, max_items: int = 2000, max_bytes: int = 1 << 30,
                 queue_size: int = 32, start_thread: bool = True, owner: tuple[int, int] | None = None,
                 min_free_bytes: int = 50 << 30):
        # The checkpoint runs as root; files are handed to the host user so the user-level
        # retention job can read the index and delete them.
        self.owner = owner
        self.counts = {"captured": 0, "duplicates": 0, "dropped_full_queue": 0, "errors": 0, "skipped_capped": 0,
                       "skipped_low_disk": 0}
        self.min_free_bytes = min_free_bytes
        self.max_items, self.max_bytes = max_items, max_bytes
        self.directory = directory if directory and os.path.isdir(directory) and os.access(directory, os.W_OK) else None
        self.enabled = self.directory is not None
        self.capped = False
        self._queue: queue.Queue = queue.Queue(maxsize=queue_size)
        self._seen: set[str] = set()
        self._items, self._bytes = 0, 0
        if directory and not self.enabled:
            log.warning("xcapture: XCAPTURE_DIR is set but not a writable directory; capture stays off")
        if self.enabled:
            try:
                fd = os.open(os.path.join(self.directory, MARKER), os.O_WRONLY | os.O_CREAT, 0o600)
                self._own(fd)
                os.close(fd)
            except Exception:  # noqa: BLE001
                self.counts["errors"] += 1
            self._load_index()
            if start_thread:
                threading.Thread(target=self._worker, name="xcapture", daemon=True).start()
            log.info(f"xcapture: on, {self._items} items and {self._bytes} bytes already held, "
                     f"caps {self.max_items} items / {self.max_bytes} bytes")

    @classmethod
    def from_env(cls) -> "Capture":
        owner = None
        if os.environ.get("XCAPTURE_OWNER"):
            uid, _, gid = os.environ["XCAPTURE_OWNER"].partition(":")
            owner = (int(uid), int(gid or uid))
        return cls(os.environ.get("XCAPTURE_DIR") or None,
                   int(os.environ.get("XCAPTURE_MAX_ITEMS", "20000")),
                   int(os.environ.get("XCAPTURE_MAX_BYTES", str(10 << 30))), owner=owner,
                   min_free_bytes=int(os.environ.get("XCAPTURE_MIN_FREE_BYTES", str(50 << 30))))

    def _own(self, fd: int) -> None:
        if self.owner and os.geteuid() == 0:
            os.fchown(fd, *self.owner)

    def _load_index(self) -> None:
        try:
            with open(os.path.join(self.directory, INDEX), encoding="utf-8") as f:
                for line in f:
                    try:
                        row = json.loads(line)
                    except ValueError:
                        continue
                    self._seen.add(row.get("sha256", ""))
                    self._items += 1
                    self._bytes += int(row.get("bytes", 0))
        except FileNotFoundError:
            pass
        except Exception:  # noqa: BLE001
            self.counts["errors"] += 1
        self.capped = self._items >= self.max_items or self._bytes >= self.max_bytes

    def offer(self, body: bytes, content_type: str, score, explicit, device: str | None = None,
              kind: str | None = None, source: str | None = None, client: str | None = None) -> None:
        """Called on the response path. Constant time, never raises, never blocks."""
        try:
            if not self.enabled:
                return
            if self.capped:
                self.counts["skipped_capped"] += 1
                return
            self._queue.put_nowait((bytes(body), content_type.split(";")[0].strip().lower(), score, explicit,
                                    int(time.time()), device, kind, source, client))
        except queue.Full:
            self.counts["dropped_full_queue"] += 1
        except Exception:  # noqa: BLE001
            self.counts["errors"] += 1

    def _worker(self) -> None:
        while True:
            self._drain_one(self._queue.get())

    def _drain_one(self, item: tuple) -> None:
        try:
            self.write(*item)
        except Exception:  # noqa: BLE001
            self.counts["errors"] += 1

    def write(self, body: bytes, content_type: str, score, explicit, captured_at: int,
              device: str | None = None, kind: str | None = None, source: str | None = None,
              client: str | None = None) -> None:
        """Disk work for one item. Raises on I/O errors (the worker counts them)."""
        if self.capped:
            self.counts["skipped_capped"] += 1
            return
        if shutil.disk_usage(self.directory).free - len(body) < self.min_free_bytes:
            # Below the floor nothing is written; capture resumes by itself once space is back.
            if self.counts["skipped_low_disk"] == 0:
                log.warning("xcapture: free disk below the floor; not capturing")
            self.counts["skipped_low_disk"] += 1
            return
        if self._items + 1 > self.max_items or self._bytes + len(body) > self.max_bytes:
            self.capped = True
            self.counts["skipped_capped"] += 1
            log.warning(f"xcapture: cap reached at {self._items} items / {self._bytes} bytes; capture stopped")
            return
        sha = hashlib.sha256(body).hexdigest()
        if sha in self._seen:
            self.counts["duplicates"] += 1
            return
        name = sha + EXTENSIONS.get(content_type, ".bin")
        final = os.path.join(self.directory, name)
        tmp = final + ".part"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            self._own(fd)
            os.write(fd, body)
        finally:
            os.close(fd)
        os.replace(tmp, final)
        row = {"sha256": sha, "file": name, "ct": content_type, "bytes": len(body), "captured_at": captured_at,
               "score": None if score is None else round(float(score), 5),
               "explicit": None if explicit is None else bool(explicit),
               "device": device if isinstance(device, str) and len(device) <= 64 else None,
               "kind": kind if kind in ("thumbnail", "post") else None,
               "source": source if source in SOURCES else None,
               "client": client if client in CLIENTS else None}
        fd = os.open(os.path.join(self.directory, INDEX), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        try:
            self._own(fd)
            fcntl.flock(fd, fcntl.LOCK_EX)  # retention rewrites the index under the same lock
            os.write(fd, (json.dumps(row) + "\n").encode())
        finally:
            os.close(fd)
        self._seen.add(sha)
        self._items += 1
        self._bytes += len(body)
        self.counts["captured"] += 1
        if self.counts["captured"] % 100 == 0:
            log.info(f"xcapture: {self.counts}")

    def status(self) -> dict:
        return {"enabled": self.enabled, "capped": self.capped, "items": self._items, "bytes": self._bytes,
                **self.counts}
