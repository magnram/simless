// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// Links that a sandboxed host or test runner leaves for simless to follow. The
/// "user's files" here are made up.
final class SharedFolderTests: MadeUpCacheTestCase {
    private let secret = "a made-up secret"
    private var file: String { "\(root)/private/file" }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try mkdirp("\(root)/private")
        try secret.write(toFile: file, atomically: true, encoding: .utf8)
    }

    private func link(_ path: String, to target: String) throws { try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target) }
    private func names(_ dir: String) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir).sorted() }
    private func text(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }

    func testNothingIsReadOrWrittenThroughALink() throws {
        let dir = "\(root)/shared"
        try mkdirp("\(dir)/real")
        try link("\(dir)/link", to: file)
        try link("\(dir)/out", to: "\(root)/private")
        let folder = try SharedFolder(root, "shared")
        XCTAssertNil(folder.read("link", limit: 100))
        mkfifo("\(dir)/pipe", 0o600)
        XCTAssertNil(folder.read("pipe", limit: 100), "and it doesn't wait for a pipe")
        try "long".write(toFile: "\(dir)/long", atomically: true, encoding: .utf8)
        XCTAssertNil(folder.read("long", limit: 3))
        XCTAssertEqual(folder.read("long", limit: 4), "long")
        try folder.write("link", Data("new".utf8))
        XCTAssertEqual(try text("\(dir)/link"), "new")
        try folder.place("\(dir)/long", as: "link")
        XCTAssertEqual(try text("\(dir)/link"), "long")
        XCTAssertEqual(try text(file), secret)
        for sub in ["shared/out", "shared/../private", "/shared", "shared/none"] { XCTAssertThrowsError(try SharedFolder(root, sub), sub) }
        XCTAssertEqual(Set(folder.names()), ["link", "long", "out", "pipe", "real"])
        // The folder stays the one it was when a link takes its place.
        try FileManager.default.moveItem(atPath: dir, toPath: "\(root)/moved")
        try link(dir, to: "\(root)/private")
        try folder.write("after", Data())
        XCTAssertEqual(try names("\(root)/private"), ["file"])
    }

    /// It would have come back in the answer, which the runner reads.
    func testTheDeskReadsNoFileForTheRunner() throws {
        let slot = try makeSlot(1), desk = try LaunchGuard.Desk(dir: "\(root)/logs/launch1", slot: slot)
        defer { desk.close() }
        try link("\(desk.dir)/1.answer", to: file)
        try link("\(desk.dir)/1.ask", to: file)
        for _ in 0..<100 where (try? FileManager.default.destinationOfSymbolicLink(atPath: "\(desk.dir)/1.answer")) != nil { Thread.sleep(forTimeInterval: 0.05) }
        let answer = try text("\(desk.dir)/1.answer")
        XCTAssertFalse(answer.isEmpty)
        XCTAssertFalse(answer.contains(secret), answer)
        XCTAssertEqual(try text(file), secret)
    }

    func testTheRunnerCanWriteItsDeskButNotTheLogs() throws {
        let slot = try makeSlot(1), artifacts = "\(root)/artifacts", logs = UITestEngine.Worker.logs(artifacts), desk = "\(logs)/launch1"
        try mkdirp(artifacts); try mkdirp(desk)
        let env = ["SIMLESS_HOST_ENV_SIMLESS_ISOLATE_SLOT": slot.dir, "SIMLESS_HOST_ENV_SIMLESS_ISOLATE_USER_HOME": Paths.home]
        let profile = UITestEngine.Worker.runnerProfile(env, artifacts: artifacts, desk: desk)
        func canLink(_ path: String) throws -> Bool { try Shell.run(["/usr/bin/sandbox-exec", "-p", profile, "/bin/ln", "-s", file, path], useXcode: false).code == 0 }
        XCTAssertTrue(try canLink("\(artifacts)/x"))
        XCTAssertTrue(try canLink("\(desk)/x"))
        XCTAssertFalse(try canLink("\(logs)/runner1.log"))
    }

    func testAHostsFolderIsUsedOnlyInsideItsHome() throws {
        let slot = try makeSlot(1), home = Native.home(slot)
        try Native.makeHome(slot)
        XCTAssertNotNil(Patch.hostFolder("\(home)/tmp/", slot: slot))
        for bad in ["\(home)/../../../private", "\(root)/private", "\(home)-x/tmp", "\(home)/none"] { XCTAssertNil(Patch.hostFolder(bad, slot: slot), bad) }
        try FileManager.default.removeItem(atPath: "\(home)/tmp")
        try link("\(home)/tmp", to: "\(root)/private")
        XCTAssertNil(Patch.hostFolder("\(home)/tmp", slot: slot))
        // Preparing the slot again takes such links away, and makes nothing where they lead.
        try FileManager.default.removeItem(atPath: "\(home)/Library")
        try link("\(home)/Library", to: "\(root)/private")
        try Native.makeHome(slot)
        XCTAssertNotNil(Patch.hostFolder("\(home)/tmp", slot: slot))
        XCTAssertEqual(try names("\(root)/private"), ["file"])
    }

    func testALinkInPlaceOfTheHostsSocketIsRefused() throws {
        // A socket's path has to be short.
        Paths.cache = "/private/tmp/simless-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: Paths.cache) }
        let slot = try makeSlot(1, kind: "test")
        try mkdirp(Native.appDir(slot))
        FileManager.default.createFile(atPath: "\(Native.appDir(slot))/.prepared", contents: nil)
        let path = try XCTUnwrap(Native.runtimeSocket(slot))
        try link(path, to: file)
        XCTAssertThrowsError(try slot.runtimeClient(timeout: 1)) { XCTAssertTrue("\($0)".contains("has no socket"), "\($0)") }
    }
}
