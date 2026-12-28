#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.
"""Runs the same tests of the same commit in simless and in an iOS Simulator, and lists every difference.

    python3 -I compare/compare.py compare/example.json --app <checkout> --simless <simless> --store <folder>
        [--suite unit]... [--simulator auto|saved|run] [--only <id>]... [--repeat] [--lock <file>]

See compare/README.md. Exit code: 0 no difference but the marked ones, 1 differences, 2 a run that can't be trusted.
"""
import argparse, contextlib, fcntl, hashlib, json, os, re, subprocess, sys, time

CONFIG = ".simless.json"
RED = {"failed", "crashed"}
GREEN = {"passed", "flaky"}


class Unusable(Exception):
    """A run that says nothing about the tests: empty, cut short, or two answers that disagree."""


# Reading results: both readers return {test id: {"status", "reason", "seconds", "raw"}}, where status is
# passed, failed, crashed, skipped, flaky (failed, then passed in the same run) or missing.

def test_id(raw):
    """One spelling for both sides: an XCTest id has "()" in an xcresult and none in simless's results."""
    return raw[:-2] if raw.endswith("()") else raw


def read_xcresult(tests, summary):
    out = {}

    def reasons(node):
        at = node.get("sourceLocation")
        where = f"{os.path.basename(at['filePath'])}:{at['lineNumber']}: " if at else ""
        found = [where + node["name"]] if node.get("nodeType") in ("Failure Message", "Skip Message") else []
        for child in node.get("children", []):
            found += reasons(child)
        return found

    def walk(node, bundle):
        kind = node.get("nodeType")
        if kind in ("Unit test bundle", "UI test bundle"):
            bundle = node["name"]
        if kind != "Test Case":
            for child in node.get("children", []):
                walk(child, bundle)
            return
        if bundle is None or not node.get("nodeIdentifier"):
            raise Unusable(f"a test without a bundle or an id in the xcresult: {node.get('name')}")
        raw = f"{bundle}/{node['nodeIdentifier']}"
        why = reasons(node)
        status = {"Passed": "passed", "Expected Failure": "passed", "Failed": "failed", "Skipped": "skipped"}.get(node.get("result"), "missing")
        if status == "failed" and any(re.search(r"(^|: )(Crash: |.* crashed|Test crashed)", w) for w in why):
            status = "crashed"
        tries = {c.get("result") for c in node.get("children", []) if c.get("nodeType") == "Repetition"}
        if len(tries) > 1 and "Passed" in tries:
            status = "flaky"
        add(out, raw, status, "; ".join(why), node.get("durationInSeconds"))

    for node in tests.get("testNodes", []):
        walk(node, None)
    if not out:
        raise Unusable("the xcresult holds no test")
    if summary.get("totalTestCount") != len(out):
        raise Unusable(f"the xcresult counts {summary.get('totalTestCount')} tests, but lists {len(out)}")
    # A test that failed and then passed can count as either.
    failed = sum(t["status"] in RED | {"flaky"} for t in out.values())
    if summary.get("failedTests", 0) > failed:
        raise Unusable(f"the xcresult counts {summary['failedTests']} failed tests, but lists {failed}")
    return out


def read_simless(results, leave_out=()):
    if results.get("error"):
        raise Unusable(f"simless stopped: {results['error']}")
    out = {}
    for raw, t in results.get("tests", {}).items():
        if any(under(raw, mark) for mark in leave_out):
            continue
        status = {"not-run": "missing", "not-built": "missing"}.get(t["status"], t["status"])
        if status not in {"passed", "failed", "crashed", "skipped", "flaky", "missing"}:
            raise Unusable(f"simless left {raw} out ({t['status']}), so there is nothing to compare")
        add(out, raw, status, "; ".join(t.get("issues", [])) or t.get("reason", ""), t.get("seconds"))
    if not any(t["status"] != "missing" for t in out.values()):
        raise Unusable("simless ran no test")
    bad = any(t["status"] in RED | {"missing"} for t in out.values())
    if results.get("ok") is not (not bad):
        raise Unusable(f"simless says ok: {results.get('ok')}, but its list of tests says otherwise")
    return out


def add(out, raw, status, reason, seconds):
    key = test_id(raw)
    if key in out:
        raise Unusable(f"{key} is in the results twice")
    out[key] = {"status": status, "reason": reason, "seconds": seconds, "raw": raw}


def under(test, mark):
    test, mark = test_id(test), test_id(mark)
    return test == mark or test.startswith(mark + "/")


def check_exit(side, code, tests):
    """An exit code that disagrees with the results: the run broke somewhere the results don't show."""
    bad = any(t["status"] in RED | {"missing"} for t in tests.values())
    if (code != 0) != bad:
        raise Unusable(f"{side} ended with exit code {code}, but its results show {'a' if bad else 'no'} failure")


# ---------------------------------------------------------------- comparing

KINDS = [
    ("hidden", "Passes in simless, fails in the simulator"),
    ("only-simless", "Fails in simless, passes in the simulator"),
    ("missing", "Missing on one side or both"),
    ("skipped", "Skipped on one side only"),
    ("unstable", "Unstable: two answers for the same code"),
    ("both-fail", "Fails in both"),
]
DIFFERENT = {"hidden", "only-simless", "missing", "skipped", "unstable"}


def kind(simless, simulator):
    if "missing" in (simless, simulator):
        # simless is green and the simulator never answered: as bad as a failure there.
        return "missing"
    if simulator in RED:
        return "hidden" if simless in GREEN else "skipped" if simless == "skipped" else "both-fail"
    if simless in RED:
        return "skipped" if simulator == "skipped" else "only-simless"
    if (simless == "skipped") != (simulator == "skipped"):
        return "skipped"
    return "unstable" if "flaky" in (simless, simulator) else "same"


def compare(simless, simulator, marks=None):
    """Every test of either side, worst first. `marks`: tests.simulatorOnly, whose differences are known."""
    rows = []
    gone = {"status": "missing", "reason": "not in the results", "seconds": None, "raw": None}
    for test in sorted(simless.keys() | simulator.keys()):
        a, b = simless.get(test, gone), simulator.get(test, gone)
        mark = next((why for m, why in (marks or {}).items() if under(test, m)), None)
        rows.append({"test": test, "kind": kind(a["status"], b["status"]), "simless": a, "simulator": b, "mark": mark})
    order = [k for k, _ in KINDS] + ["same"]
    return sorted(rows, key=lambda r: (order.index(r["kind"]), r["test"]))


def add_repeat(rows, simless, simulator):
    """The differing tests, run once more. A side with two answers is unstable, whatever the other one says."""
    gone = {"status": "missing"}
    for r in rows:
        if r["kind"] not in DIFFERENT:
            continue
        r["again"] = {"simless": simless.get(r["test"], gone)["status"], "simulator": simulator.get(r["test"], gone)["status"]}
        if r["kind"] != "missing" and "missing" not in r["again"].values() and (
                r["again"]["simless"] != r["simless"]["status"] or r["again"]["simulator"] != r["simulator"]["status"]):
            r["first"], r["kind"] = r["kind"], "unstable"


def verdict(rows, broken):
    if broken or not rows:
        return 2
    return 1 if any(r["kind"] in DIFFERENT and not r["mark"] for r in rows) else 0


# ---------------------------------------------------------------- report

def cell(text, width=300):
    text = re.sub(r"\s+", " ", text or "").replace("|", "\\|")
    return text if len(text) <= width else text[:width - 1] + "…"


def report(title, facts, suites):
    out = [f"# {title}", ""] + [f"- {f}" for f in facts] + [""]
    for s in suites:
        rows = s["rows"]
        out += [f"## {s['name']}", ""]
        for b in s["broken"]:
            out += [f"NOT TRUSTED: {b}", ""]
        out += ["| | tests | passed | failed | crashed | skipped | flaky | missing | waited | build | test |", "|---|" + "---:|" * 10]
        for side in ("simless", "simulator"):
            n = lambda status: sum(r[side]["status"] == status for r in rows)
            t = s["times"].get(side, {})
            times = ["" if t.get(k) is None else f"{t[k]:.1f} s" for k in ("wait", "build", "test")]
            out.append(f"| {side} | {len(rows) - n('missing')} | " + " | ".join(
                [str(n(x)) for x in ("passed", "failed", "crashed", "skipped", "flaky", "missing")] + times) + " |")
        out.append("")
        for key, heading in KINDS:
            some = [r for r in rows if r["kind"] == key]
            if not some:
                continue
            out += [f"### {heading} ({len(some)})", "", "| test | simless | simulator | again | reason |", "|---|---|---|---|---|"]
            for r in some:
                again = f"{r['again']['simless']} / {r['again']['simulator']}" if "again" in r else ""
                why = r["simulator"]["reason"] if key == "hidden" else r["simless"]["reason"] or r["simulator"]["reason"]
                mark = f" Marked: {r['mark']}." if r["mark"] else ""
                out.append(f"| {r['test']} | {r['simless']['status']} | {r['simulator']['status']} | {again} | {cell(why)}{cell(mark)} |")
            out.append("")
        same = [r for r in rows if r["mark"] and r["kind"] == "same"]
        if same:
            out += ["Marked simulator-only, but the same in both (the mark can go): " + ", ".join(r["test"] for r in same), ""]
        both = [r for r in rows if r["kind"] == "same" and r["simless"]["status"] == "skipped"]
        if both:
            groups = {}
            for r in both:
                groups.setdefault(r["test"].rsplit("/", 1)[0], []).append(r)
            out += [f"### Skipped in both ({len(both)})", "", "| class | tests | reason |", "|---|---:|---|"]
            out += [f"| {c} | {len(g)} | {cell(g[0]['simless']['reason'] or g[0]['simulator']['reason'], 120)} |" for c, g in sorted(groups.items())]
            out.append("")
    return "\n".join(out)


# ---------------------------------------------------------------- running

def output(cmd, cwd=None):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        raise Unusable(f"{' '.join(cmd)} failed: {r.stderr.strip()[-300:]}")
    return r.stdout


def tree(app):
    """Which code this is: the commit, and a digest of what differs from it."""
    commit = output(["git", "-C", app, "rev-parse", "HEAD"]).strip()
    diff = subprocess.run(["git", "-C", app, "diff", "--binary", "HEAD"], capture_output=True, check=True).stdout
    for f in sorted(output(["git", "-C", app, "ls-files", "-z", "--others", "--exclude-standard"]).split("\0")):
        if f:
            with open(os.path.join(app, f), "rb") as h:
                diff += f.encode() + h.read()
    return commit + ("" if not diff else "+" + hashlib.sha256(diff).hexdigest()[:12])


@contextlib.contextmanager
def held(lock):
    """The seconds waited for `lock`, which other jobs take with lockf(1) or flock(2)."""
    if not lock:
        yield 0.0
        return
    start = time.time()
    with open(lock, "a") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield time.time() - start


def logged(cmd, cwd, log):
    """Runs `cmd`; its exit code and its output as (seconds since the start, line)."""
    start, lines = time.time(), []
    with open(log, "w") as f:
        p = subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        for line in p.stdout:
            lines.append((time.time() - start, line.rstrip("\n")))
            f.write(f"{lines[-1][0]:8.1f} {line}")
            f.flush()
    return p.wait(), lines, time.time() - start


def phases(lines, total):
    """Seconds a script waited for a simulator, built, and tested, from what xcodebuild prints."""
    def first(pattern, after=0.0):
        return next((t for t, l in lines if t >= after and re.search(pattern, l)), None)
    build = first(r"^Command line invocation:")
    test = first(r"^Testing started|^Test Suite .* started|Test run started", build or 0.0)
    return {"wait": build, "build": None if None in (build, test) else test - build, "test": None if test is None else total - test}


@contextlib.contextmanager
def unmarked(app, leave_out):
    """The app's config without its simulator-only marks, so simless runs those tests too. The rest stays as it is."""
    path = os.path.join(app, CONFIG)
    with open(path, "rb") as f:
        before = f.read()
    config = json.loads(before)
    marks = config.get("tests", {}).get("simulatorOnly", {})
    if marks:
        config["tests"]["simulatorOnly"] = {k: v for k, v in marks.items() if k in leave_out}
    try:
        write(path, json.dumps(config, indent=2).encode())
        yield
    finally:
        write(path, before)


def write(path, data):
    with open(path + ".new", "wb") as f:
        f.write(data)
    os.replace(path + ".new", path)


def save(path, value):
    write(path, json.dumps(value, indent=1, sort_keys=True).encode())


def load(path):
    with open(path) as f:
        return json.load(f)


def run_simulator(app, suite, only, folder, lock, versions):
    os.makedirs(folder, exist_ok=True)
    bundle = os.path.join(folder, f"{int(time.time())}.xcresult")
    ids = [suite["one"].format(id=i, method=test_id(i).rsplit("/", 1)[-1]) for i in only]
    cmd = (suite["simulatorSome"] if only else suite["simulator"]) + ids + ["-resultBundlePath", bundle]
    # A saved result is whole or not there: this run's answer replaces it at the end.
    with contextlib.suppress(FileNotFoundError):
        os.remove(os.path.join(folder, "run.json"))
    with held(lock) as waited:
        code, lines, total = logged(cmd, app, os.path.join(folder, "simulator.log"))
    if not os.path.exists(bundle):
        raise Unusable(f"the simulator run left no xcresult (exit code {code}); see {folder}/simulator.log")
    times = phases(lines, total)
    times["wait"] = waited + (times["wait"] or 0.0)
    for part in ("tests", "summary"):
        save(os.path.join(folder, part + ".json"),
             json.loads(output(["xcrun", "xcresulttool", "get", "test-results", part, "--path", bundle])))
    save(os.path.join(folder, "run.json"), {"exit": code, "times": times, "command": cmd, "versions": versions, "xcresult": bundle})


def saved_simulator(folder, versions):
    """(tests, times, what ran it) of the saved simulator run in `folder`."""
    path = os.path.join(folder, "run.json")
    if not os.path.exists(path):
        raise Unusable(f"no saved simulator result in {folder}")
    run = load(path)
    if run["versions"] != versions:
        raise Unusable(f"the saved simulator result is from {run['versions']}, and this Mac has {versions}")
    tests = read_xcresult(load(os.path.join(folder, "tests.json")), load(os.path.join(folder, "summary.json")))
    check_exit("the simulator", run["exit"], tests)
    return tests, run["times"]


def work_folder(app, simless):
    """simless's folder for this checkout, where it leaves its results."""
    work = os.path.join(json.loads(output(simless + ["status", "--json"], cwd=app))["disk"]["path"], "work")
    for name in os.listdir(work):
        with contextlib.suppress(FileNotFoundError, NotADirectoryError), open(os.path.join(work, name, "worktree.txt")) as f:
            if os.path.realpath(f.read().strip()) == app:
                return os.path.join(work, name)
    raise Unusable(f"simless has no work folder for {app}")


def run_simless(app, simless, selection, ui, leave_out, folder, lock):
    os.makedirs(folder, exist_ok=True)
    times = {"wait": 0.0, "build": 0.0}
    with unmarked(app, leave_out):
        if subprocess.run(simless + ["current"], cwd=app, capture_output=True).returncode != 0:
            with held(lock) as waited:
                code, _, times["build"] = logged(simless + ["up"], app, os.path.join(folder, "up.log"))
            times["wait"] = waited
            if code != 0:
                raise Unusable(f"simless did not build the app; see {folder}/up.log")
        started = time.time()
        code, _, times["test"] = logged(simless + ["test"] + selection + ["--no-build"], app, os.path.join(folder, "simless.log"))
    path = os.path.join(work_folder(app, simless), "ui-test-results.json" if ui else "test-results.json")
    if not os.path.exists(path) or os.path.getmtime(path) < started - 1:
        raise Unusable(f"simless left no results (exit code {code}); see {folder}/simless.log")
    results = load(path)
    save(os.path.join(folder, "results.json"), results)
    tests = read_simless(results, leave_out)
    check_exit("simless", code, tests)
    return tests, times


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("config")
    p.add_argument("--app", required=True, help="the app's checkout")
    p.add_argument("--simless", required=True, help="the simless command (words separated by spaces)")
    p.add_argument("--store", required=True, help="where results are kept, by commit")
    p.add_argument("--suite", action="append", help="a suite of the config (default: all)")
    p.add_argument("--only", action="append", default=[], help="Target/Class[/method]: only these tests (one --suite)")
    p.add_argument("--simulator", choices=["auto", "saved", "run"], default="auto",
                   help="auto: use the saved result of the same code, Xcode and macOS, else run; saved: never run; run: always run")
    p.add_argument("--repeat", action="store_true", help="run the tests that differ once more on both sides")
    p.add_argument("--lock", help="a file to lock around builds and simulator runs, shared with other jobs")
    a = p.parse_args()

    config, app, simless = load(a.config), os.path.realpath(a.app), a.simless.split()
    names = a.suite or list(config["suites"])
    if a.only and len(names) != 1:
        p.error("--only takes one --suite")
    leave_out = config.get("leaveOut", {})
    code_id = tree(app)
    versions = {"xcode": " ".join(output(["xcodebuild", "-version"]).split()), "macos": output(["sw_vers", "-buildVersion"]).strip()}
    simless_version = output(simless + ["version"], cwd=app)
    marks = {k: v for k, v in load(os.path.join(app, CONFIG)).get("tests", {}).get("simulatorOnly", {}).items() if k not in leave_out}
    scope = "" if not a.only else "-" + hashlib.sha256("\n".join(sorted(a.only)).encode()).hexdigest()[:8]
    base = os.path.join(os.path.realpath(a.store), code_id)
    out_dir = os.path.join(base, time.strftime("%Y%m%d-%H%M%S"))
    os.makedirs(out_dir)

    suites = []
    for name in names:
        suite, broken, times, sides = config["suites"][name], [], {}, {"simless": {}, "simulator": {}}

        def simulator(only, folder, mode):
            if mode != "run":
                try:
                    return saved_simulator(folder, versions)
                except Unusable:
                    if mode == "saved":
                        raise
            run_simulator(app, suite, only, folder, a.lock, versions)
            return saved_simulator(folder, versions)

        for side, run in (
            ("simulator", lambda: simulator(a.only, os.path.join(base, f"simulator-{name}{scope}"), a.simulator)),
            ("simless", lambda: run_simless(app, simless, a.only or suite["simless"], suite.get("ui", False), leave_out, os.path.join(out_dir, name), a.lock)),
        ):
            try:
                sides[side], times[side] = run()
            except Unusable as e:
                broken.append(str(e))
        rows = compare(sides["simless"], sides["simulator"], marks)
        again = [r for r in rows if r["kind"] in DIFFERENT and None not in (r["simless"]["raw"], r["simulator"]["raw"])]
        if a.repeat and again and not broken:
            try:
                first, _ = simulator([r["simulator"]["raw"] for r in again], os.path.join(out_dir, name + "-again"), "run")
                second, _ = run_simless(app, simless, [r["simless"]["raw"] for r in again], suite.get("ui", False), leave_out, os.path.join(out_dir, name + "-again"), a.lock)
                add_repeat(rows, second, first)
            except Unusable as e:
                broken.append(f"the repeat: {e}")
        if tree(app) != code_id:
            broken.append("the code changed during the run")
        suites.append({"name": name, "rows": rows, "broken": broken, "times": times})

    result = max(verdict(s["rows"], s["broken"]) for s in suites)
    facts = [f"Code: {code_id}", f"Xcode: {versions['xcode']}, macOS {versions['macos']}",
             "simless: " + cell(simless_version),
             "Left out: " + ("; ".join(f"{k} ({v})" for k, v in leave_out.items()) or "nothing"),
             "Result: " + ["no difference but the marked ones", "DIFFERENCES", "NOT TRUSTED: a run was empty, cut short or gave two answers"][result]]
    text = report("simless and the simulator", facts, suites)
    write(os.path.join(out_dir, "report.md"), text.encode())
    save(os.path.join(out_dir, "report.json"), {"code": code_id, "versions": versions, "exit": result, "suites": suites})
    print(text)
    print(f"{out_dir}/report.md")
    sys.exit(result)


if __name__ == "__main__":
    try:
        main()
    except Unusable as e:
        print(f"NOT TRUSTED: {e}", file=sys.stderr)
        sys.exit(2)
