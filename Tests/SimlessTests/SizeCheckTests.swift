// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// A test run measures what simless keeps after its results, and seldom. The disk limit still holds.
final class SizeCheckTests: MadeUpCacheTestCase {
    private func workspace(_ name: String, diskLimitGB: Double = 25) throws -> Workspace {
        let dir = "\(root)/\(name)"
        try mkdirp(dir)
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "Src/Simless", "sourceDirs": ["Src"], "device": "iphone", "diskLimitGB": \(diskLimitGB)}
            """.write(toFile: "\(dir)/.simless.json", atomically: true, encoding: .utf8)
        let ws = try Workspace.load(at: dir)
        try mkdirp(ws.work)
        try dir.write(toFile: "\(ws.work)/worktree.txt", atomically: true, encoding: .utf8)
        return ws
    }

    private func age(_ path: String, _ seconds: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: path)
    }

    /// Which checks run after a test run that built this much, in the process it starts for them.
    private func checks(_ ws: Workspace, _ built: Cleanup.TestBuild, cap: ((Workspace) -> Void)? = nil,
                        limit: ((Workspace) throws -> Void)? = nil) -> [String] {
        var ran: [String] = []
        Cleanup.checkSizesAfterTests(ws, built: built) { args in
            XCTAssertEqual(args, [Cleanup.sizeCheckCommand, ws.root] + (built == .first ? ["--first"] : []))
            try Cleanup.checkSizes(ws, afterFirstBuild: args.contains("--first"), cap: { ran.append("cap"); cap?($0) },
                                   limit: { ran.append("limit"); try limit?($0) })
        }
        return ran
    }

    func testATestRunMeasuresAtMostOnceAnHour() throws {
        let ws = try workspace("a")
        XCTAssertEqual(checks(ws, .none), [])
        XCTAssertEqual(checks(ws, .again), ["cap", "limit"])
        Cleanup.checked(Cleanup.totalCheckedMarker)
        Cleanup.checked(Cleanup.cacheCheckedMarker(ws))
        XCTAssertEqual(checks(ws, .again), [])
        XCTAssertEqual(checks(ws, .first), ["limit"], "a new worktree adds gigabytes")
        XCTAssertEqual(checks(try workspace("b"), .again), ["cap"], "its own cache wasn't measured")
        for marker in [Cleanup.totalCheckedMarker, Cleanup.cacheCheckedMarker(ws)] { try age(marker, 3700) }
        XCTAssertEqual(checks(ws, .again), ["cap", "limit"])
        for marker in [Cleanup.totalCheckedMarker, Cleanup.cacheCheckedMarker(ws)] { try age(marker, -3700) }
        XCTAssertEqual(checks(ws, .again), ["cap", "limit"], "a clock that was wrong must not put it off for long")
    }

    func testTheLimitHoldsAfterTheFirstBuildOfANewWorktree() throws {
        let old = try workspace("old"), current = try workspace("current", diskLimitGB: 0.001)
        for ws in [old, current] {
            try Data(count: 2_000_000).write(to: URL(fileURLWithPath: "\(ws.work)/product"))
        }
        FileManager.default.createFile(atPath: "\(old.work)/last-used", contents: nil)
        try age("\(old.work)/last-used", 7200)
        Cleanup.checked(Cleanup.totalCheckedMarker)
        let limit: (Workspace) throws -> Void = { try Cleanup.enforceDiskLimit(keeping: $0) }
        XCTAssertEqual(checks(current, .again, limit: limit), ["cap"])
        XCTAssertTrue(exists(old.work))
        XCTAssertEqual(checks(current, .first, limit: limit), ["cap", "limit"])
        XCTAssertFalse(exists(old.work))
        XCTAssertTrue(exists("\(current.work)/product"))
        XCTAssertFalse(Cleanup.isCheckDue(Cleanup.totalCheckedMarker))
    }

    /// A script can set `last-used` ahead to keep a build it needs for some days. The check itself is no use of the worktree.
    func testABuildWithALaterTimeIsKeptAndTheCheckLeavesTheTimeAlone() throws {
        let kept = try workspace("kept", diskLimitGB: 0.001), current = try workspace("current", diskLimitGB: 0.001)
        XCTAssertEqual(Cleanup.diskLimitGB(current), 0.001)
        for ws in [kept, current] {
            try Data(count: 2_000_000).write(to: URL(fileURLWithPath: "\(ws.work)/product"))
            FileManager.default.createFile(atPath: "\(ws.work)/last-used", contents: nil)
            try age("\(ws.work)/last-used", -3 * 86_400)
        }
        try Cleanup.checkSizes(try Workspace.load(at: current.root), afterFirstBuild: true)
        for ws in [kept, current] {
            XCTAssertTrue(exists("\(ws.work)/product"))
            XCTAssertGreaterThan(mtime("\(ws.work)/last-used"), Date().timeIntervalSinceReferenceDate + 2 * 86_400)
        }
        // Not ahead any more: it goes like the others.
        try age("\(kept.work)/last-used", 7200)
        try Cleanup.checkSizes(try Workspace.load(at: current.root), afterFirstBuild: true)
        XCTAssertFalse(exists(kept.work))
    }

    func testTheRunDoesNotFailWhenTheProcessCannotStart() throws {
        Cleanup.checkSizesAfterTests(try workspace("a"), built: .first) { _ in throw SimlessError("no") }
    }

    func testBuildsInUseAreNotRemoved() throws {
        let ws = try workspace("a", diskLimitGB: 0.001), current = try workspace("current", diskLimitGB: 0.001)
        try Data(count: 2_000_000).write(to: URL(fileURLWithPath: "\(ws.work)/product"))
        FileManager.default.createFile(atPath: "\(ws.work)/last-used", contents: nil)
        try age("\(ws.work)/last-used", 7200)
        let slot = try makeSlot(1, worktree: ws.root)
        try saveState([slot])
        try ws.withBuildFolder {
            XCTAssertFalse(Cleanup.removeBuilds(ws.work))
            try Cleanup.enforceDiskLimit(keeping: current)
            XCTAssertTrue(exists("\(ws.work)/product"))
            XCTAssertTrue(exists(slot.dir), "a build without its slot")
            XCTAssertEqual(try GlobalState.load().slots.map(\.slotID), [slot.slotID])
        }
        try Cleanup.enforceDiskLimit(keeping: current)
        XCTAssertFalse(exists(ws.work))
        XCTAssertFalse(exists(slot.dir))
        XCTAssertEqual(try GlobalState.load().slots.map(\.slotID), [])
    }
}
