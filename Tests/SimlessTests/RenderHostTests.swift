// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// A build for unit tests leaves the render host out. No command may then show a screen of an earlier build.
final class RenderHostTests: MadeUpCacheTestCase {
    private var ws: Workspace!
    private var slot: SlotRecord!
    private var file: String { "\(ws.root)/Src/Screen.swift" }

    override func setUpWithError() throws {
        try super.setUpWithError()
        slot = try makeSlot(1)
        try mkdirp("\(slot.worktree)/Src")
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "Src/Simless", "sourceDirs": ["Src"], "device": "iphone"}
            """.write(toFile: "\(slot.worktree)/.simless.json", atomically: true, encoding: .utf8)
        ws = try Workspace.load(at: slot.worktree)
        try mkdirp(ws.work)
        let settings = Workspace.Settings(moduleName: "App", deploymentTarget: "17.0", swiftVersion: "5", upcomingFeatures: [], conditions: [],
                                          bundleID: slot.bundleBase, team: "", wrapperName: "App.app")
        try JSONEncoder().encode(settings).write(to: URL(fileURLWithPath: ws.settingsPath))
        slot.builtAt = 1
        slot.builtWithKit = false
        try mkdirp("\(slot.dir)/Native/App.app")
        FileManager.default.createFile(atPath: "\(slot.dir)/Native/.prepared", contents: nil)
        try saveState([slot])
    }

    func testNothingStartsFromTheOldAppAfterABuildForUnitTests() throws {
        XCTAssertNoThrow(try Native.requirePrepared(slot))
        XCTAssertFalse(RenderHost.isPending(slot))
        try RenderHost.postpone(slot)
        XCTAssertTrue(RenderHost.isPending(slot))
        XCTAssertThrowsError(try Native.requirePrepared(slot))
        XCTAssertThrowsError(try Slots.launch(slot)) { XCTAssertTrue("\($0)".contains("isn't prepared"), "\($0)") }
        XCTAssertTrue(exists("\(slot.dir)/Native/App.app"), "LaunchServices's record of the app would have no location")
        XCTAssertTrue(exists("\(slot.dir)/home/file"), "the app's data went")
        // Again, as with a second unit test run in a row.
        XCTAssertNoThrow(try RenderHost.postpone(slot))
    }

    func testTheHostOfTheLastBuildIsStopped() throws {
        let host = try startProgram(at: "\(slot.dir)/Native/App.app/App")
        try RenderHost.postpone(slot)
        let deadline = Date().addingTimeInterval(5)
        while host.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertFalse(host.isRunning)
    }

    func testAFirstBuildCanBeForUnitTests() throws {
        let new = SlotRecord(bundleBase: "com.example.madeup", n: 7, worktree: slot.worktree, port: 0)
        try RenderHost.postpone(new)
        XCTAssertTrue(RenderHost.isPending(new))
    }

    func testOnlyTheRenderSlotIsPending() throws {
        let test = try makeSlot(1, kind: "test", worktree: slot.worktree)
        FileManager.default.createFile(atPath: RenderHost.pendingMarker(test), contents: nil)
        XCTAssertFalse(RenderHost.isPending(test))
    }

    /// The products of a build that failed can be part old and part new.
    func testAFailedBuildAfterItShowsNothing() throws {
        try RenderHost.postpone(slot)
        XCTAssertNil(BuildState.load(ws))
        XCTAssertThrowsError(try preparedSlot(ws)) { XCTAssertTrue("\($0)".contains("simless up"), "\($0)") }
        XCTAssertTrue(RenderHost.isPending(slot))
        XCTAssertThrowsError(try Native.requirePrepared(slot))
    }

    /// A new build starts while the host of the last one is being made.
    func testANewBuildWaitsWithItsSourcesUntilTheHostIsMade() throws {
        try "// one".write(toFile: file, atomically: true, encoding: .utf8)
        BuildState.save(ws, try BuildState.begin(ws).inputs)
        try "// two".write(toFile: file, atomically: true, encoding: .utf8)
        let begun = expectation(description: "the new build began")
        try ws.withBuildFolder {
            DispatchQueue.global().async { [ws] in
                do { _ = try BuildState.begin(ws!) } catch { XCTFail("\(error)") }
                begun.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertEqual(ws.snapshotText(of: file), "// one")
            XCTAssertNotNil(BuildState.load(ws))
        }
        wait(for: [begun], timeout: 10)
        XCTAssertEqual(ws.snapshotText(of: file), "// two")
        XCTAssertNil(BuildState.load(ws), "the last build would pass for one of the new sources")
    }

    func testASlotWithTheLastBuildIsUsedAsItIs() throws {
        XCTAssertEqual(try preparedSlot(ws).slotID, slot.slotID)
        XCTAssertEqual(try RenderHost.finish(ws).slotID, slot.slotID)
        XCTAssertNoThrow(try Native.requirePrepared(slot))
    }

    /// The previews are gone after such a build, but they are made with the host: no reason to build the app again.
    func testReloadNeedsNoFullBuildForAPendingHost() throws {
        XCTAssertEqual(fullBuildReason(ws: ws, slot: slot, files: [], currentRuntime: { "now" }), "the fixtures weren't built")
        try RenderHost.postpone(slot)
        XCTAssertNil(fullBuildReason(ws: ws, slot: slot, files: [], currentRuntime: { "now" }))
        let kit = "\(ws.root)/\(ws.config.kitFile)"
        try mkdirp((kit as NSString).deletingLastPathComponent)
        try "// kit\n".write(toFile: kit, atomically: true, encoding: .utf8)
        XCTAssertEqual(fullBuildReason(ws: ws, slot: slot, files: [kit], currentRuntime: { "now" }), "SimlessKit added")
    }

    /// `simless clean`, while another worktree copies from the build.
    func testCleanRemovesNothingWhileTheBuildIsInUse() throws {
        try ws.withBuildFolder {
            XCTAssertThrowsError(try Cleanup.clean(ws))
            XCTAssertTrue(exists(slot.dir))
            XCTAssertEqual(try GlobalState.load().slots.map(\.slotID), [slot.slotID])
        }
        try Cleanup.clean(ws)
        XCTAssertFalse(exists(slot.dir))
        XCTAssertFalse(exists(ws.work))
        XCTAssertEqual(try GlobalState.load().slots.map(\.slotID), [])
    }

    private func fixtures(_ text: String?) throws -> String {
        let path = "\(ws.root)/\(ws.config.fixturesFile)"
        try mkdirp((path as NSString).deletingLastPathComponent)
        if let text { try text.write(toFile: path, atomically: true, encoding: .utf8) } else { try FileManager.default.removeItem(atPath: path) }
        return path
    }

    func testTheFixturesFileIsThatOfTheBuild() throws {
        // Also when it lies outside the source folders.
        for dirs in [["Src"], ["Other"]] {
            ws = Workspace(root: ws.root, config: { var c = ws.config; c.sourceDirs = dirs; return c }())
            let path = try fixtures("// built")
            XCTAssertEqual(try ws.snapshotSources(), ws.currentSourcesID())
            _ = try fixtures(nil)
            XCTAssertEqual(Patch.fixturesFile(ws: ws, kitInBuild: false, asBuilt: true), path)
            XCTAssertNil(Patch.fixturesFile(ws: ws, kitInBuild: false))
            try ws.snapshotSources()
            _ = try fixtures("// new")
            XCTAssertNil(Patch.fixturesFile(ws: ws, kitInBuild: false, asBuilt: true))
            XCTAssertEqual(Patch.fixturesFile(ws: ws, kitInBuild: false), path)
        }
    }

    /// What the previews are compiled from. The compiler itself fails: there is no app here.
    func testLatePreviewsCompileTheFixturesOfTheBuild() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMLESS_SLOW_TESTS"] == "1", "set SIMLESS_SLOW_TESTS=1 to build SimlessRuntime")
        func compiled() throws -> [String] {
            _ = try? Previews.build(ws: ws, slot: slot, settings: ws.settings(), asBuilt: true)
            let dir = Previews.dir(ws), files = try FileManager.default.contentsOfDirectory(atPath: dir)
            XCTAssertTrue(files.contains { $0.hasSuffix("_entry.swift") })
            return try files.filter { $0.hasSuffix("_SimlessFixtures.swift") }.map { try String(contentsOfFile: "\(dir)/\($0)", encoding: .utf8) }
        }
        _ = try fixtures("// built")
        try ws.snapshotSources()
        _ = try fixtures(nil)
        let texts = try compiled()
        XCTAssertFalse(texts.isEmpty)
        XCTAssertTrue(texts.allSatisfy { $0.contains("// built") })
        try ws.snapshotSources()
        _ = try fixtures("// new")
        XCTAssertEqual(try compiled(), [])
    }

    /// Made later, the previews are still those of the app that was built.
    func testPreviewsComeFromTheSourcesAsBuilt() throws {
        let built = "#Preview { Text(\"built\") }\n", gone = "\(ws.root)/Src/Gone.swift", new = "\(ws.root)/Src/New.swift"
        try built.write(toFile: file, atomically: true, encoding: .utf8)
        try built.write(toFile: gone, atomically: true, encoding: .utf8)
        try ws.snapshotSources()
        XCTAssertEqual(Previews.input(ws, asBuilt: true).sources, Previews.input(ws).sources)
        try "#Preview { Text(\"edited\") }\n".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: gone)
        try built.write(toFile: new, atomically: true, encoding: .utf8)
        XCTAssertEqual(Previews.input(ws, asBuilt: true).sources, [file: built, gone: built])
        XCTAssertEqual(Set(Previews.input(ws).sources.keys), [file, new])
    }
}
