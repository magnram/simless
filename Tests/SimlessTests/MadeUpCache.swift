// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// A test that works in a made-up simless cache, never the real one. XCTest runs
/// its tests one at a time, so nothing else sees the changed folder.
class MadeUpCacheTestCase: XCTestCase {
    private var real = ""
    var root = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        real = Paths.cache
        root = "\(URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path)/simless-cache-\(UUID().uuidString.prefix(8))"
        Paths.cache = "\(root)/cache"
        try mkdirp(Paths.slots)
        XCTAssertNotEqual(real, Paths.cache)
    }

    override func tearDown() {
        SlotLock.forget()
        Paths.cache = real
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    /// A slot of a worktree in the made-up cache, with its folder.
    func makeSlot(_ n: Int, kind: String? = nil, worktree: String? = nil) throws -> SlotRecord {
        var slot = SlotRecord(bundleBase: "com.example.madeup", n: n, worktree: worktree ?? "\(root)/worktree\(n)", port: 0)
        slot.kind = kind
        try mkdirp("\(slot.dir)/home")
        try "data".write(toFile: "\(slot.dir)/home/file", atomically: true, encoding: .utf8)
        return slot
    }

    func saveState(_ slots: [SlotRecord]) throws { try GlobalState(slots: slots).save() }

    /// The worktree is gone for longer than the grace period.
    func markGone(_ slot: SlotRecord) throws {
        let marker = "\(Paths.workDir(forWorktree: slot.worktree))/missing-since"
        try mkdirp((marker as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: marker, contents: nil, attributes: [.modificationDate: Date().addingTimeInterval(-7200)])
    }

    /// A small command-line program at `path` that sleeps, started. Not an app: it never meets macOS's app services.
    func startProgram(at path: String, seconds: Int = 60) throws -> Process {
        try compile("#include <unistd.h>\nint main(void) { sleep(\(seconds)); return 0; }", to: path)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        try p.run()
        addTeardownBlock { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        return p
    }

    func compile(_ source: String, to path: String, _ extra: [String] = []) throws {
        try mkdirp((path as NSString).deletingLastPathComponent)
        let c = "\(root)/\(UUID().uuidString).c"
        try source.write(toFile: c, atomically: true, encoding: .utf8)
        try Shell.check(["xcrun", "clang", c, "-o", path] + extra)
    }
}
