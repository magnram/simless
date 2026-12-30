// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// Cleaning up removes no slot in use.
final class CleanupSafetyTests: MadeUpCacheTestCase {
    private func collect() throws { _ = try withLock("state") { try Cleanup.collectSlots() } }

    func testAGoneWorktreesSlotGoesWhenNothingUsesIt() throws {
        let gone = try makeSlot(1), orphan = try makeSlot(2)
        try saveState([gone])
        try markGone(gone)
        try collect()
        XCTAssertFalse(exists(gone.dir))
        XCTAssertFalse(exists(orphan.dir))
        XCTAssertEqual(try GlobalState.load().slots.count, 0)
    }

    func testASlotWithALiveProcessStays() throws {
        let gone = try makeSlot(1), sibling = try makeSlot(1, kind: "test"), orphan = try makeSlot(2)
        try saveState([gone, sibling])
        try markGone(gone)
        let host = try startProgram(at: "\(sibling.dir)/Native/Dummy.app/Dummy"), other = try startProgram(at: "\(orphan.dir)/Native/Dummy.app/Dummy")
        try collect()
        XCTAssertTrue(host.isRunning && other.isRunning, "the cleanup stopped a host in use")
        for slot in [gone, sibling, orphan] { XCTAssertTrue(exists("\(slot.dir)/home/file"), slot.slotID) }
        XCTAssertTrue(exists(Paths.workDir(forWorktree: gone.worktree)))
        XCTAssertEqual(try GlobalState.load().slots.count, 2)
    }

    /// Between two launches a test run has no process in its slot, but it holds the lock.
    func testASlotThatACommandUsesStays() throws {
        let gone = try makeSlot(1), orphan = try makeSlot(2)
        try saveState([gone])
        try markGone(gone)
        try SlotLock.use(gone.slotID)
        try SlotLock.use(orphan.slotID)
        try collect()
        XCTAssertTrue(exists("\(gone.dir)/home/file"))
        XCTAssertTrue(exists("\(orphan.dir)/home/file"))
        XCTAssertFalse(try Cleanup.removeUnused(gone))
        SlotLock.forget()
        try collect()
        XCTAssertFalse(exists(gone.dir))
        XCTAssertFalse(exists(orphan.dir))
    }

    /// An older simless takes no lock, but its test run leaves a marker.
    /// Another worktree may be copying from the build, and a build without its slot would pass for current.
    func testASlotStaysWithABuildInUse() throws {
        let gone = try makeSlot(1)
        try saveState([gone])
        try markGone(gone)
        let work = Paths.workDir(forWorktree: gone.worktree)
        let lock = try XCTUnwrap(Cleanup.holdBuilds(work))
        try collect()
        XCTAssertTrue(exists(gone.dir))
        XCTAssertTrue(exists(work))
        XCTAssertEqual(try GlobalState.load().slots.map(\.slotID), [gone.slotID])
        lock.unlock()
        try collect()
        XCTAssertFalse(exists(gone.dir))
        XCTAssertFalse(exists(work))
    }

    func testASlotOfARunningTestStays() throws {
        let gone = try makeSlot(1)
        try saveState([gone])
        try markGone(gone)
        let run = Budget.Run(pid: getpid(), kind: "ui", worktree: gone.worktree, started: 0, hosts: 1)
        try JSONEncoder().encode(run).write(to: URL(fileURLWithPath: "\(Paths.workDir(forWorktree: gone.worktree))/run.json"))
        try collect()
        XCTAssertTrue(exists("\(gone.dir)/home/file"))
        XCTAssertThrowsError(try Cleanup.clean(all: true)) { XCTAssertTrue("\($0)".contains("deleted nothing"), "\($0)") }
        XCTAssertTrue(exists("\(gone.dir)/home/file"))
    }

    /// A slot isn't removed or unregistered between another command's check of its app and the start.
    func testRemovingWaitsForAStart() throws {
        let slot = try makeSlot(1)
        let start = try SlotLock.changing(slot.slotID)
        let removed = Locked(false)
        let cache = Paths.cache
        Thread.detachNewThread { _ = try? Cleanup.removeUnused(slot); removed.mutate { $0 = true } }
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(removed.value)
        XCTAssertTrue(exists("\(slot.dir)/home/file"))
        XCTAssertThrowsError(try SlotLock.changing(slot.slotID, timeout: 0.1))
        start.unlock()
        let deadline = Date().addingTimeInterval(20)
        while !removed.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(cache, Paths.cache)
        XCTAssertFalse(exists(slot.dir))
    }
}
