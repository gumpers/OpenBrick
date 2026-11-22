"""Tests for checkpoint/policy.py."""

import copy
import json
import os
import sys
import unittest

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "checkpoint"))

import policy  # noqa: E402

with open(os.path.join(HERE, "..", "config", "appliance.example.json")) as f:
    EXAMPLE = json.load(f)


def cfg(**changes):
    c = copy.deepcopy(EXAMPLE)
    c.update(changes)
    return c


class ResolutionTests(unittest.TestCase):
    def setUp(self):
        self.p = policy.from_dict(EXAMPLE)

    def test_group_then_device_override(self):
        teen = self.p.devices["iphone-example"]
        self.assertEqual(teen.threshold, 0.35)  # group
        self.assertEqual(teen.reporting, "keys")  # group
        self.assertEqual(teen.fail_mode, "closed")  # default
        mac = self.p.devices["mac-example"]
        self.assertEqual(mac.reporting, "none")  # device
        self.assertEqual(mac.threshold, 0.5)  # default

    def test_ip_lookup_and_unknown(self):
        self.assertEqual(self.p.device_for_ip("192.168.1.10").id, "mac-example")
        self.assertIsNone(self.p.device_for_ip("100.64.0.99"))

    def test_decide_uses_score_then_bool(self):
        teen = self.p.devices["iphone-example"]
        self.assertTrue(teen.decide(0.4, False))
        self.assertFalse(self.p.devices["mac-example"].decide(0.4, True))
        self.assertTrue(teen.decide(None, True))
        self.assertFalse(teen.decide(None, None))

    def test_backend_chain_prefers_device_backend(self):
        c = cfg()
        c["devices"][0]["backend"] = "light"
        p = policy.from_dict(c)
        self.assertEqual([b.name for b in p.backend_chain(p.devices["iphone-example"])], ["light", "vit"])
        self.assertEqual([b.name for b in p.backend_chain(p.devices["mac-example"])], ["vit", "light"])


class ScopeTests(unittest.TestCase):
    def setUp(self):
        self.p = policy.from_dict(EXAMPLE)

    def test_x_is_exact_hosts_only(self):
        self.assertTrue(self.p.host_allowed("pbs.twimg.com"))
        self.assertFalse(self.p.host_allowed("abs.twimg.com"))
        self.assertFalse(self.p.host_allowed("x.pbs.twimg.com"))
        self.assertTrue(self.p.host_allowed("scontent-syd2-1.cdninstagram.com"))
        self.assertFalse(self.p.host_allowed("evilfbcdn.net"))
        self.assertFalse(self.p.host_allowed("example.com"))

    def test_device_platform_subset(self):
        c = cfg()
        c["devices"][0]["platforms"] = ["instagram"]
        p = policy.from_dict(c)
        d = p.devices["iphone-example"]
        self.assertFalse(p.host_allowed("pbs.twimg.com", d))
        self.assertTrue(p.host_allowed("a.fbcdn.net", d))

    def test_name_constraints_are_tight(self):
        nc = self.p.name_constraints()
        self.assertTrue(nc.startswith("critical,"))
        self.assertIn("permitted;DNS:pbs.twimg.com", nc)
        self.assertIn("permitted;DNS:.cdninstagram.com", nc)
        self.assertNotIn("DNS:twimg.com", nc)

    def test_ca_coverage_check(self):
        self.assertEqual(self.p.ca_permits(["twimg.com", ".twimg.com", "cdninstagram.com", "fbcdn.net"]), [])
        self.assertEqual(self.p.ca_permits(["twimg.com"]), ["cdninstagram.com", "fbcdn.net"])

    def test_dns_regex(self):
        import re
        rx = re.compile(self.p.dns_match_regex())
        self.assertTrue(rx.match("pbs.twimg.com."))
        self.assertTrue(rx.match("scontent.cdninstagram.com."))
        self.assertFalse(rx.match("abs.twimg.com."))
        self.assertFalse(rx.match("cdninstagram.com.evil.com."))
        self.assertFalse(rx.match("xfbcdn.net."))


class ValidationTests(unittest.TestCase):
    def bad(self, c, msg):
        with self.assertRaisesRegex(policy.PolicyError, msg):
            policy.from_dict(c)

    def test_rejects(self):
        c = cfg(); c["devices"][1]["ips"] = ["100.64.0.10"]
        self.bad(c, "assigned to both")
        c = cfg(); c["devices"][0]["threshold"] = 1.5
        self.bad(c, "0..1")
        c = cfg(); c["devices"][0]["platforms"] = ["tiktok"]
        self.bad(c, "unknown platforms")
        c = cfg(); c["devices"][0]["backend"] = "nope"
        self.bad(c, "unknown backend")
        c = cfg(); c["devices"][0]["fail_mode"] = "maybe"
        self.bad(c, "fail_mode")
        c = cfg(); c["platforms"]["x"]["zones"] = ["*.twimg.com"]
        self.bad(c, "invalid zone")
        c = cfg(); c["devices"].append({"id": "iphone-example", "ips": ["100.64.0.12"]})
        self.bad(c, "duplicate")
        c = cfg(); c["devices"].append({"id": "x", "ips": []})
        self.bad(c, "no ips")
        c = cfg(); c["appliance"]["mode"] = "cloud"
        self.bad(c, "mode")
        c = cfg(); c["devices"][0]["undecodable"] = "maybe"
        self.bad(c, "undecodable")

    def test_undecodable_defaults_to_pass_and_inherits(self):
        p = policy.from_dict(EXAMPLE)
        self.assertEqual(p.devices["iphone-example"].undecodable, "pass")
        c = cfg(); c["groups"]["teens"]["undecodable"] = "block"
        p = policy.from_dict(c)
        self.assertEqual(p.devices["iphone-example"].undecodable, "block")
        self.assertEqual(p.devices["mac-example"].undecodable, "pass")

    def test_paused_device_is_known_but_disabled(self):
        c = cfg(); c["devices"][0]["enabled"] = False
        p = policy.from_dict(c)
        self.assertFalse(p.device_for_ip("100.64.0.10").enabled)


class EnvCompatTests(unittest.TestCase):
    def test_prototype_env_reproduces_old_scope(self):
        p = policy.from_env({
            "ALLOWED_HOSTS": "pbs.twimg.com,video.twimg.com,.cdninstagram.com,.fbcdn.net",
            "ALLOWED_CLIENT_IPS": "100.64.0.21,100.64.0.22",
            "FAIL_OPEN": "0",
            "CLASSIFIER_URL": "http://classifier:8090",
        })
        self.assertEqual(sorted(p.platforms), ["instagram", "x"])
        self.assertTrue(p.host_allowed("video.twimg.com"))
        self.assertFalse(p.host_allowed("abs.twimg.com"))
        self.assertEqual(len(p.devices), 2)
        d = p.device_for_ip("100.64.0.21")
        self.assertEqual(d.fail_mode, "closed")
        # The prototype logged blocked URLs; blocked media is now logged by hashed ref only.
        self.assertEqual(d.reporting, "keys")
        self.assertEqual(p.backends["vit"].url, "http://classifier:8090/v1/classify")

    def test_undecodable_env(self):
        self.assertEqual(policy.from_env({}).devices["device-1"].undecodable, "pass")
        self.assertEqual(policy.from_env({"UNDECODABLE": "block"}).devices["device-1"].undecodable, "block")
        with self.assertRaises(policy.PolicyError):
            policy.from_env({"UNDECODABLE": "sometimes"})
        self.assertEqual(policy.from_env({"DEVICE_THRESHOLD": "0.35"}).devices["device-1"].threshold, 0.35)
        self.assertEqual(policy.from_env({}).devices["device-1"].threshold, 0.5)

    def test_fail_open_env(self):
        p = policy.from_env({"FAIL_OPEN": "1"})
        self.assertTrue(all(d.fail_open for d in p.devices.values()))

    def test_load_prefers_file(self):
        import tempfile
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "appliance.json")
            with open(path, "w") as f:
                json.dump(EXAMPLE, f)
            self.assertEqual(policy.load(env={"APPLIANCE_CONFIG": path}).source, path)
            self.assertEqual(policy.load(env={"APPLIANCE_CONFIG": path + ".missing"}).source, "env")


class SafeLoadTests(unittest.TestCase):
    def test_broken_file_serves_nobody(self):
        import tempfile
        with tempfile.TemporaryDirectory() as t:
            path = os.path.join(t, "appliance.json")
            with open(path, "w") as f:
                f.write('{"version": 1, "devices": [{"id": "a"}]}')
            pol, err = policy.load_safely(env={"APPLIANCE_CONFIG": path, "ALLOWED_CLIENT_IPS": "100.64.0.21"})
            self.assertIn("no ips", err)
            self.assertEqual(pol.devices, {})
            self.assertIsNone(pol.device_for_ip("100.64.0.21"))
            with open(path, "w") as f:
                f.write("{not json")
            pol, err = policy.load_safely(env={"APPLIANCE_CONFIG": path})
            self.assertTrue(err)
            self.assertEqual(pol.devices, {})

    def test_no_file_keeps_prototype_behaviour(self):
        pol, err = policy.load_safely(env={"APPLIANCE_CONFIG": "/nonexistent/a.json", "ALLOWED_CLIENT_IPS": "100.64.0.21"})
        self.assertIsNone(err)
        self.assertIsNotNone(pol.device_for_ip("100.64.0.21"))


class AdminClientIpsTests(unittest.TestCase):
    def test_admin_defaults_to_every_device_and_can_be_narrowed(self):
        env = {"ALLOWED_CLIENT_IPS": "100.64.0.21,100.64.0.22,100.64.0.23"}
        self.assertEqual(policy.from_env(env).admin_ips, frozenset(env["ALLOWED_CLIENT_IPS"].split(",")))
        env["ADMIN_CLIENT_IPS"] = "100.64.0.21,100.64.0.22"
        p = policy.from_env(env)
        self.assertNotIn("100.64.0.23", p.admin_ips)            # the scroller is never an admin client
        self.assertIsNotNone(p.device_for_ip("100.64.0.23"))     # but it is a device
        d1, d3 = p.device_for_ip("100.64.0.21"), p.device_for_ip("100.64.0.23")
        self.assertEqual((d3.threshold, d3.fail_mode, d3.platforms, d3.undecodable),
                         (d1.threshold, d1.fail_mode, d1.platforms, d1.undecodable))  # same policy as the phone


if __name__ == "__main__":
    unittest.main()
