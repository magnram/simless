// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// From the check of an app's record until its host is up, nobody else touches the app
/// (LaunchGuard.swift, SlotLock.swift). The "hosts" are small command-line programs.
final class StartLockTests: MadeUpCacheTestCase {
    private func isFree(_ slot: SlotRecord) -> Bool { (try? SlotLock.changing(slot.slotID, timeout: 0))?.unlock() != nil }

    func testNobodyUnregistersTheAppUntilTheHostIsUp() throws {
        let slot = try makeSlot(1), host = try startProgram(at: "\(slot.dir)/Native/App.app/App")
        let up = Locked(false)
        try LaunchGuard.hold(slot.slotID)
        XCTAssertFalse(isFree(slot))
        try LaunchGuard.started(slot, pid: host.processIdentifier) { up.value }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(isFree(slot), "it hasn't answered")
        up.mutate { $0 = true }
        // The command stays until then too, and not much longer.
        let t = now()
        LaunchGuard.linger()
        XCTAssertGreaterThan(now() - t, LaunchGuard.settling - 0.5)
        XCTAssertLessThan(now() - t, LaunchGuard.settling + 2)
        XCTAssertTrue(isFree(slot))
    }

    func testAnEndedHostOrTheLimitLetsGo() throws {
        let ended = try makeSlot(1), stuck = try makeSlot(2)
        let host = try startProgram(at: "\(ended.dir)/Native/App.app/App"), other = try startProgram(at: "\(stuck.dir)/Native/App.app/App")
        try LaunchGuard.started(ended, pid: host.processIdentifier) { false }
        try LaunchGuard.started(stuck, pid: other.processIdentifier, limit: 1) { false }
        kill(host.processIdentifier, SIGKILL)
        host.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(isFree(ended))
        XCTAssertFalse(isFree(stuck))
        let t = now()
        LaunchGuard.linger()
        XCTAssertLessThan(now() - t, 1.5, "a host that never answers doesn't keep the command for longer than its limit")
        XCTAssertTrue(isFree(stuck))
        other.waitUntilExit()
        XCTAssertEqual(other.terminationReason, .uncaughtSignal, "nobody would watch it any more")
    }

    /// A host that is late but up when the command ends stays.
    func testAHostThatAnswersAfterTheLimitStays() throws {
        let slot = try makeSlot(1), host = try startProgram(at: "\(slot.dir)/Native/App.app/App"), up = Locked(false)
        try LaunchGuard.started(slot, pid: host.processIdentifier, limit: 0.3) { up.value }
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(isFree(slot))
        up.mutate { $0 = true }
        LaunchGuard.linger()
        XCTAssertTrue(host.isRunning)
    }

    /// A second start by the same command keeps the lock, and the first one's end doesn't let it go.
    func testAStartAgainKeepsTheLock() throws {
        let slot = try makeSlot(1), program = "\(slot.dir)/Native/App.app/App", first = try startProgram(at: program), second = Process()
        try LaunchGuard.hold(slot.slotID)
        try LaunchGuard.started(slot, pid: first.processIdentifier) { false }
        try LaunchGuard.hold(slot.slotID)
        kill(first.processIdentifier, SIGKILL)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertFalse(isFree(slot))
        second.executableURL = URL(fileURLWithPath: program)
        try second.run()
        try LaunchGuard.started(slot, pid: second.processIdentifier) { false }
        XCTAssertFalse(isFree(slot))
        kill(second.processIdentifier, SIGKILL)
        second.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(isFree(slot))
    }

    /// Cleaning up waits for the start instead of taking the record away under it.
    func testRemovingASlotWaitsForItsStart() throws {
        let slot = try makeSlot(1)
        try LaunchGuard.hold(slot.slotID)
        let removed = Locked(false)
        Thread.detachNewThread { try? Cleanup.removeSlot(slot); removed.mutate { $0 = true } }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(removed.value)
        XCTAssertTrue(exists("\(slot.dir)/home/file"))
        LaunchGuard.letGo(slot.slotID)
        for _ in 0..<50 where !removed.value { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertFalse(exists(slot.dir))
    }

    func testAFailedCheckLetsGo() throws {
        let slot = try makeSlot(1)
        XCTAssertThrowsError(try LaunchGuard.check(slot))
        XCTAssertTrue(isFree(slot))
    }
}
