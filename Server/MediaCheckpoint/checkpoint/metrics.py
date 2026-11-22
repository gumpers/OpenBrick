"""
Counters, latency histograms and the pinning tripwire. Pure Python.

Nothing here ever holds a URL, path or media byte: labels are platform
names, device ids (operator-chosen), backend names and fixed outcome words.

Tripwire: a TLS connection that is refused, or completes and then closes
without a single request, is how an app that pins certificates (or has
stopped trusting the CA) looks from here. Per platform, over a sliding
window, if refusals outnumber successful connections (with a minimum event
count), coverage for that platform is "degraded". That is the earliest
signal that X or Instagram changed something, and what support watches.
"""

from __future__ import annotations

import threading
import time
from collections import defaultdict, deque
from typing import Optional

OUTCOMES = ("allowed", "blocked", "blocked_flagged", "failed_closed", "failed_open", "undecodable", "passed")
LATENCY_BUCKETS = (0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 20.0)


def _labels(**kv: str) -> str:
    def esc(v: str) -> str:
        return str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")

    return "{" + ",".join(f'{k}="{esc(v)}"' for k, v in sorted(kv.items())) + "}"


class Metrics:
    def __init__(self, window_sec: float = 900.0, min_events: int = 5, clock=time.time) -> None:
        self._lock = threading.Lock()
        self._clock = clock
        self.window_sec = window_sec
        self.min_events = min_events
        self.requests: dict[tuple[str, str], int] = defaultdict(int)
        self.tls_counts: dict[tuple[str, str, str], int] = defaultdict(int)
        self.cache_hits = 0
        # Classifier calls not made because the answer was certain (addon._undecodable).
        self.skipped: dict[str, int] = defaultdict(int)
        # Instagram images by CDN asset class and whether capture kept them: checks that the
        # capture allowlist matches what the web and app clients actually load (aggregate only).
        self.ig_classes: dict[tuple[str, str], int] = defaultdict(int)
        self.cache_misses = 0
        self.refused_clients = 0
        self.backend_errors: dict[str, int] = defaultdict(int)
        self.lat_count: dict[str, int] = defaultdict(int)
        self.lat_sum: dict[str, float] = defaultdict(float)
        self.lat_buckets: dict[str, list[int]] = defaultdict(lambda: [0] * len(LATENCY_BUCKETS))
        self._tls_window: dict[str, deque] = defaultdict(deque)
        # Same events per (device, platform), for the readiness probe.
        self._tls_window_dev: dict[tuple[str, str], deque] = defaultdict(deque)
        self.started = clock()

    # --- recording -----------------------------------------------------------

    def request(self, platform: str, outcome: str) -> None:
        with self._lock:
            self.requests[(platform or "unknown", outcome)] += 1

    def cache(self, hit: bool) -> None:
        with self._lock:
            if hit:
                self.cache_hits += 1
            else:
                self.cache_misses += 1

    def ig_image_class(self, asset_class: str, captured: bool) -> None:
        with self._lock:
            key = (asset_class, "yes" if captured else "no")
            if len(self.ig_classes) < 200 or key in self.ig_classes:
                self.ig_classes[key] += 1

    def classifier_skipped(self, reason: str) -> None:
        with self._lock:
            self.skipped[reason] += 1

    def client_refused(self) -> None:
        with self._lock:
            self.refused_clients += 1

    def backend(self, name: str, seconds: float, ok: bool) -> None:
        with self._lock:
            if not ok:
                self.backend_errors[name] += 1
                return
            self.lat_count[name] += 1
            self.lat_sum[name] += seconds
            buckets = self.lat_buckets[name]
            for i, edge in enumerate(LATENCY_BUCKETS):
                if seconds <= edge:
                    buckets[i] += 1

    def tls(self, device: str, platform: Optional[str], ok: bool) -> None:
        plat = platform or "unknown"
        now = self._clock()
        with self._lock:
            self.tls_counts[(device or "unknown", plat, "ok" if ok else "refused")] += 1
            for win in (self._tls_window[plat], self._tls_window_dev[(device or "unknown", plat)]):
                win.append((now, ok))
                self._trim(win, now)

    def _trim(self, win: deque, now: float) -> None:
        while win and now - win[0][0] > self.window_sec:
            win.popleft()

    # --- reading -------------------------------------------------------------

    def _state(self, win: deque, now: float) -> dict:
        self._trim(win, now)
        ok = sum(1 for _, good in win if good)
        refused = len(win) - ok
        if ok + refused == 0:
            state = "idle"
        elif refused > ok and refused >= self.min_events:
            state = "degraded"
        else:
            state = "ok"
        return {"state": state, "ok": ok, "refused": refused, "window_sec": int(self.window_sec)}

    def coverage(self, platforms: list[str]) -> dict[str, dict]:
        now = self._clock()
        with self._lock:
            return {p: self._state(self._tls_window.get(p, deque()), now) for p in platforms}

    def device_coverage(self, device: str, platforms: list[str]) -> dict[str, dict]:
        """The tripwire for one device's own connections only."""
        now = self._clock()
        with self._lock:
            return {p: self._state(self._tls_window_dev.get((device, p), deque()), now) for p in platforms}

    def prometheus(self, platforms: list[str], version: str, extra_gauges: Optional[dict] = None) -> str:
        cov = self.coverage(platforms)
        lines: list[str] = []
        add = lines.append
        add("# HELP still_info Build information.")
        add("# TYPE still_info gauge")
        add(f"still_info{_labels(version=version)} 1")
        add("# HELP still_uptime_seconds Seconds since the checkpoint started.")
        add("# TYPE still_uptime_seconds gauge")
        add(f"still_uptime_seconds {int(self._clock() - self.started)}")
        with self._lock:
            add("# HELP still_requests_total Media requests by platform and outcome.")
            add("# TYPE still_requests_total counter")
            for (plat, outcome), n in sorted(self.requests.items()):
                add(f"still_requests_total{_labels(platform=plat, outcome=outcome)} {n}")
            add("# HELP still_tls_connections_total TLS connections by device, platform and result.")
            add("# TYPE still_tls_connections_total counter")
            for (dev, plat, res), n in sorted(self.tls_counts.items()):
                add(f"still_tls_connections_total{_labels(device=dev, platform=plat, result=res)} {n}")
            add("# HELP still_clients_refused_total Connections from unknown or paused devices.")
            add("# TYPE still_clients_refused_total counter")
            add(f"still_clients_refused_total {self.refused_clients}")
            add("# HELP still_cache_total Verdict cache lookups.")
            add("# TYPE still_cache_total counter")
            add(f'still_cache_total{{result="hit"}} {self.cache_hits}')
            add(f'still_cache_total{{result="miss"}} {self.cache_misses}')
            add("# HELP still_classifier_skipped_total Classifier calls not made because the answer was certain.")
            add("# TYPE still_classifier_skipped_total counter")
            for reason, n in sorted(self.skipped.items()):
                add(f"still_classifier_skipped_total{_labels(reason=reason)} {n}")
            add("# HELP still_ig_image_class_total Instagram images by CDN asset class and whether capture kept them.")
            add("# TYPE still_ig_image_class_total counter")
            for (cls, kept), n in sorted(self.ig_classes.items()):
                add(f"still_ig_image_class_total{_labels(asset_class=cls, captured=kept)} {n}")
            add("# HELP still_classifier_errors_total Backend attempts that were unavailable.")
            add("# TYPE still_classifier_errors_total counter")
            for name, n in sorted(self.backend_errors.items()):
                add(f"still_classifier_errors_total{_labels(backend=name)} {n}")
            add("# HELP still_classifier_latency_seconds Successful classifier call latency.")
            add("# TYPE still_classifier_latency_seconds histogram")
            for name in sorted(self.lat_count):
                for edge, n in zip(LATENCY_BUCKETS, self.lat_buckets[name]):
                    add(f"still_classifier_latency_seconds_bucket{_labels(backend=name, le=str(edge))} {n}")
                add(f"still_classifier_latency_seconds_bucket{_labels(backend=name, le='+Inf')} {self.lat_count[name]}")
                add(f"still_classifier_latency_seconds_sum{_labels(backend=name)} {self.lat_sum[name]:.6f}")
                add(f"still_classifier_latency_seconds_count{_labels(backend=name)} {self.lat_count[name]}")
        add("# HELP still_coverage_ok 1 unless the pinning tripwire says the platform is degraded.")
        add("# TYPE still_coverage_ok gauge")
        for plat, c in sorted(cov.items()):
            add(f"still_coverage_ok{_labels(platform=plat)} {0 if c['state'] == 'degraded' else 1}")
        for name, (help_text, value_by_labels) in sorted((extra_gauges or {}).items()):
            add(f"# HELP {name} {help_text}")
            add(f"# TYPE {name} gauge")
            for labels, value in value_by_labels:
                add(f"{name}{_labels(**labels) if labels else ''} {value}")
        return "\n".join(lines) + "\n"
