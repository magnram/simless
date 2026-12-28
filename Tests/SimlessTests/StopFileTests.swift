// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// What simless does when macOS's UIKitSystem crashes (LaunchGuard.swift), with made-up
/// answers of launchd, a made-up cache and small command-line programs.
final class StopFileTests: MadeUpCacheTestCase {
    private func answer(state: String = "running", runs: Int, pid: Int?, crashes: Int? = nil, signal: String? = nil, reason: String? = nil) -> String {
        var lines = ["state = \(state)", "endpoints = {", "\t\"x\" = {", "\t\tpid = 1", "\t}", "}", "runs = \(runs)"]
        if let crashes { lines.append("successive crashes = \(crashes)") }
        if let pid { lines.append("pid = \(pid)") }
        if let signal { lines.append("last terminating signal = \(signal)") }
        if let reason { lines.append("last exit reason = \(reason)") }
        return "gui/501/com.apple.uikitsystemapp = {\n" + lines.map { "\t\($0)\n" }.joined() + "}\n"
    }
    private func service(_ text: String) throws -> LaunchGuard.Service { try XCTUnwrap(LaunchGuard.Service.parse(text)) }
    private let trap = "Trace/BPT trap: 5"

    func testTheAnswerOfLaunchdIsRead() throws {
        let s = try service(answer(runs: 19, pid: 79797, crashes: 18, signal: trap))
        XCTAssertEqual([s.runs, Int(s.pid), s.successiveCrashes, s.signal, s.ends], [19, 79797, 18, 5, 18])
        XCTAssertNil(LaunchGuard.Service.parse("Could not find service"))
        XCTAssertGreaterThanOrEqual(try LaunchGuard.Service.read().runs, 0)
    }

    func testOnlyANewCrashCounts() throws {
        let old = try service(answer(runs: 19, pid: 7, crashes: 18, signal: trap))
        XCTAssertFalse(old.crashed(since: old), "an old signal")
        XCTAssertFalse(try service(answer(state: "not running", runs: 19, pid: nil, reason: "JETSAM_REASON_MEMORY_IDLE_EXIT")).crashed(since: old), "an idle stop")
        XCTAssertFalse(try service(answer(runs: 20, pid: 8, reason: "JETSAM_REASON_MEMORY_IDLE_EXIT")).crashed(since: old), "a start after an idle stop")
        XCTAssertFalse(try service(answer(runs: 20, pid: 8, signal: "Killed: 9")).crashed(since: old), "somebody stopped it")
        XCTAssertTrue(try service(answer(state: "spawn scheduled", runs: 19, pid: nil, crashes: 19, signal: trap)).crashed(since: old))
        XCTAssertTrue(try service(answer(runs: 20, pid: 8, crashes: 19, signal: trap)).crashed(since: old))
        XCTAssertTrue(try service(answer(runs: 2, pid: 8, crashes: 1, signal: trap)).crashed(since: old), "loaded anew, then a crash")
        XCTAssertFalse(try service(answer(runs: 1, pid: 8)).crashed(since: old), "loaded anew")
    }

    func testAStartRightAfterACrashIsRefused() throws {
        func refused(_ text: String, age: Double, report: Double? = nil) throws -> Bool {
            do {
                try LaunchGuard.refuseAfterCrash(report.map { ("x.ips", Date(timeIntervalSinceNow: -$0)) }, service(text), started: { _ in Date(timeIntervalSinceNow: -age) })
                return false
            } catch is LaunchGuard.Crash { return true }
        }
        let crashed = answer(runs: 19, pid: 7, crashes: 18, signal: trap)
        XCTAssertFalse(try refused(crashed, age: 3600, report: 3600))
        XCTAssertTrue(try refused(crashed, age: 5))
        XCTAssertTrue(try refused(crashed, age: 3600, report: 5))
        XCTAssertFalse(try refused(answer(runs: 1, pid: 7), age: 5), "just started, no crash")
        XCTAssertTrue(try refused(answer(state: "spawn scheduled", runs: 19, pid: nil, crashes: 19, signal: trap), age: 0))
        XCTAssertFalse(try refused(answer(state: "not running", runs: 19, pid: nil, signal: trap), age: 0))
    }

    func testTheWatchSeesACrashAndTheStopFile() throws {
        var text = answer(runs: 19, pid: 7, crashes: 18, signal: trap), running: Set<pid_t> = [7], reads = 0
        let date = Date(timeIntervalSinceNow: -3600), reports = "\(root)/reports"
        try mkdirp(reports)
        func watcher() throws -> LaunchGuard.Watcher {
            try .init(reports: reports, read: { reads += 1; return try XCTUnwrap(LaunchGuard.Service.parse(text)) }, started: { running.contains($0) ? date : nil })
        }
        var w = try watcher()
        for _ in 0..<10 { XCTAssertNil(w.look()) }
        XCTAssertEqual(reads, 1, "launchctl runs only when the process is gone")
        // Idle stop, then a new start.
        running = []; text = answer(state: "not running", runs: 19, pid: nil, reason: "JETSAM_REASON_MEMORY_IDLE_EXIT")
        for _ in 0..<4 { XCTAssertNil(w.look()) }
        running = [8]; text = answer(runs: 20, pid: 8)
        for _ in 0..<4 { XCTAssertNil(w.look()) }
        // A crash without a report.
        running = [9]; text = answer(runs: 21, pid: 9, crashes: 1, signal: trap)
        XCTAssertNotNil(w.look()?.crash)

        w = try watcher()
        FileManager.default.createFile(atPath: "\(reports)/UIKitSystem-1.ips", contents: nil, attributes: [.creationDate: Date(timeIntervalSinceNow: 1)])
        XCTAssertTrue(w.look()?.crash?.contains("UIKitSystem-1.ips") ?? false)
        try FileManager.default.removeItem(atPath: "\(reports)/UIKitSystem-1.ips")

        w = try watcher()
        XCTAssertNil(w.look())
        LaunchGuard.leaveStopFile("a test")
        let seen = try XCTUnwrap(w.look())
        XCTAssertNil(seen.crash, "another simless's file")
    }

    func testAWatchThatGetsNoAnswerEndsAfterSomeFailuresInARow() throws {
        struct NoAnswer: Error {}
        var fails = false, running = true
        let good = try service(answer(runs: 19, pid: 7)), date = Date()
        let w = try LaunchGuard.Watcher(reports: root, read: { if fails { throw NoAnswer() }; return good }, started: { _ in running ? date : nil })
        fails = true
        for _ in 0..<10 { XCTAssertNil(w.look(), "the service runs, so nobody has to ask") }
        running = false
        let patience = LaunchGuard.Watcher.patience
        for _ in 1..<patience { XCTAssertNil(w.look()) }
        // One answer, and it counts from the start again.
        fails = false
        XCTAssertNil(w.look())
        fails = true
        var looks = 0, stop: LaunchGuard.Stop?
        while stop == nil, looks < 20 { stop = w.look(); looks += 1 }
        XCTAssertTrue((patience...patience + 1).contains(looks), "\(looks)")
        guard case .blind = stop else { return XCTFail("\(String(describing: stop))") }
        XCTAssertFalse(LaunchGuard.isStopped, "no crash is known, so other sessions go on")
    }

    func testTheStopFileStopsEveryStartUntilAPersonRemovesIt() throws {
        XCTAssertNoThrow(try LaunchGuard.refuseIfStopped())
        LaunchGuard.leaveStopFile("crash report first.ips")
        LaunchGuard.leaveStopFile("crash report second.ips")
        let slot = try makeSlot(1)
        for start in [{ try LaunchGuard.begin() }, { try LaunchGuard.check(slot) }, { _ = try Native.launch(slot, env: [:], args: [], log: "\(self.root)/log") }] {
            XCTAssertThrowsError(try start()) {
                XCTAssertTrue("\($0)".contains("first.ips") && !"\($0)".contains("second.ips") && "\($0)".contains("rm '\(LaunchGuard.stopFile)'"), "\($0)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Paths.cache).filter { $0.hasPrefix("STOPPED") }, ["STOPPED"])
        // Not even clean --all, and an empty or unreadable one stops too.
        try saveState([])
        try Cleanup.clean(all: true)
        XCTAssertTrue(LaunchGuard.isStopped)
        try "".write(toFile: LaunchGuard.stopFile, atomically: true, encoding: .utf8)
        chmod(LaunchGuard.stopFile, 0)
        XCTAssertThrowsError(try LaunchGuard.refuseIfStopped())
        try FileManager.default.removeItem(atPath: LaunchGuard.stopFile)
        XCTAssertNoThrow(try LaunchGuard.refuseIfStopped())
    }

    /// Hosts that start while the others are being killed go too, and there is an end to it.
    func testHostsThatStartMeanwhileAreKilledToo() throws {
        let slot = try makeSlot(1), program = "\(slot.dir)/Native/App.app/App"
        let first = try startProgram(at: program), rest = Locked<[Process]>([])
        Thread.detachNewThread {
            for _ in 0..<5 {
                Thread.sleep(forTimeInterval: 0.1)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: program)
                try? p.run()
                rest.mutate { $0.append(p) }
            }
        }
        XCTAssertEqual(Native.killAll(limit: 10) { Native.pids(under: Paths.slots) }, [])
        XCTAssertEqual(rest.value.count, 5)
        XCTAssertFalse(([first] + rest.value).contains { $0.isRunning })
        let t = now()
        XCTAssertEqual(Native.killAll(limit: 0.3) { [999_999] }, [999_999])
        XCTAssertLessThan(now() - t, 2)
    }
}
