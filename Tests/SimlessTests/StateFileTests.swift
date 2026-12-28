// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// A state file that can't be read stops simless with nothing deleted.
final class StateFileTests: MadeUpCacheTestCase {
    private func collect() throws { _ = try withLock("state") { try Cleanup.collectSlots() } }

    func testADamagedStateStopsAndDeletesNothing() throws {
        let slot = try makeSlot(1)
        try saveState([slot])
        let good = try Data(contentsOf: URL(fileURLWithPath: Paths.statePath))
        for bad in [good.prefix(good.count / 2), Data(), Data("{}".utf8), Data("null".utf8)] {
            try bad.write(to: URL(fileURLWithPath: Paths.statePath))
            XCTAssertThrowsError(try collect()) { XCTAssertTrue("\($0)".contains("damaged"), "\($0)") }
            XCTAssertThrowsError(try GlobalState.slot(bundleBase: "com.example.other", worktree: root))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: Paths.statePath)), Data(bad), "the damaged file was written over")
            XCTAssertTrue(exists("\(slot.dir)/home/file"))
        }
    }

    func testAnUnreadableStateStopsAndDeletesNothing() throws {
        let slot = try makeSlot(1)
        try saveState([slot])
        chmod(Paths.statePath, 0)
        XCTAssertThrowsError(try collect()) { XCTAssertTrue("\($0)".contains("can't read"), "\($0)") }
        XCTAssertTrue(exists("\(slot.dir)/home/file"))
    }

    func testAMissingStateIsEmptyOnlyWithoutSlots() throws {
        XCTAssertEqual(try GlobalState.load().slots.count, 0)
        try FileManager.default.removeItem(atPath: Paths.slots)
        XCTAssertEqual(try GlobalState.load().slots.count, 0)
        let slot = try makeSlot(1)
        XCTAssertThrowsError(try collect()) { XCTAssertTrue("\($0)".contains("is missing, but"), "\($0)") }
        XCTAssertTrue(exists("\(slot.dir)/home/file"))
    }

    /// Readers see the old state or the new one, however often it is written.
    func testReadersNeverSeeAHalfWrittenState() throws {
        let slots = try (1...40).map { try makeSlot($0) }
        try saveState(slots)
        let done = Locked(false)
        Thread.detachNewThread { for _ in 0..<300 { try? GlobalState(slots: slots).save() }; done.mutate { $0 = true } }
        while !done.value { XCTAssertEqual(try GlobalState.load().slots.count, 40) }
    }
}
