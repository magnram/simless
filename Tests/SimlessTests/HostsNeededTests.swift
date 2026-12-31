// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// How many test hosts a run gets ready.
final class HostsNeededTests: MadeUpCacheTestCase {
    func testARunOfAFewClassesUsesOneHostAndAWholeTargetAllOfThem() throws {
        let folder = try makeSlot(1).worktree
        try mkdirp("\(folder)/AppTests")
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "AppTests", "kitDir": "Src/Simless", "sourceDirs": ["Src"], "packages": [], "device": "iphone"}
            """.write(toFile: "\(folder)/.simless.json", atomically: true, encoding: .utf8)
        var ws = try Workspace.load(at: folder)
        try mkdirp(ws.work)
        ws = Workspace(root: ws.root, config: { var c = ws.config; c.tests = .init(hosts: 4); return c }())
        try (1...12).map { "final class T\($0): XCTestCase {\n}\n" }.joined()
            .write(toFile: "\(folder)/AppTests/T.swift", atomically: true, encoding: .utf8)
        XCTAssertEqual(TestEngine.hostsNeeded(Args(["AppTests/T1", "AppTests/T2"]), ws: ws), 1)
        XCTAssertEqual(TestEngine.hostsNeeded(Args(["AppTests"]), ws: ws), 4)
        XCTAssertEqual(TestEngine.hostsNeeded(Args([]), ws: ws), 4)
    }
}
