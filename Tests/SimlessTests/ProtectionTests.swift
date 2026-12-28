// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// No host runs outside its sandbox: SimlessRuntime has to be there before a start, and the
/// kernel has to say so after it. The "hosts" here are small command-line programs.
final class ProtectionTests: MadeUpCacheTestCase {
    /// As Runtime/Isolation.swift does, after a moment: the profile in $PROFILE.
    private static let sandboxes = """
        #include <stdint.h>
        #include <stdlib.h>
        #include <unistd.h>
        extern int sandbox_init_with_parameters(const char *, uint64_t, const char *const[], char **);
        __attribute__((constructor)) static void go(void) {
            const char *none[] = { 0 }; char *error = 0; usleep(200000);
            if (getenv("PROFILE") && sandbox_init_with_parameters(getenv("PROFILE"), 0, none, &error) != 0) exit(70);
        }
        """
    private var ours: String { "(version 1)(allow default)(deny file-write* (subpath \"\(Paths.home)\"))(deny file-read* (subpath \"\(Paths.home)\"))" }

    private func start(_ env: [String: String], after moment: Double = 0) throws -> pid_t {
        let program = "\(root)/program", library = "\(root)/library.dylib"
        if !exists(program) {
            // The app's own code leaves a file.
            try compile("#include <fcntl.h>\n#include <stdlib.h>\n#include <unistd.h>\nint main(void) { close(open(getenv(\"RAN\"), O_CREAT | O_WRONLY, 0644)); sleep(20); return 0; }", to: program)
            try compile(Self.sandboxes, to: library, ["-dynamiclib"])
        }
        let pid = try Native.spawn(program, args: [], env: ["DYLD_INSERT_LIBRARIES": library, "RAN": "\(root)/ran"].merging(env) { $1 }, log: "\(root)/log")
        addTeardownBlock { kill(pid, SIGKILL) }
        Thread.sleep(forTimeInterval: moment)
        return pid
    }

    func testTheKernelTellsAnIsolatedHostFromAnyOther() throws {
        XCTAssertEqual(Protection.state(getpid()), .open)
        XCTAssertEqual(Protection.state(999_999), .ended)
        let isolated = try start(["PROFILE": ours])
        XCTAssertEqual(Protection.state(isolated), .open, "before its library ran")
        try Protection.confirm(isolated, of: "isolated") { false }
        XCTAssertEqual(Protection.state(isolated), .isolated)
        // Another sandbox isn't enough, and neither is half of ours.
        for other in ["(version 1)(allow default)(deny file-write* (subpath \"/Volumes\"))",
                      "(version 1)(allow default)(deny file-write* (subpath \"\(Paths.home)\"))"] {
            XCTAssertEqual(Protection.state(try start(["PROFILE": other], after: 0.5)), .open)
        }
    }

    func testAHostWithoutItsSandboxIsStopped() throws {
        let late = try start([:])
        XCTAssertThrowsError(try Protection.confirm(late, of: "late", timeout: 1) { false }) { XCTAssertTrue("\($0)".contains("without its sandbox"), "\($0)") }
        // At once when it already answers, whatever the timeout.
        let answering = try start([:]), t = Date()
        XCTAssertThrowsError(try Protection.confirm(answering, of: "answering") { true })
        XCTAssertLessThan(Date().timeIntervalSince(t), 2)
        let slot = try makeSlot(1)
        let found = try startProgram(at: "\(slot.dir)/Native/App.app/App").processIdentifier
        XCTAssertThrowsError(try Protection.require(found, of: slot))
        Thread.sleep(forTimeInterval: 0.3)
        for pid in [late, answering, found] { XCTAssertEqual(Protection.state(pid), .ended) }
    }

    /// The runner and the host name the process, from inside the sandbox. They could name any program of the user.
    func testAProcessThatIsNotTheSlotsAppIsNeitherUsedNorKilled() throws {
        let slot = try makeSlot(1), other = try makeSlot(2)
        let outside = try startProgram(at: "\(root)/elsewhere"), neighbor = try startProgram(at: "\(other.dir)/Native/App.app/App")
        let beside = try startProgram(at: "\(slot.dir)/home/App")
        for p in [outside, neighbor, beside] {
            XCTAssertThrowsError(try Protection.require(p.processIdentifier, of: slot)) { XCTAssertTrue("\($0)".contains("isn't the app"), "\($0)") }
        }
        // Isolated, but not this slot's.
        let isolated = try start(["PROFILE": ours], after: 0.5)
        XCTAssertEqual(Protection.state(isolated), .isolated)
        XCTAssertThrowsError(try Protection.require(isolated, of: slot))
        XCTAssertFalse(Protection.holds(isolated, of: slot))
        // The same through the desk that the test runner asks.
        let desk = try LaunchGuard.Desk(dir: "\(root)/desk", slot: slot)
        defer { desk.close() }
        try "\(outside.processIdentifier)".write(toFile: "\(desk.dir)/1.ask", atomically: true, encoding: .utf8)
        for _ in 0..<100 where !exists("\(desk.dir)/1.answer") { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(try String(contentsOfFile: "\(desk.dir)/1.answer", encoding: .utf8).contains("isn't the app"))
        Thread.sleep(forTimeInterval: 0.3)
        for pid in [outside, neighbor, beside].map(\.processIdentifier) + [isolated] { XCTAssertNotEqual(Protection.state(pid), .ended) }

        for bad in [-1, 0, Int(Int32.max) + 1, Int.min] { XCTAssertEqual(Protection.pid(in: ["pid": bad]), 0) }
        XCTAssertEqual(Protection.pid(in: ["pid": 7]), 7)
    }

    /// What the variable that is always set relies on.
    func testMacOSEndsAProcessWhoseInsertedLibraryIsMissingOrBroken() throws {
        try "not a library".write(toFile: "\(root)/broken.dylib", atomically: true, encoding: .utf8)
        for library in ["missing", "broken"] {
            let pid = try start(["DYLD_INSERT_LIBRARIES": "\(root)/\(library).dylib"], after: 1)
            XCTAssertEqual(Protection.state(pid), .ended, library)
            XCTAssertFalse(exists("\(root)/ran"), "the app's code ran with the \(library) library")
        }
    }

    private func preparedSlot(kind: String?) throws -> SlotRecord {
        let worktree = "\(root)/project"
        try mkdirp(worktree)
        try #"{"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "Kit", "sourceDirs": ["Src"], "device": "iphone"}"#
            .write(toFile: "\(worktree)/.simless.json", atomically: true, encoding: .utf8)
        return try makeSlot(1, kind: kind, worktree: worktree)
    }

    func testEveryHostIsToldToLoadTheRuntimeEvenWhenItIsMissing() throws {
        for kind in [nil, "test", "ui1"] {
            let slot = try preparedSlot(kind: kind)
            XCTAssertFalse(exists(RuntimeHost.runtime(slot)))
            XCTAssertEqual(try RuntimeHost.baseEnvironment(slot)["DYLD_INSERT_LIBRARIES"], RuntimeHost.runtime(slot))
        }
    }

    /// A start in the same slot never meets a missing or half-written runtime while it is replaced.
    func testTheRuntimeIsReplacedInOneStep() throws {
        let slot = try makeSlot(1), size = 3_000_000
        let sources = ["a", "b"].map { "\(root)/\($0).dylib" }
        for s in sources { try Data(repeating: 1, count: size).write(to: URL(fileURLWithPath: s)) }
        try RuntimeHost.placeRuntime(slot, dylib: sources[0])
        let done = Locked(false)
        Thread.detachNewThread { for i in 0..<300 { try? RuntimeHost.placeRuntime(slot, dylib: sources[i % 2]) }; done.mutate { $0 = true } }
        while !done.value {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: RuntimeHost.runtime(slot))[.size] as? Int, size)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: slot.dir).sorted(), ["SimlessRuntime.dylib", "home"])
    }
}
