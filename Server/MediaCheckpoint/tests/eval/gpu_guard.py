#!/usr/bin/env python3
"""Run an eval job on the GPU the live filter shares, and get out of its way.

    gpu_guard.py run --name student-v2b -- env EVAL_GPU=1 STILL_GPU_APPROVED=yes ... pipeline.sh
    gpu_guard.py status

The GPU (a GTX 1060 6 GB on development-pc) also serves the live checkpoint's
classifier, which filters X on the maintainer's phone at any hour. The live filter
always wins:

- Every POLL seconds the guard reads, from the host and read-only, the live
  classifier's Docker health (its own /healthz check), its per-image latency
  from its log, and the GPU's memory in use.
- It yields when the classifier isn't healthy, when its median image latency
  over the last minute (at least MIN_SAMPLES requests) is more than
  LATENCY_FACTOR times its 7-day median, or when GPU memory used is over
  free GPU memory drops below MARGIN_MIB. Yielding means `docker stop -t 120` on the job's containers
  (label still.eval.gpu=1). train.py and teacher.py save their state on
  SIGTERM and exit 75.
- After a yield it resumes once the classifier has been healthy for
  HEALTHY_FOR seconds plus a growing backoff, at most MAX_RETRIES_PER_DAY
  times per local day. Then it stops and reports.
- Each event is one line in ~/.local/state/still/gpu-guard.log: counts,
  reasons and resume points only. The job's own output goes to a file there.
- Whatever stops the guard (an error, systemctl stop, a signal), it stops its
  job's containers on the way out. If the guard is killed outright, the
  per-minute reaper (`gpu_guard.py reap`, still-gpu-guard-reaper.timer) stops
  any labelled container whose guard heartbeat is older than 90 s.
- A job starts only when its cap fits: total − everything resident − the
  classifier's measured spike (peak − steady, `measure-memory`) − the CUDA
  context − a 300 MiB margin, and at least 600 MiB. The guard passes the cap
  as EVAL_GPU_MEM_MIB; train.py and teacher.py enforce it with
  torch.cuda.set_per_process_memory_fraction. Use BATCH/ACCUM to fit.
- If the classifier container restarts or is OOM-killed while a job runs,
  the guard logs a count-only alarm and yields at once.

The decisions are pure functions, tested in tests/test_gpu_guard.py.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

POLL = 30
LATENCY_FACTOR = 2.0
MIN_SAMPLES = 3
# Free GPU memory that must remain at all times, beyond the classifier's measured peak.
MARGIN_MIB = 300
# Below this the job isn't worth starting.
MIN_JOB_MIB = 600
HEALTHY_FOR = 600
BACKOFF = (0, 600, 1200, 2400, 3600, 3600)
MAX_RETRIES_PER_DAY = 6
YIELDED = 75
# Exit statuses after the guard's own `docker stop`: 75 from a clean yield, 143/137 if the job
# was terminated before it could save. Either way the guard treats it as a yield and resumes.
STOPPED_BY_GUARD = {YIELDED, 143, 137, -15, -9}
# An optional upper bound on the job's cap; the guard sizes the cap from measured memory.
JOB_GPU_MIB_MAX = int(os.environ.get("EVAL_GPU_MEM_MIB", "4000"))
# The CUDA context sits outside PyTorch's allocator cap.
CUDA_CONTEXT_MIB = 400
HEARTBEAT_STALE = 3 * POLL
CLASSIFIER = os.environ.get("STILL_LIVE_CLASSIFIER", "still-media-classifier")
# run.sh puts this on every container started under the guard, GPU or not, so a yield stops them all.
LABEL = "still.eval.guarded=1"
REAPER_TIMER = "still-gpu-guard-reaper.timer"
STATE = Path(os.environ.get("STILL_GPU_GUARD_STATE", Path.home() / ".local/state/still"))
LOG = STATE / "gpu-guard.log"
HEARTBEAT = STATE / "gpu-guard.heartbeat"
BASELINE = STATE / "gpu-guard-baseline.json"
# The live classifier's measured GPU memory: steady (median) and peak, sampled with no guarded job
# running (`gpu_guard.py measure-memory`). The budget uses the peak.
CLASSIFIER_MEMORY = STATE / "classifier-gpu-memory.json"
MEMORY_MAX_AGE_DAYS = 14
# One guarded job at a time: a second job's cap would count the first's current use, not its cap.
LOCK = STATE / "gpu-guard.lock"
CUDA_OOM_LINE = re.compile(r"CUDA out of memory|OutOfMemoryError|CUBLAS_STATUS_ALLOC_FAILED")
# "kind=image 669ms", optionally followed by a breakdown ("[decode=10 wait=0 infer=116]", from #82).
LATENCY_LINE = re.compile(r"kind=image (\d+)ms(?:\s|$)")
# A scored image line (explicit or clean). Undecodable images ("score=None ... kind=image reason=...")
# carry no inference latency and never count, parsed or not.
IMAGE_LINE = re.compile(r"-> (?:explicit|clean) .*kind=image\b")
YIELD_LINE = re.compile(r"yielded: (?:epoch (\d+) batch (\d+)|after epoch (\d+)|(\d+) labelled)")


# --- pure decisions -----------------------------------------------------------------------------

@dataclass
class Observation:
    healthy: bool
    recent_ms: list[float] | None   # None: the classifier's log couldn't be read
    baseline_ms: float | None
    gpu_used_mib: int | None
    gpu_total_mib: int | None


def should_yield(o: Observation) -> str | None:
    """The reason to yield now, or None. Unknown health, GPU memory, log or latency baseline counts
    as a reason: if the guard can't see the live filter, it doesn't compete with it."""
    if not o.healthy:
        return "classifier-unhealthy"
    if o.gpu_used_mib is None or o.gpu_total_mib is None:
        return "gpu-memory-unknown"
    if o.gpu_total_mib - o.gpu_used_mib < MARGIN_MIB:
        return "gpu-margin"
    if o.recent_ms is None:
        return "classifier-log-unreadable"
    if not o.baseline_ms:
        return "no-latency-baseline"
    if len(o.recent_ms) >= MIN_SAMPLES:
        if statistics.median(o.recent_ms) > LATENCY_FACTOR * o.baseline_ms:
            return "classifier-latency"
    return None


@dataclass
class RetryBudget:
    """At most MAX_RETRIES_PER_DAY resumes per local calendar day, each after the classifier has
    been healthy for HEALTHY_FOR seconds plus a backoff that grows with each retry that day."""
    day: str = ""
    used: int = 0
    healthy_since: float | None = None
    history: list[str] = field(default_factory=list)

    def note_yield(self, now: datetime) -> None:
        day = now.strftime("%Y-%m-%d")
        if day != self.day:
            self.day, self.used = day, 0
        self.healthy_since = None

    def exhausted(self, now: datetime) -> bool:
        return now.strftime("%Y-%m-%d") == self.day and self.used >= MAX_RETRIES_PER_DAY

    def wait_needed(self) -> int:
        return HEALTHY_FOR + BACKOFF[min(self.used, len(BACKOFF) - 1)]

    def may_resume(self, healthy: bool, clock: float, now: datetime) -> bool:
        """Call every poll while waiting, with `healthy` = no yield reason and room to start.
        Any other reading restarts the healthy clock."""
        if now.strftime("%Y-%m-%d") != self.day:
            self.day, self.used = now.strftime("%Y-%m-%d"), 0
        if self.exhausted(now):
            return False
        if not healthy:
            self.healthy_since = None
            return False
        if self.healthy_since is None:
            self.healthy_since = clock
        if clock - self.healthy_since >= self.wait_needed():
            self.used += 1
            self.healthy_since = None
            return True
        return False


@dataclass
class ClassifierMemory:
    steady_mib: int
    peak_mib: int
    measured: float = 0.0  # epoch seconds

    @property
    def spike_mib(self) -> int:
        return max(0, self.peak_mib - self.steady_mib)


def job_cap(used_mib: int | None, total_mib: int | None, memory: ClassifierMemory | None) -> int | None:
    """The job's GPU cap: what's left after everything resident now, the classifier's measured
    spike above its steady use, the job's CUDA context and the margin. None if the inputs are
    unknown or it's below MIN_JOB_MIB."""
    if used_mib is None or total_mib is None or memory is None:
        return None
    # Reserve the classifier at its measured peak even when it holds less right now (after a restart
    # its allocator cache starts empty and grows back): resident memory is never counted below the
    # classifier's peak, and anything above its steady use is kept plus its spike.
    reserved = max(used_mib + memory.spike_mib, memory.peak_mib)
    cap = min(JOB_GPU_MIB_MAX, total_mib - reserved - CUDA_CONTEXT_MIB - MARGIN_MIB)
    return cap if cap >= MIN_JOB_MIB else None


def summarize_memory(samples: list[int]) -> ClassifierMemory:
    if len(samples) < 600:
        raise ValueError(f"need at least 600 samples (5 minutes at 0.5 s), got {len(samples)}")
    return ClassifierMemory(steady_mib=int(statistics.median(samples)), peak_mib=max(samples), measured=time.time())


def latencies(log_text: str) -> list[float] | None:
    """Image latencies from the classifier's log. None (treated as unreadable, so the guard yields)
    when image lines are present but none parse: a log format change must not silence the check."""
    out, unparsed = [], 0
    for line in log_text.splitlines():
        if "reason=" in line:
            continue
        if m := LATENCY_LINE.search(line):
            out.append(float(m.group(1)))
        elif IMAGE_LINE.search(line):
            unparsed += 1
    return None if unparsed and not out else out


def resume_point(job_output: str) -> str:
    """The job's last 'yielded:' line, reduced to numbers (no names or paths)."""
    point = "-"
    for m in YIELD_LINE.finditer(job_output):
        if m.group(1):
            point = f"epoch={m.group(1)} batch={m.group(2)}"
        elif m.group(3):
            point = f"after-epoch={m.group(3)}"
        else:
            point = f"teacher-labelled={m.group(4)}"
    return point


# --- host readings (read-only; every failure reads as "unknown", which yields) -----------------

def _run(args: list[str], timeout: int = 20) -> str | None:
    try:
        proc = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None
    return proc.stdout + proc.stderr if proc.returncode == 0 else None


def classifier_healthy() -> bool:
    out = _run(["docker", "inspect", "--format", "{{json .State.Health}}", CLASSIFIER])
    try:
        health = json.loads(out or "")
    except ValueError:
        return False
    if not health or health.get("Status") != "healthy":
        return False
    log = health.get("Log") or []
    return bool(log) and log[-1].get("ExitCode") == 0


def classifier_latencies(since: str) -> list[float] | None:
    out = _run(["docker", "logs", "--since", since, CLASSIFIER], timeout=60)
    return None if out is None else latencies(out)


def _smi(field: str) -> int | None:
    smi = shutil.which("nvidia-smi") or "/usr/lib/wsl/lib/nvidia-smi"
    out = _run([smi, f"--query-gpu={field}", "--format=csv,noheader,nounits"])
    try:
        return int((out or "").strip().splitlines()[0])
    except (ValueError, IndexError):
        return None


def gpu_used_mib() -> int | None:
    return _smi("memory.used")


def gpu_total_mib() -> int | None:
    return _smi("memory.total")


def observe(baseline: float | None) -> Observation:
    return Observation(classifier_healthy(), classifier_latencies("60s"), baseline, gpu_used_mib(), gpu_total_mib())


def classifier_identity() -> tuple | None:
    """What changes if the classifier container restarts or is OOM-killed."""
    out = _run(["docker", "inspect", "--format", "{{.State.StartedAt}} {{.RestartCount}} {{.State.OOMKilled}}",
                CLASSIFIER])
    parts = (out or "").split()
    return tuple(parts) if len(parts) == 3 else None


def classifier_cuda_ooms(since_epoch: float) -> int | None:
    """GPU out-of-memory errors in the classifier's log since a time. A CUDA OOM is an exception
    inside a request, invisible to Docker's OOMKilled (that's the host-RAM OOM killer)."""
    out = _run(["docker", "logs", "--since", str(int(since_epoch)), CLASSIFIER], timeout=60)
    return None if out is None else sum(1 for line in out.splitlines() if CUDA_OOM_LINE.search(line))


def identity_alarm(before: tuple | None, now: tuple | None) -> str | None:
    """A count-only alarm reason if the classifier restarted or was OOM-killed since `before`."""
    if before is None or now is None:
        return None
    if now[2] == "true" and before[2] != "true":
        return "classifier-oom"
    if now[:2] != before[:2]:
        return "classifier-restarted"
    return None


def load_classifier_memory(now: float | None = None) -> ClassifierMemory | None:
    """The measured record, or None if missing, malformed or older than MEMORY_MAX_AGE_DAYS."""
    try:
        d = json.loads(CLASSIFIER_MEMORY.read_text())
        mem = ClassifierMemory(int(d["steady_mib"]), int(d["peak_mib"]), float(d.get("measured_epoch", 0)))
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if (now or time.time()) - mem.measured > MEMORY_MAX_AGE_DAYS * 86400:
        return None
    return mem


def first_cap_path(name: str) -> Path:
    return STATE / f"gpu-guard-{re.sub(r'[^A-Za-z0-9_-]', '_', name)}.cap"


def cap_for_run(name: str, available: int | None) -> int | None:
    """A run keeps the cap it started with: a resume with less room waits instead of starting a
    job that can't fit what it already needs. The first start records the cap."""
    if available is None:
        return None
    try:
        first = int(first_cap_path(name).read_text())
    except (OSError, ValueError):
        first_cap_path(name).parent.mkdir(parents=True, exist_ok=True)
        first_cap_path(name).write_text(str(available))
        return available
    return first if available >= first else None


def job_containers() -> list[str]:
    return (_run(["docker", "ps", "-q", "--filter", f"label={LABEL}"]) or "").split()


def stop_job_containers() -> int:
    ids = job_containers()
    if ids:
        _run(["docker", "stop", "-t", "120", *ids], timeout=180)
        # Anything still running after the grace period is killed outright.
        left = job_containers()
        if left:
            _run(["docker", "kill", *left], timeout=60)
    return len(ids)


def repin_baseline(since: str) -> int:
    """Re-measure the pinned baseline from the classifier's log since `since` (a docker --since
    value, e.g. the time a new classifier build started), with no guarded job running."""
    if job_containers() or HEARTBEAT.exists():
        print("refusing: a guarded job is running", file=sys.stderr)
        return 2
    samples = classifier_latencies(since)
    if not samples or len(samples) < MIN_SAMPLES:
        print(f"refusing: too few image samples since {since} ({0 if not samples else len(samples)})", file=sys.stderr)
        return 2
    median = statistics.median(samples)
    old = None
    try:
        old = json.loads(BASELINE.read_text())
    except (OSError, ValueError):
        pass
    BASELINE.parent.mkdir(parents=True, exist_ok=True)
    BASELINE.write_text(json.dumps({"median_ms": median, "samples": len(samples), "since": since,
                                    "measured": datetime.now().astimezone().isoformat(timespec="seconds")}))
    log_event("measure", "latency-baseline", median_ms=round(median), samples=len(samples),
              previous_ms=None if not old else round(float(old.get("median_ms", 0))))
    print(json.dumps({"median_ms": median, "samples": len(samples), "previous": old}))
    return 0


def pinned_baseline() -> float | None:
    """The live classifier's median image latency, measured once with no guarded job running and
    kept, so latency the guard's own jobs caused never raises the bar."""
    try:
        return float(json.loads(BASELINE.read_text())["median_ms"])
    except (OSError, ValueError, KeyError):
        pass
    if job_containers():
        return None
    samples = classifier_latencies("168h")
    if not samples:  # None or empty
        return None
    median = statistics.median(samples)
    BASELINE.parent.mkdir(parents=True, exist_ok=True)
    BASELINE.write_text(json.dumps({"median_ms": median, "samples": len(samples),
                                    "measured": datetime.now().astimezone().isoformat(timespec="seconds")}))
    return median


def reaper_active() -> bool:
    return (_run(["systemctl", "--user", "is-active", REAPER_TIMER]) or "").strip() == "active"


def log_event(name: str, event: str, **fields: object) -> None:
    LOG.parent.mkdir(parents=True, exist_ok=True)
    extra = " ".join(f"{k}={v}" for k, v in fields.items())
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(f"{datetime.now().astimezone().isoformat(timespec='seconds')} job={name} event={event} {extra}\n")


def beat() -> None:
    HEARTBEAT.parent.mkdir(parents=True, exist_ok=True)
    HEARTBEAT.write_text(str(time.time()))


def tail(path: Path, size: int = 20000) -> str:
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - size))
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


class GuardStopped(Exception):
    """The guard itself was asked to stop (systemctl stop, Ctrl-C, hang-up)."""


def _raise_stop(signum, frame):  # noqa: ARG001
    raise GuardStopped(signal.Signals(signum).name)


# --- runner -------------------------------------------------------------------------------------

def run(name: str, command: list[str], sleep=time.sleep, clock=time.monotonic) -> int:
    """Run `command` until it finishes, yielding to the live classifier. Whatever happens to the
    guard, its job's containers are stopped on the way out."""
    if not reaper_active() and os.environ.get("STILL_GPU_GUARD_NO_REAPER") != "1":
        log_event(name, "refused", reason="reaper-timer-inactive")
        print(f"refusing: {REAPER_TIMER} isn't active (the fail-safe if this guard dies)", file=sys.stderr)
        return 2
    LOCK.parent.mkdir(parents=True, exist_ok=True)
    lock_fd = os.open(LOCK, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(lock_fd)
        log_event(name, "refused", reason="another-guarded-job-running")
        print("refusing: another guarded GPU job is running", file=sys.stderr)
        return 2
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, _raise_stop)
    out_path = STATE / f"gpu-guard-{re.sub(r'[^A-Za-z0-9_-]', '_', name)}.out"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    budget = RetryBudget()
    proc = None
    try:
        baseline = pinned_baseline()
        memory = load_classifier_memory()
        attempt = 0
        while True:
            attempt += 1
            beat()
            o = observe(baseline)
            cap = cap_for_run(name, job_cap(o.gpu_used_mib, o.gpu_total_mib, memory))
            identity = classifier_identity()
            reason = should_yield(o) or ("no-memory-measurement" if memory is None else None) or \
                (None if cap else "gpu-headroom") or (None if identity else "classifier-identity-unknown")
            if reason:
                log_event(name, "not-started", reason=reason, attempt=attempt)
            else:
                job_started = time.time()
                log_event(name, "start", attempt=attempt, baseline_ms=round(baseline or 0), job_cap_mib=cap,
                          classifier_peak_mib=memory.peak_mib)
                env = {**os.environ, "STILL_GPU_GUARD": "1", "EVAL_GPU_MEM_MIB": str(cap)}
                with open(out_path, "ab") as out:
                    proc = subprocess.Popen(command, env=env, stdout=out, stderr=subprocess.STDOUT,
                                            start_new_session=True)
                stopped_by_guard = False
                logged_memory = False
                while proc.poll() is None:
                    sleep(POLL)
                    beat()
                    if not logged_memory:
                        # Checks the assumed CUDA context and cap against what the card shows.
                        log_event(name, "memory", gpu_used_mib=gpu_used_mib(), job_cap_mib=cap)
                        logged_memory = True
                    ooms = classifier_cuda_ooms(job_started)
                    alarm = identity_alarm(identity, classifier_identity()) or \
                        ("classifier-cuda-oom" if ooms else None) or \
                        ("classifier-log-unreadable" if ooms is None else None)
                    if alarm and alarm != "classifier-log-unreadable":
                        log_event(name, "alarm", reason=alarm)
                    reason = alarm or should_yield(observe(baseline))
                    if reason:
                        stopped_by_guard = True
                        containers = stop_job_containers()
                        try:
                            proc.wait(timeout=180)
                        except subprocess.TimeoutExpired:
                            os.killpg(proc.pid, signal.SIGKILL)
                            proc.wait(timeout=60)
                        log_event(name, "yield", reason=reason, containers=containers)
                code, proc = proc.returncode, None
                if code == 0:
                    log_event(name, "done", attempt=attempt)
                    first_cap_path(name).unlink(missing_ok=True)
                    return 0
                if code not in STOPPED_BY_GUARD or (code != YIELDED and not stopped_by_guard):
                    log_event(name, "failed", exit=code, attempt=attempt)
                    return code
                log_event(name, "yielded", reason=reason or "job", exit=code, point=resume_point(tail(out_path)))
            budget.note_yield(datetime.now().astimezone())
            waited_from = clock()
            while True:
                beat()
                o = observe(baseline)
                clear = should_yield(o) is None and job_cap(o.gpu_used_mib, o.gpu_total_mib, memory) is not None
                now = datetime.now().astimezone()
                if budget.may_resume(clear, clock(), now):
                    break
                if budget.exhausted(now):
                    log_event(name, "stopped", reason="retry-budget", retries_today=budget.used)
                    return YIELDED
                sleep(POLL)
            log_event(name, "resume", retries_today=budget.used, waited_s=round(clock() - waited_from))
    except GuardStopped as stop:
        log_event(name, "guard-stopped", signal=str(stop))
        return 143
    finally:
        # Cleanup must finish: further stop requests are ignored from here.
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        stop_job_containers()
        if proc is not None and proc.poll() is None:
            for sig, wait in ((signal.SIGTERM, 30), (signal.SIGKILL, 10)):
                try:
                    os.killpg(proc.pid, sig)
                    proc.wait(timeout=wait)
                    break
                except (OSError, subprocess.TimeoutExpired):
                    continue
        HEARTBEAT.unlink(missing_ok=True)
        os.close(lock_fd)


def reap() -> int:
    """Fail-safe, run every minute by systemd: stop GPU job containers whose guard has gone quiet
    (crashed, killed or hung). A live guard refreshes its heartbeat every poll."""
    ids = job_containers()
    if not ids:
        return 0
    try:
        age = time.time() - float(HEARTBEAT.read_text())
    except (OSError, ValueError):
        age = float("inf")
    if age > HEARTBEAT_STALE:
        stopped = stop_job_containers()
        log_event("reaper", "reaped", containers=stopped,
                  heartbeat_age_s="none" if age == float("inf") else round(age))
    return 0


def status() -> int:
    o = observe(None)
    print(json.dumps({"classifier_healthy": o.healthy, "gpu_used_mib": o.gpu_used_mib,
                      "recent_image_ms": None if o.recent_ms is None else len(o.recent_ms),
                      "gpu_total_mib": o.gpu_total_mib, "margin_mib": MARGIN_MIB,
                      "classifier_memory": None if load_classifier_memory() is None else vars(load_classifier_memory()),
                      "job_cap_now_mib": job_cap(o.gpu_used_mib, o.gpu_total_mib, load_classifier_memory()),
                      "job_containers": len(job_containers())}))
    if LOG.exists():
        print("\n".join(LOG.read_text().splitlines()[-10:]))
    return 0


def measure_memory(seconds: int, from_file: str | None, confirmed_no_job: bool = False) -> int:
    """Sample total GPU memory every 0.5 s with no guarded job running (or read such samples), and
    record the classifier's steady and peak use for the budget."""
    if from_file:
        if not confirmed_no_job:
            print("refusing: --from-file needs --no-job-confirmed (no guarded job ran while sampling)", file=sys.stderr)
            return 2
        samples = [int(x) for x in Path(from_file).read_text().split() if x.strip().isdigit()]
    else:
        if job_containers():
            print("refusing: a guarded job is running; its memory would count as the classifier's", file=sys.stderr)
            return 2
        samples, end, seen_job = [], time.monotonic() + seconds, False
        while time.monotonic() < end:
            v = gpu_used_mib()
            if v is not None:
                samples.append(v)
            seen_job = seen_job or bool(job_containers())
            time.sleep(0.5)
        if seen_job or job_containers():
            print("refusing: a guarded job started during sampling", file=sys.stderr)
            return 2
    mem = summarize_memory(samples)
    CLASSIFIER_MEMORY.parent.mkdir(parents=True, exist_ok=True)
    CLASSIFIER_MEMORY.write_text(json.dumps({"steady_mib": mem.steady_mib, "peak_mib": mem.peak_mib,
                                             "samples": len(samples), "measured_epoch": time.time(),
                                             "measured": datetime.now().astimezone().isoformat(timespec="seconds")}))
    log_event("measure", "classifier-memory", steady_mib=mem.steady_mib, peak_mib=mem.peak_mib, samples=len(samples))
    print(json.dumps(vars(mem)))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--name", required=True)
    r.add_argument("command", nargs=argparse.REMAINDER)
    sub.add_parser("status")
    sub.add_parser("reap")
    b = sub.add_parser("repin-baseline")
    b.add_argument("--since", required=True, help="docker logs --since value: the start of the current classifier build")
    m = sub.add_parser("measure-memory")
    m.add_argument("--seconds", type=int, default=900)
    m.add_argument("--from-file", help="samples (MiB, one per line) taken with no guarded job running")
    m.add_argument("--no-job-confirmed", action="store_true", help="with --from-file: no guarded job ran meanwhile")
    a = ap.parse_args()
    if a.cmd == "measure-memory":
        return measure_memory(a.seconds, a.from_file, a.no_job_confirmed)
    if a.cmd == "status":
        return status()
    if a.cmd == "reap":
        return reap()
    if a.cmd == "repin-baseline":
        return repin_baseline(a.since)
    command = a.command[1:] if a.command[:1] == ["--"] else a.command
    if not command:
        ap.error("run needs a command after --")
    return run(a.name, command)


if __name__ == "__main__":
    raise SystemExit(main())
