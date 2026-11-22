"""The GPU guard yields to the live classifier and resumes only within its retry budget."""
import json
import os
import tempfile
import time
import subprocess
import sys
import unittest
from unittest import mock
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "eval"))
import gpu_guard as g  # noqa: E402


def obs(healthy=True, recent=(), baseline=500.0, gpu=3400, total=6144):
    return g.Observation(healthy, list(recent), baseline, gpu, total)


class YieldTests(unittest.TestCase):
    def test_healthy_quiet_classifier_keeps_running(self):
        self.assertIsNone(g.should_yield(obs()))
        self.assertIsNone(g.should_yield(obs(recent=[600, 700, 900])))

    def test_unhealthy_or_unknown_yields(self):
        self.assertEqual(g.should_yield(obs(healthy=False)), "classifier-unhealthy")
        self.assertEqual(g.should_yield(obs(gpu=None)), "gpu-memory-unknown")

    def test_free_memory_below_margin_yields(self):
        self.assertIsNone(g.should_yield(obs(gpu=6144 - g.MARGIN_MIB)))
        self.assertEqual(g.should_yield(obs(gpu=6144 - g.MARGIN_MIB + 1)), "gpu-margin")
        self.assertEqual(g.should_yield(g.Observation(True, [], 250.0, 3000, None)), "gpu-memory-unknown")

    def test_latency_over_twice_median_yields_with_enough_samples(self):
        self.assertEqual(g.should_yield(obs(recent=[1100, 1200, 1300])), "classifier-latency")
        self.assertIsNone(g.should_yield(obs(recent=[5000, 5000])), "two samples are not enough")
        self.assertIsNone(g.should_yield(obs(recent=[1000, 1000, 1000])), "exactly 2x does not trip")
        self.assertEqual(g.should_yield(obs(recent=[9000, 9000, 9000], baseline=None)), "no-latency-baseline",
                         "without a baseline the latency check can't run, so the guard doesn't compete")

    def test_unhealthy_wins_over_everything(self):
        self.assertEqual(g.should_yield(obs(healthy=False, gpu=None, recent=[9e9] * 5)), "classifier-unhealthy")


class RetryBudgetTests(unittest.TestCase):
    day = datetime(2026, 11, 17, 14, 0)

    def wait(self, budget, start, healthy=True, step=30):
        t = start
        while not budget.may_resume(healthy, t, self.day):
            t += step
            if t - start > 10 * 3600:
                return None
        return t - start

    def test_first_resume_needs_ten_healthy_minutes(self):
        b = g.RetryBudget()
        b.note_yield(self.day)
        waited = self.wait(b, 0)
        self.assertGreaterEqual(waited, g.HEALTHY_FOR)
        self.assertLess(waited, g.HEALTHY_FOR + 60)

    def test_unhealthy_reading_restarts_the_clock(self):
        b = g.RetryBudget()
        b.note_yield(self.day)
        self.assertFalse(b.may_resume(True, 0, self.day))
        self.assertFalse(b.may_resume(True, 590, self.day))
        self.assertFalse(b.may_resume(False, 595, self.day))
        self.assertFalse(b.may_resume(True, 600, self.day))
        self.assertFalse(b.may_resume(True, 1190, self.day))
        self.assertTrue(b.may_resume(True, 1200, self.day))

    def test_backoff_grows_and_the_day_allows_six(self):
        b = g.RetryBudget()
        waits = []
        for _ in range(g.MAX_RETRIES_PER_DAY):
            b.note_yield(self.day)
            waits.append(self.wait(b, 0))
        self.assertEqual(waits, sorted(waits))
        self.assertGreater(waits[-1], waits[0])
        b.note_yield(self.day)
        self.assertTrue(b.exhausted(self.day))
        self.assertIsNone(self.wait(b, 0), "a seventh resume on the same day never happens")

    def test_new_day_resets_the_budget(self):
        b = g.RetryBudget()
        for _ in range(g.MAX_RETRIES_PER_DAY):
            b.note_yield(self.day)
            self.wait(b, 0)
        tomorrow = self.day + timedelta(days=1)
        b.note_yield(tomorrow)
        self.assertFalse(b.exhausted(tomorrow))
        self.assertTrue(b.may_resume(True, 0, tomorrow) or b.may_resume(True, g.HEALTHY_FOR, tomorrow))


class ParsingTests(unittest.TestCase):
    def test_latencies_only_from_image_lines(self):
        text = ("2026-11-16 19:47:17,641 INFO image/jpeg 33169B -> explicit score=0.5122 frames=1 kind=image 669ms\n"
                "2026-11-16 19:47:18,114 INFO video/mp4 528695B -> clean score=0.1408 frames=7 kind=video 1013ms\n"
                "noise\n"
                "2026-11-16 19:47:19,000 INFO image/png 1B -> clean score=0.1 frames=1 kind=image 12ms\n")
        self.assertEqual(g.latencies(text), [669.0, 12.0])

    def test_latencies_with_the_timing_breakdown(self):
        # #82 appends the decode/wait/infer breakdown after the total.
        text = ("2026-11-17 06:41:58,961 INFO image/jpeg 282508B -> explicit score=0.9968 frames=1 kind=image 127ms "
                "[decode=10 wait=0 infer=116]\n"
                "2026-11-17 06:43:59,200 INFO image/png 853B -> clean score=0.1542 frames=1 kind=image 234ms [decode=0 wait=0 infer=233]\n"
                "2026-11-17 06:44:00,000 INFO video/mp4 1B -> clean score=0.1 frames=8 kind=video 900ms [decode=1 wait=0 infer=9]\n")
        self.assertEqual(g.latencies(text), [127.0, 234.0])

    def test_undecodable_images_never_count(self):
        bad = "2026-11-17 INFO image/avif 10B -> undecodable score=None frames=0 kind=image reason=undecodable 4ms [decode=4]\n"
        good = "2026-11-17 INFO image/png 1B -> clean score=0.1 frames=1 kind=image 12ms [decode=0 wait=0 infer=12]\n"
        self.assertEqual(g.latencies(bad), [], "one undecodable upload is not a format change")
        self.assertEqual(g.latencies(bad + good), [12.0])

    def test_repin_uses_only_the_given_window_and_refuses_while_a_job_runs(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(g, "BASELINE", Path(d) / "baseline.json"), \
                mock.patch.object(g, "HEARTBEAT", Path(d) / "heartbeat"), \
                mock.patch.object(g, "log_event"), \
                mock.patch.object(g, "job_containers", return_value=[]), \
                mock.patch.object(g, "classifier_latencies", return_value=[100.0] * g.MIN_SAMPLES) as lat:
            self.assertEqual(g.repin_baseline("2026-11-17T06:35:23Z"), 0)
            lat.assert_called_with("2026-11-17T06:35:23Z")
            self.assertEqual(json.loads((Path(d) / "baseline.json").read_text())["median_ms"], 100.0)
            (Path(d) / "heartbeat").write_text("")
            self.assertEqual(g.repin_baseline("2026-11-17T06:35:23Z"), 2)

    def test_an_unparseable_image_line_format_fails_closed(self):
        text = "2026-11-17 INFO image/jpeg 1B -> clean score=0.1 frames=1 kind=image took=127\n"
        self.assertIsNone(g.latencies(text), "image lines that no longer parse must not read as 'no traffic'")
        self.assertEqual(g.latencies("noise\n"), [], "no image lines at all is just no traffic")

    def test_resume_point_keeps_numbers_only(self):
        self.assertEqual(g.resume_point("x\nyielded: epoch 4 batch 17 of 122 saved\n"), "epoch=4 batch=17")
        self.assertEqual(g.resume_point("yielded: after epoch 9"), "after-epoch=9")
        self.assertEqual(g.resume_point("yielded: 120 labelled this run, cache flushed"), "teacher-labelled=120")
        self.assertEqual(g.resume_point("nothing"), "-")


class LauncherTests(unittest.TestCase):
    def test_run_sh_refuses_the_gpu_outside_the_guard(self):
        run_sh = Path(__file__).parent / "eval" / "run.sh"
        env = {k: v for k, v in os.environ.items() if k != "STILL_GPU_GUARD"}
        env["EVAL_GPU"] = "1"
        proc = subprocess.run(["bash", str(run_sh), "student/train.py"], env=env, capture_output=True, text=True)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("refusing the GPU outside gpu_guard.py", proc.stderr)



class RunnerTests(unittest.TestCase):
    """The real run() loop with a real child process and stubbed live readings."""

    JOB = ("import signal, sys, time\n"
           "signal.signal(signal.SIGTERM, lambda *_: sys.exit(75))\n"
           "time.sleep(float(sys.argv[1]))\n"
           "sys.exit(int(sys.argv[2]))\n")

    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.patches = [("reaper_active", g.reaper_active)]
        g.reaper_active = lambda: True
        state = Path(self.tmp.name)
        for attr, value in (("STATE", state), ("LOG", state / "gpu-guard.log"),
                            ("HEARTBEAT", state / "hb"), ("BASELINE", state / "baseline.json"), ("POLL", 0),
                            ("LOCK", state / "lock")):
            self.patches.append((attr, getattr(g, attr)))
            setattr(g, attr, value)
        self.readings = []
        self.stops = 0
        self.procs = []
        real_popen = subprocess.Popen

        def popen(*a, **kw):
            p = real_popen(*a, **kw)
            self.procs.append(p)
            return p

        def stop():
            self.stops += 1
            for p in self.procs:
                if p.poll() is None:
                    os.killpg(p.pid, 15)
            return 1

        def observe(baseline):
            r = self.readings.pop(0) if self.readings else obs()
            if isinstance(r, Exception):
                raise r
            return r

        self.identity = ("t0", "0", "false")
        self.cuda_ooms = 0
        for attr, value in (("observe", observe), ("stop_job_containers", stop), ("job_containers", lambda: []),
                            ("pinned_baseline", lambda: 250.0),
                            ("load_classifier_memory", lambda: g.ClassifierMemory(3300, 3700, time.time())),
                            ("classifier_identity", lambda: self.identity),
                            ("classifier_cuda_ooms", lambda since: self.cuda_ooms),
                            ("gpu_used_mib", lambda: 3400)):
            self.patches.append((attr, getattr(g, attr)))
            setattr(g, attr, value)
        self.patches.append(("subprocess_popen", None))
        g.subprocess.Popen = popen
        self.real_popen = real_popen
        clock = iter(range(0, 10**9, 400))
        self.clock = lambda: next(clock)

    def tearDown(self):
        g.subprocess.Popen = self.real_popen
        for attr, value in self.patches:
            if attr != "subprocess_popen":
                setattr(g, attr, value)
        for p in self.procs:
            if p.poll() is None:
                p.kill()
        self.tmp.cleanup()

    def job(self, seconds, code):
        return [sys.executable, "-c", self.JOB, str(seconds), str(code)]

    def events(self):
        events = [line.split("event=")[1].split()[0] for line in g.LOG.read_text().splitlines()]
        return [e for e in events if e != "memory"]  # the informational reading after each start

    def run_guard(self, command):
        return g.run("t", command, sleep=lambda s: __import__("time").sleep(0.05), clock=self.clock)

    def test_a_job_silent_across_many_polls_runs_to_completion(self):
        self.assertEqual(self.run_guard(self.job(1.0, 0)), 0)
        self.assertEqual(self.events(), ["start", "done"])
        self.assertIn("job=t event=done", g.LOG.read_text())

    def test_yield_then_resume_after_healthy_time(self):
        # clear at start, then the classifier goes unhealthy mid-job, then clear again.
        self.readings = [obs(), obs(), obs(healthy=False)] + [obs()] * 50
        procs_before = len(self.procs)
        code = self.run_guard(self.job(3, 0))
        self.assertEqual(code, 0)
        ev = self.events()
        self.assertEqual(ev[:2], ["start", "yield"])
        self.assertIn("yielded", ev)
        self.assertIn("resume", ev)
        self.assertEqual(ev[-1], "done")
        self.assertGreaterEqual(len(self.procs) - procs_before, 2, "the job was started again")
        # 75 if the job's SIGTERM handler was in place, -15 if the stop beat it (slow start-up);
        # the guard treats both as its own yield.
        self.assertRegex(g.LOG.read_text(), r"event=yielded .*exit=(75|-15)\b")

    def test_guard_stopped_mid_job_stops_the_job_and_its_containers(self):
        self.readings = [obs(), obs(), g.GuardStopped("SIGTERM")]
        stops_before = self.stops
        self.assertEqual(self.run_guard(self.job(30, 0)), 143)
        self.assertGreater(self.stops, stops_before)
        self.assertTrue(all(p.poll() is not None for p in self.procs), "no job left running")
        self.assertIn("guard-stopped", self.events())

    def test_unexpected_exception_still_stops_containers(self):
        self.readings = [obs(), RuntimeError("boom")]
        with self.assertRaises(RuntimeError):
            self.run_guard(self.job(30, 0))
        self.assertGreaterEqual(self.stops, 1)
        self.assertTrue(all(p.poll() is not None for p in self.procs))

    def test_a_failing_job_is_reported_not_retried(self):
        self.assertEqual(self.run_guard(self.job(0.1, 3)), 3)
        self.assertEqual(self.events(), ["start", "failed"])

    def test_no_headroom_means_no_start(self):
        # Everything fits the margin, but no room is left for a useful job.
        used = 6144 - 400 - g.CUDA_CONTEXT_MIB - g.MARGIN_MIB - g.MIN_JOB_MIB + 1
        self.readings = [obs(gpu=used)] + [obs(healthy=False)] * 3
        from unittest import mock
        with mock.patch.object(g.RetryBudget, "exhausted", lambda self, now: True):  # stop after the first wait
            self.assertEqual(self.run_guard(self.job(0.1, 0)), g.YIELDED)
        self.assertEqual(self.events()[0], "not-started")
        self.assertIn("reason=gpu-headroom", g.LOG.read_text())
        self.assertEqual(self.procs, [])


class ReaperTests(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.TemporaryDirectory()
        self.saved = {a: getattr(g, a) for a in ("HEARTBEAT", "LOG", "STATE", "job_containers", "stop_job_containers")}
        g.STATE = Path(self.tmp.name)
        g.HEARTBEAT, g.LOG = g.STATE / "hb", g.STATE / "log"
        self.stopped = 0
        g.job_containers = lambda: ["abc"]

        def stop():
            self.stopped += 1
            return 1
        g.stop_job_containers = stop

    def tearDown(self):
        for a, v in self.saved.items():
            setattr(g, a, v)
        self.tmp.cleanup()

    def test_missing_or_stale_heartbeat_reaps(self):
        g.reap()
        self.assertEqual(self.stopped, 1)
        g.HEARTBEAT.write_text(str(__import__("time").time() - 10 * g.POLL))
        g.reap()
        self.assertEqual(self.stopped, 2)
        self.assertIn("event=reaped", g.LOG.read_text())

    def test_fresh_heartbeat_or_no_containers_leaves_it(self):
        g.HEARTBEAT.write_text(str(__import__("time").time()))
        g.reap()
        g.job_containers = lambda: []
        g.HEARTBEAT.unlink()
        g.reap()
        self.assertEqual(self.stopped, 0)


class MoreDecisionTests(unittest.TestCase):
    def test_unreadable_classifier_log_yields(self):
        self.assertEqual(g.should_yield(g.Observation(True, None, 250.0, 3000, 6144)), "classifier-log-unreadable")

    def test_unknown_inputs_give_no_cap(self):
        mem = g.ClassifierMemory(3300, 3700)
        self.assertIsNone(g.job_cap(None, 6144, mem))
        self.assertIsNone(g.job_cap(3300, None, mem))
        self.assertIsNone(g.job_cap(3300, 6144, None))

    def test_budget_rolls_over_at_midnight_inside_may_resume(self):
        b = g.RetryBudget()
        late = datetime(2026, 11, 17, 23, 59)
        for _ in range(g.MAX_RETRIES_PER_DAY):
            b.note_yield(late)
            t = 0
            while not b.may_resume(True, t, late):
                t += 60
        b.note_yield(late)
        self.assertTrue(b.exhausted(late))
        after = late + timedelta(minutes=2)
        t = 0
        while not b.may_resume(True, t, after):
            t += 60
            self.assertLess(t, 10 * 3600)
        self.assertEqual(b.used, 1)


class FixTests(unittest.TestCase):
    def test_missing_baseline_yields(self):
        self.assertEqual(g.should_yield(g.Observation(True, [], None, 3000, 6144)), "no-latency-baseline")

    def test_job_cap_reserves_the_classifier_peak_context_and_margin(self):
        mem = g.ClassifierMemory(steady_mib=3300, peak_mib=3800)  # spike 500
        cap = g.job_cap(3350, 6144, mem)
        self.assertEqual(cap, 6144 - (3350 + 500) - g.CUDA_CONTEXT_MIB - g.MARGIN_MIB)
        # With the job at its cap and the classifier at its peak, 300 MiB stays free.
        self.assertEqual(6144 - (3350 + 500 + g.CUDA_CONTEXT_MIB + cap), g.MARGIN_MIB)

    def test_cap_reserves_the_peak_even_when_the_classifier_holds_less_now(self):
        # Right after a classifier restart its allocator cache is empty: 2,500 MiB of 3,800 peak.
        mem = g.ClassifierMemory(steady_mib=3300, peak_mib=3800)
        cap = g.job_cap(2500, 6144, mem)
        self.assertEqual(cap, 6144 - 3800 - g.CUDA_CONTEXT_MIB - g.MARGIN_MIB)
        self.assertGreaterEqual(6144 - (3800 + g.CUDA_CONTEXT_MIB + cap), g.MARGIN_MIB,
                                "when the classifier grows back to its peak, the margin holds")
        self.assertIsNone(g.job_cap(6144 - 500 - g.CUDA_CONTEXT_MIB - g.MARGIN_MIB - g.MIN_JOB_MIB + 1, 6144, mem),
                          "below the minimum useful cap, no start")

    def test_memory_summary_uses_median_and_peak(self):
        samples = [3300] * 590 + [3900] * 5 + [3310] * 5
        mem = g.summarize_memory(samples)
        self.assertEqual((mem.steady_mib, mem.peak_mib, mem.spike_mib), (3300, 3900, 600))
        with self.assertRaises(ValueError):
            g.summarize_memory([3300] * 100)

    def test_classifier_restart_or_oom_alarms(self):
        before = ("2026-11-17T01:00:00Z", "0", "false")
        self.assertIsNone(g.identity_alarm(before, before))
        self.assertEqual(g.identity_alarm(before, ("2026-11-17T02:00:00Z", "1", "false")), "classifier-restarted")
        self.assertEqual(g.identity_alarm(before, ("2026-11-17T02:00:00Z", "1", "true")), "classifier-oom")
        self.assertIsNone(g.identity_alarm(None, before))

    def test_guard_refuses_without_the_reaper(self):
        import tempfile
        from unittest import mock
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(g, "STATE", Path(d)), mock.patch.object(g, "LOG", Path(d) / "log"), \
                mock.patch.object(g, "reaper_active", lambda: False), \
                mock.patch.dict(os.environ, {"STILL_GPU_GUARD_NO_REAPER": ""}):
            self.assertEqual(g.run("t", [sys.executable, "-c", "pass"]), 2)
            self.assertIn("reason=reaper-timer-inactive", (Path(d) / "log").read_text())

    def test_run_sh_labels_every_guarded_container(self):
        text = (Path(__file__).parent / "eval" / "run.sh").read_text()
        self.assertIn("--label still.eval.guarded=1", text)
        self.assertEqual(g.LABEL, "still.eval.guarded=1")


class AlarmRunnerTests(RunnerTests):
    def test_classifier_restart_during_a_job_alarms_and_yields(self):
        readings = iter([0, 1, 2, 3])

        def identity():
            n = next(readings, 9)
            return ("t0", "0", "false") if n < 2 else ("t1", "1", "true")
        g.classifier_identity = identity
        from unittest import mock
        with mock.patch.object(g.RetryBudget, "exhausted", lambda self, now: True):
            self.run_guard(self.job(30, 0))
        text = g.LOG.read_text()
        self.assertIn("event=alarm reason=classifier-oom", text)
        self.assertIn("event=yield reason=classifier-oom", text)


class ReviewFixRunnerTests(RunnerTests):
    def test_cuda_oom_in_the_classifier_log_alarms_and_yields(self):
        self.readings = [obs()] * 3
        self.cuda_ooms = 1
        from unittest import mock
        with mock.patch.object(g.RetryBudget, "exhausted", lambda self, now: True):
            self.run_guard(self.job(30, 0))
        text = g.LOG.read_text()
        self.assertIn("event=alarm reason=classifier-cuda-oom", text)
        self.assertIn("event=yield reason=classifier-cuda-oom", text)

    def test_the_cap_reaches_the_job_and_is_logged(self):
        seen = []
        real = g.subprocess.Popen

        def popen(*a, **kw):
            seen.append(kw["env"]["EVAL_GPU_MEM_MIB"])
            return real(*a, **kw)
        g.subprocess.Popen = popen
        self.assertEqual(self.run_guard(self.job(0.5, 0)), 0)
        expected = g.job_cap(3400, 6144, g.ClassifierMemory(3300, 3700))
        self.assertEqual(seen, [str(expected)])
        self.assertIn(f"job_cap_mib={expected}", g.LOG.read_text())

    def test_a_resume_never_gets_a_smaller_cap(self):
        g.first_cap_path("t").write_text("5000")  # the run first started with more room
        from unittest import mock
        with mock.patch.object(g.RetryBudget, "exhausted", lambda self, now: True):
            self.assertEqual(self.run_guard(self.job(0.1, 0)), g.YIELDED)
        self.assertIn("event=not-started reason=gpu-headroom", g.LOG.read_text())
        self.assertEqual(self.procs, [])

    def test_a_finished_run_forgets_its_cap(self):
        self.assertEqual(self.run_guard(self.job(0.1, 0)), 0)
        self.assertFalse(g.first_cap_path("t").exists())

    def test_one_guarded_job_at_a_time(self):
        import fcntl
        fd = os.open(g.LOCK, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            self.assertEqual(self.run_guard(self.job(0.1, 0)), 2)
            self.assertIn("reason=another-guarded-job-running", g.LOG.read_text())
        finally:
            os.close(fd)

    def test_unknown_classifier_identity_means_no_start(self):
        g.classifier_identity = lambda: None
        from unittest import mock
        with mock.patch.object(g.RetryBudget, "exhausted", lambda self, now: True):
            self.run_guard(self.job(0.1, 0))
        self.assertIn("reason=classifier-identity-unknown", g.LOG.read_text())
        self.assertEqual(self.procs, [])


class MeasurementTests(unittest.TestCase):
    def test_measure_from_file_needs_confirmation_and_old_records_expire(self):
        import tempfile
        from unittest import mock
        with tempfile.TemporaryDirectory() as d:
            samples = Path(d) / "s.txt"
            samples.write_text("\n".join(["3315"] * 700))
            with mock.patch.object(g, "CLASSIFIER_MEMORY", Path(d) / "mem.json"), \
                    mock.patch.object(g, "LOG", Path(d) / "log"):
                self.assertEqual(g.measure_memory(0, str(samples)), 2)
                self.assertEqual(g.measure_memory(0, str(samples), confirmed_no_job=True), 0)
                mem = g.load_classifier_memory()
                self.assertEqual((mem.steady_mib, mem.peak_mib), (3315, 3315))
                self.assertIsNone(g.load_classifier_memory(now=time.time() + 15 * 86400))

    def test_live_measurement_refuses_while_a_job_runs(self):
        from unittest import mock
        with mock.patch.object(g, "job_containers", lambda: ["x"]):
            self.assertEqual(g.measure_memory(1, None), 2)


if __name__ == "__main__":
    unittest.main()
