#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.
"""python3 -I compare/test_compare.py"""
import copy, importlib.util, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.realpath(__file__))
spec = importlib.util.spec_from_file_location("compare", os.path.join(HERE, "compare.py"))
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)


def sample(name):
    with open(os.path.join(HERE, "samples", name)) as f:
        return json.load(f)


def side(**statuses):
    return {k: {"status": v, "reason": "", "seconds": 1, "raw": k} for k, v in statuses.items()}


class XCResult(unittest.TestCase):
    def setUp(self):
        self.tests, self.summary = sample("xcresult-tests.json"), sample("xcresult-summary.json")

    def read(self):
        return c.read_xcresult(self.tests, self.summary)

    def test_reasons_say_where(self):
        got = self.read()
        self.assertEqual(got["AppTests/Sums/testFails"]["reason"], 'Sums.swift:12: XCTAssertEqual failed: ("1") is not equal to ("2")')
        self.assertEqual(got["AppTests/Sums/testSkips"]["reason"], "Test skipped - no network")
        self.assertEqual(got["AppTests/Sums/testCrashes"]["status"], "crashed")

    def cases(self):
        return self.tests["testNodes"][0]["children"][0]["children"][0]["children"]

    def test_every_status(self):
        got = {k: v["status"] for k, v in self.read().items()}
        self.assertEqual(got, {
            "AppTests/Sums/testAdds": "passed", "AppTests/Sums/testFails": "failed", "AppTests/Sums/testSkips": "skipped",
            "AppTests/Sums/testCrashes": "crashed", "AppTests/Sums/testRetried": "flaky", "AppTests/Outer/Inner/adds(value:)": "passed"})

    def test_reasons_and_ids(self):
        t = self.read()["AppTests/Sums/testFails"]
        self.assertEqual(t["raw"], "AppTests/Sums/testFails()")
        self.assertIn("XCTAssertEqual failed", t["reason"])

    def test_empty(self):
        with self.assertRaises(c.Unusable):
            c.read_xcresult({"testNodes": []}, {"totalTestCount": 0})

    def test_a_test_that_is_counted_but_not_listed(self):
        self.cases().pop()
        with self.assertRaises(c.Unusable):
            self.read()

    def test_a_failure_that_is_counted_but_not_listed(self):
        self.summary["failedTests"] += 1
        with self.assertRaises(c.Unusable):
            self.read()

    def test_an_unknown_result_is_missing(self):
        self.cases()[0]["result"] = "unknown"
        self.assertEqual(self.read()["AppTests/Sums/testAdds"]["status"], "missing")

    def test_the_same_test_twice(self):
        self.cases().append(copy.deepcopy(self.cases()[0]))
        self.summary["totalTestCount"] += 1
        with self.assertRaises(c.Unusable):
            self.read()


class Simless(unittest.TestCase):
    def setUp(self):
        self.results = sample("simless.json")

    def test_every_status(self):
        got = {k: v["status"] for k, v in c.read_simless(self.results, ["AppTests/Server"]).items()}
        self.assertEqual(got, {
            "AppTests/Sums/testAdds": "passed", "AppTests/Sums/testFails": "failed", "AppTests/Sums/testSkips": "skipped",
            "AppTests/Sums/testCrashes": "crashed", "AppTests/Sums/testRetried": "flaky", "AppTests/Outer/Inner/adds(value:)": "passed",
            "AppTests/Sums/testGone": "missing"})

    def test_a_marked_test_must_run(self):
        with self.assertRaises(c.Unusable):
            c.read_simless(self.results)

    def test_a_run_that_stopped(self):
        with self.assertRaisesRegex(c.Unusable, "running"):
            c.read_simless({"ok": False, "error": "running", "tests": {}})

    def test_empty(self):
        for tests in ({}, {"A/b/c": {"status": "not-run"}}):
            with self.assertRaises(c.Unusable):
                c.read_simless({"ok": True, "tests": tests})

    def test_ok_that_disagrees_with_the_list(self):
        self.results["ok"] = True
        with self.assertRaises(c.Unusable):
            c.read_simless(self.results, ["AppTests/Server"])


class ExitCodes(unittest.TestCase):
    def test_a_code_that_disagrees(self):
        c.check_exit("x", 0, side(a="passed", b="skipped"))
        c.check_exit("x", 65, side(a="passed", b="failed"))
        for code, tests in ((65, side(a="passed")), (0, side(a="failed")), (0, side(a="missing"))):
            with self.assertRaises(c.Unusable):
                c.check_exit("x", code, tests)


class Compare(unittest.TestCase):
    def kinds(self, a, b, marks=None):
        return {r["test"]: r["kind"] for r in c.compare(a, b, marks)}

    def test_every_pair(self):
        for simless, simulator, want in [
            ("passed", "passed", "same"), ("skipped", "skipped", "same"),
            ("passed", "failed", "hidden"), ("passed", "crashed", "hidden"), ("flaky", "failed", "hidden"),
            ("failed", "passed", "only-simless"), ("crashed", "passed", "only-simless"), ("failed", "flaky", "only-simless"),
            ("failed", "failed", "both-fail"), ("crashed", "failed", "both-fail"),
            ("skipped", "passed", "skipped"), ("passed", "skipped", "skipped"), ("skipped", "failed", "skipped"), ("failed", "skipped", "skipped"),
            ("flaky", "passed", "unstable"), ("passed", "flaky", "unstable"),
            ("missing", "passed", "missing"), ("passed", "missing", "missing"), ("missing", "missing", "missing"),
        ]:
            self.assertEqual(c.kind(simless, simulator), want, f"{simless} / {simulator}")

    def test_a_test_on_one_side_only(self):
        self.assertEqual(self.kinds(side(a="passed"), side(a="passed", b="passed")), {"a": "same", "b": "missing"})
        self.assertEqual(self.kinds(side(a="passed", b="passed"), side(a="passed")), {"a": "same", "b": "missing"})

    def test_worst_first(self):
        rows = c.compare(side(a="passed", b="failed", z="passed"), side(a="passed", b="passed", z="failed"))
        self.assertEqual([r["test"] for r in rows], ["z", "b", "a"])

    def test_verdict(self):
        same, differs = side(a="passed"), side(a="failed")
        self.assertEqual(c.verdict(c.compare(same, same), []), 0)
        self.assertEqual(c.verdict(c.compare(differs, same), []), 1)
        self.assertEqual(c.verdict(c.compare(differs, same, {"a": "needs an iPhone"}), []), 0)
        self.assertEqual(c.verdict(c.compare(same, same), ["cut short"]), 2)
        self.assertEqual(c.verdict([], []), 2)

    def test_a_mark_covers_its_class_only(self):
        self.assertTrue(c.under("T/A/b()", "T/A"))
        self.assertFalse(c.under("T/AB/b", "T/A"))

    def test_the_repeat(self):
        rows = c.compare(side(a="failed", b="failed", d="failed"), side(a="passed", b="passed", d="passed"))
        c.add_repeat(rows, side(a="passed", b="failed"), side(a="passed", b="passed", d="passed"))
        got = {r["test"]: r["kind"] for r in rows}
        self.assertEqual(got, {"a": "unstable", "b": "only-simless", "d": "only-simless"})
        self.assertEqual(c.verdict(rows, []), 1)

    def test_the_report_names_every_difference(self):
        rows = c.compare(side(a="passed", b="failed", s="skipped"), side(a="failed", b="passed", s="skipped"))
        text = c.report("t", ["f"], [{"name": "unit", "rows": rows, "broken": ["cut short"], "times": {"simless": {"wait": 0, "build": 1, "test": 2.25}}}])
        self.assertLess(text.index("Passes in simless, fails in the simulator (1)"), text.index("Fails in simless, passes in the simulator (1)"))
        self.assertIn("NOT TRUSTED: cut short", text)
        self.assertIn("Skipped in both (1)", text)


class Running(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(lambda: __import__("shutil").rmtree(self.dir))

    def path(self, *p):
        return os.path.join(self.dir, *p)

    def test_phases(self):
        lines = [(1, "Waiting for one..."), (9, "Command line invocation:"), (50, "Test Suite 'All tests' started at x"), (51, "Testing started")]
        self.assertEqual(c.phases(lines, 100), {"wait": 9, "build": 41, "test": 50})
        self.assertEqual(c.phases(lines[:2], 100), {"wait": 9, "build": None, "test": None})

    def test_the_config_comes_back_byte_for_byte(self):
        before = b'{ "isolate": true,\n"tests": {"hosts": 2, "simulatorOnly": {"T/A": "x", "T/Server": "y"}}}'
        with open(self.path(".simless.json"), "wb") as f:
            f.write(before)
        with self.assertRaises(KeyboardInterrupt), c.unmarked(self.dir, {"T/Server": "y"}):
            now = c.load(self.path(".simless.json"))
            self.assertEqual(now, {"isolate": True, "tests": {"hosts": 2, "simulatorOnly": {"T/Server": "y"}}})
            raise KeyboardInterrupt
        with open(self.path(".simless.json"), "rb") as f:
            self.assertEqual(f.read(), before)

    def saved(self, exit=65, versions="v"):
        c.save(self.path("tests.json"), sample("xcresult-tests.json"))
        c.save(self.path("summary.json"), sample("xcresult-summary.json"))
        c.save(self.path("run.json"), {"exit": exit, "times": {}, "versions": versions})

    def test_a_saved_simulator_result(self):
        with self.assertRaises(c.Unusable):
            c.saved_simulator(self.dir, "v")
        self.saved()
        self.assertEqual(len(c.saved_simulator(self.dir, "v")[0]), 6)
        with self.assertRaises(c.Unusable):
            c.saved_simulator(self.dir, "another Xcode")
        self.saved(exit=0)
        with self.assertRaises(c.Unusable):
            c.saved_simulator(self.dir, "v")

    def test_the_name_of_the_code(self):
        git = lambda *a: subprocess.run(["git", "-C", self.dir, "-c", "user.name=t", "-c", "user.email=t@example.com", *a], check=True, capture_output=True)
        git("init")
        with open(self.path("a"), "w") as f:
            f.write("1")
        git("add", ".")
        git("commit", "-m", "x")
        clean = c.tree(self.dir)
        self.assertNotIn("+", clean)
        with open(self.path("b"), "w") as f:
            f.write("1")
        added = c.tree(self.dir)
        self.assertTrue(added.startswith(clean + "+"))
        with open(self.path("b"), "w") as f:
            f.write("2")
        self.assertNotEqual(c.tree(self.dir), added)

    def test_a_missing_exit_is_seen(self):
        code, lines, _ = c.logged([sys.executable, "-c", "print('hi'); raise SystemExit(3)"], self.dir, self.path("log"))
        self.assertEqual((code, lines[0][1]), (3, "hi"))

    def test_a_simless_that_cannot_run_is_not_an_ordinary_difference(self):
        subprocess.run(["git", "init", "-q", self.dir], check=True)
        subprocess.run(["git", "-C", self.dir, "-c", "user.name=a", "-c", "user.email=a@example.com", "commit", "-q", "--allow-empty", "-m", "x"], check=True)
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "compare.py"), os.path.join(HERE, "example.json"), "--app", self.dir,
                            "--simless", "/usr/bin/false", "--store", self.path("store")], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn("NOT TRUSTED", r.stderr)


if __name__ == "__main__":
    unittest.main()
