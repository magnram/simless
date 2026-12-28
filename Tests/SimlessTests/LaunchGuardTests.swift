// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// Refusing to start an app whose LaunchServices record is wrong (LaunchGuard.swift).
/// The app here is a dummy for macOS that nothing starts.
final class LaunchGuardTests: XCTestCase {
    private var dir = "", id = ""

    override func setUpWithError() throws {
        // In the home folder: macOS keeps no records of apps in some temporary folders.
        id = "com.example.simless-guard-" + UUID().uuidString.lowercased()
        dir = "\(Paths.home)/Library/Caches/\(id)"
    }

    override func tearDown() {
        for path in [app("slot"), app("other"), "/slot/Native/Dummy.app"] where exists(path) || path.hasPrefix("/slot/") { _ = try? Shell.run([Cleanup.lsregister, "-u", path], useXcode: false) }
        try? FileManager.default.removeItem(atPath: dir)
    }

    private var inSandbox: String { """
        (version 1)
        (allow default)
        (deny file-read* (subpath "\(Paths.home)"))
        (allow file-read* (literal "\(Paths.home)") (subpath "\(dir)/slot"))
        """ }

    /// As an isolated host sees the disk: its slot, and nothing above it.
    private func registerInSandbox() throws {
        _ = try Shell.run(["/usr/bin/sandbox-exec", "-p", inSandbox, Cleanup.lsregister, "-f", app("slot")], useXcode: false)
    }

    /// A record without a location hides behind a good one: no lookup returns it, only the database shows it.
    func testABadRecordBesideAGoodOneIsFoundAndRemoved() throws {
        try makeApp("slot")
        try registerInSandbox()
        // A new install, as `simless up` makes one: registering it leaves the old record.
        try FileManager.default.removeItem(atPath: "\(dir)/slot")
        try makeApp("slot")
        LaunchGuard.register(app("slot"))
        XCTAssertEqual(LaunchGuard.registered(id), [app("slot")])
        XCTAssertEqual(Set(try LaunchGuard.Records.paths(of: id)), ["/slot/Native/Dummy.app", app("slot")], "no bad record, so this test proves nothing")

        try LaunchGuard.checkRecord(app: app("slot"), id: id, register: { _ in })
        XCTAssertEqual(try LaunchGuard.Records.paths(of: id), [app("slot")])
    }

    func testOnlyTheSlotsOwnRecordIsEverRemoved() {
        XCTAssertEqual(LaunchGuard.cutPath("/a/b/slots/x.simless1/Native/App.app"), "/x.simless1/Native/App.app")
        for other in ["/Applications/App.app", "/a/b/x/Debug-iphoneos/App.app", "/a/b/x/Native/App.txt"] { XCTAssertNil(LaunchGuard.cutPath(other)) }
    }

    private func app(_ slot: String) -> String { "\(dir)/\(slot)/Native/Dummy.app" }

    private func makeApp(_ slot: String) throws {
        try mkdirp("\(app(slot))/Contents/MacOS")
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: "\(app(slot))/Contents/MacOS/Dummy")
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Dummy", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: "\(app(slot))/Contents/Info.plist"))
    }

    func testARecordMadeInTheHostsSandboxIsRefusedAndRepaired() throws {
        try makeApp("slot")
        try registerInSandbox()
        let dump = try Shell.run([Cleanup.lsregister, "-dump"], useXcode: false).out
        XCTAssertTrue(dump.contains(" /slot/Native/Dummy.app ("), "macOS made a good record, so this test proves nothing")

        XCTAssertThrowsError(try LaunchGuard.checkRecord(app: app("slot"), id: id, register: { _ in })) {
            XCTAssertTrue("\($0)".contains("no usable record"), "\($0)")
        }
        XCTAssertNoThrow(try LaunchGuard.checkRecord(app: app("slot"), id: id))
        XCTAssertEqual(LaunchGuard.registered(id), [app("slot")])
    }

    func testASecondAppWithTheSameIDIsRefused() throws {
        try makeApp("slot")
        try makeApp("other")
        LaunchGuard.register(app("other"))
        XCTAssertThrowsError(try LaunchGuard.checkRecord(app: app("slot"), id: id)) {
            XCTAssertTrue("\($0)".contains(app("other")), "\($0)")
        }
    }

    func testTheNewestCrashOfTheServiceIsFound() throws {
        try mkdirp(dir)
        XCTAssertNil(LaunchGuard.newestCrash(in: dir))
        for (name, age) in [("UIKitSystem-1.ips", 300.0), ("UIKitSystem-2.ips", 10), ("App-3.ips", 1), ("UIKitSystem-4.txt", 1)] {
            FileManager.default.createFile(atPath: "\(dir)/\(name)", contents: nil, attributes: [.creationDate: Date().addingTimeInterval(-age)])
        }
        XCTAssertEqual(LaunchGuard.newestCrash(in: dir)?.path, "\(dir)/UIKitSystem-2.ips")
    }
}
