// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// Nothing turns the hosts' isolation off: whatever asks for that, or can't be read, stops simless.
final class IsolationRequiredTests: MadeUpCacheTestCase {
    private func project(_ extra: String = "") throws -> String {
        let dir = "\(root)/project\(UUID().uuidString.prefix(8))"
        try mkdirp(dir)
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "Src/Simless", "sourceDirs": ["Src"], "device": "iphone"\(extra)}
            """.write(toFile: "\(dir)/.simless.json", atomically: true, encoding: .utf8)
        return dir
    }

    func testOnlyIsolatedNativeHostsAreAllowed() throws {
        let config = try Workspace.load(at: project()).config
        for allowed in [[:], ["SIMLESS_ISOLATE": "1"], ["SIMLESS_MODE": "native"]] { XCTAssertNoThrow(try Native.requireIsolation(config, environment: allowed)) }
        for refused in [["SIMLESS_ISOLATE": "0"], ["SIMLESS_ISOLATE": "true"], ["SIMLESS_ISOLATE": ""], ["SIMLESS_MODE": "dfi"], ["SIMLESS_MODE": ""]] {
            XCTAssertThrowsError(try Native.requireIsolation(config, environment: refused), "\(refused)")
        }
    }

    func testAProjectThatTurnsIsolationOffIsRefused() throws {
        for refused in [#", "isolate": false"#, #", "mode": "dfi""#, #", "isolate": true, "mode": "dfi""#, #", "mode": "other""#] {
            XCTAssertThrowsError(try Workspace.load(at: project(refused)), refused)
        }
        for allowed in ["", #", "isolate": true"#, #", "mode": "native""#] { XCTAssertNoThrow(try Workspace.load(at: project(allowed)), allowed) }
    }

    /// Every host's environment asks for the sandbox, also when the project says nothing about it.
    func testEveryKindOfHostIsIsolated() throws {
        let worktree = try project()
        for kind in [nil, "test", "test2", "ui1"] {
            let slot = try makeSlot(1, kind: kind, worktree: worktree), env = try RuntimeHost.baseEnvironment(slot)
            XCTAssertEqual(env["SIMLESS_ISOLATE_SLOT"], slot.dir)
            XCTAssertEqual(env["SIMLESS_ISOLATE_USER_HOME"], Paths.home)
            XCTAssertEqual(env["SIMLESS_NATIVE"], "1")
        }
    }

    func testAnUnreadableProjectFileStopsTheStart() throws {
        let worktree = try project()
        let slot = try makeSlot(1, kind: "test", worktree: worktree)
        for break_ in ["{\"project\": ", ""] {
            try break_.write(toFile: "\(worktree)/.simless.json", atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try RuntimeHost.baseEnvironment(slot)) { XCTAssertTrue("\($0)".contains("not starting"), "\($0)") }
        }
        try FileManager.default.removeItem(atPath: "\(worktree)/.simless.json")
        XCTAssertThrowsError(try RuntimeHost.baseEnvironment(slot))
    }

    /// Without the native mode's marker a slot was started with `open`, and that had no isolation.
    func testASlotThatIsNotPreparedStartsNothing() throws {
        let slot = try makeSlot(1, kind: "test", worktree: try project())
        for start in [{ try RuntimeHost.launch(slot, env: [:]) }, { _ = try Slots.launch(slot) }] {
            XCTAssertThrowsError(try start()) { XCTAssertTrue("\($0)".contains("isn't prepared"), "\($0)") }
        }
    }
}
