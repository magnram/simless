// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// A new worktree starts with the packages of a finished build, or with none.
final class SharedPackagesTests: MadeUpCacheTestCase {
    private func workspace(_ name: String, resolved: String = "v1") throws -> Workspace {
        let dir = "\(root)/\(name)"
        let file = SharedPackages.resolvedPath(root: dir, project: "App.xcodeproj")
        try mkdirp((file as NSString).deletingLastPathComponent)
        try resolved.write(toFile: file, atomically: true, encoding: .utf8)
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "Src/Simless", "sourceDirs": ["Src"], "packages": [], "device": "iphone"}
            """.write(toFile: "\(dir)/.simless.json", atomically: true, encoding: .utf8)
        return try Workspace.load(at: dir)
    }

    /// A worktree with a finished build, `age` seconds old.
    private func built(_ name: String, resolved: String = "v1", age: TimeInterval = 0) throws -> Workspace {
        let ws = try workspace(name, resolved: resolved), packages = SharedPackages.folder(ws.work)
        for sub in ["checkouts/Lib/.git/objects/info", "repositories/Lib"] { try mkdirp("\(packages)/\(sub)") }
        for (file, text) in ["workspace-state.json": "{\"path\": \"\(packages)/checkouts/Lib\", \"other\": \"\(packages.replacingOccurrences(of: "/", with: "\\/"))\\/x\"}",
                             "checkouts/Lib/.git/config": "url = \(packages)/repositories/Lib", "checkouts/Lib/Lib.swift": "// \(name)",
                             "checkouts/Lib/.git/objects/info/alternates": "\(packages)/repositories/Lib/objects"] {
            try text.write(toFile: "\(packages)/\(file)", atomically: true, encoding: .utf8)
        }
        try ws.root.write(toFile: "\(ws.work)/worktree.txt", atomically: true, encoding: .utf8)
        BuildState.save(ws, BuildState.current(ws))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: BuildState.path(ws))
        return ws
    }

    private func clone(_ ws: Workspace, repository: @escaping (String) -> Set<String> = { _ in ["one"] }) -> String? {
        guard SharedPackages.clone(into: ws, repository: repository) else {
            XCTAssertFalse(exists(SharedPackages.folder(ws.work) + ".new"))
            return nil
        }
        return try? String(contentsOfFile: "\(SharedPackages.folder(ws.work))/checkouts/Lib/Lib.swift", encoding: .utf8)
    }

    func testTheNewestFinishedBuildIsCopiedWithItsPathsCorrected() throws {
        let old = try built("old", age: 500), newest = try built("newest", age: 100), ws = try workspace("new")
        XCTAssertEqual(clone(ws), "// newest")
        let packages = SharedPackages.folder(ws.work)
        for file in ["workspace-state.json", "checkouts/Lib/.git/config", "checkouts/Lib/.git/objects/info/alternates"] {
            let text = try String(contentsOfFile: "\(packages)/\(file)", encoding: .utf8).replacingOccurrences(of: "\\/", with: "/")
            XCTAssertTrue(text.contains(packages + "/"), text)
            for other in [old, newest] { XCTAssertFalse(text.contains(other.work), text) }
        }
        // Only a first build gets them.
        XCTAssertNil(clone(ws))
    }

    func testABuildThatIsNotTheSameIsLeftAlone() throws {
        let donor = try built("donor"), ws = try workspace("new")
        XCTAssertNil(clone(ws) { [$0] }, "another repository")
        XCTAssertNil(clone(ws) { _ in [] }, "no repository")
        XCTAssertNil(clone(try workspace("other", resolved: "v2")), "other versions")
        try ws.withBuildFolder { try donor.withBuildFolder { XCTAssertNil(clone(ws), "a build or a cleanup is going on there") } }
        // The worktree has moved on to other versions, but its build hasn't.
        try "v2".write(toFile: SharedPackages.resolvedPath(root: donor.root, project: "App.xcodeproj"), atomically: true, encoding: .utf8)
        XCTAssertNil(clone(try workspace("other", resolved: "v2")))
        try FileManager.default.removeItem(atPath: BuildState.path(donor))
        XCTAssertNil(clone(ws), "a build that didn't finish")
    }

    func testAWorktreeWithoutPackagesGetsNone() throws {
        _ = try built("donor")
        let ws = try workspace("new")
        try FileManager.default.removeItem(atPath: SharedPackages.resolvedPath(root: ws.root, project: "App.xcodeproj"))
        XCTAssertNil(clone(ws))
    }

    func testAFailedCopyLeavesNothing() throws {
        let donor = try built("donor"), ws = try workspace("new")
        let secret = "\(SharedPackages.folder(donor.work))/checkouts/Lib/Lib.swift"
        XCTAssertEqual(chmod(secret, 0), 0)
        XCTAssertNil(clone(ws))
        XCTAssertFalse(exists(SharedPackages.folder(ws.work)))
        XCTAssertEqual(chmod(secret, 0o644), 0)
        XCTAssertNotNil(clone(ws))
    }

    func testWorktreesOfOneRepositoryAreKnownByGit() throws {
        for (dir, args) in [("repo", ["init", "-q", "\(root)/repo"]), ("other", ["init", "-q", "\(root)/other"])] {
            try mkdirp("\(root)/\(dir)")
            try Shell.check(["git"] + args)
        }
        let git = ["git", "-C", "\(root)/repo", "-c", "user.name=a", "-c", "user.email=a@example.com", "-c", "commit.gpgsign=false"]
        try Shell.check(git + ["commit", "-q", "--allow-empty", "--no-verify", "-m", "x"])
        try Shell.check(git + ["worktree", "add", "-q", "\(root)/tree"])
        XCTAssertFalse(SharedPackages.repository("\(root)/repo").isDisjoint(with: SharedPackages.repository("\(root)/tree")))
        XCTAssertTrue(SharedPackages.repository("\(root)/repo").isDisjoint(with: SharedPackages.repository("\(root)/other")))
        XCTAssertEqual(SharedPackages.repository("\(root)/missing"), [])
    }

    func testOnlyAPackageFailureFetchesThePackagesAgain() {
        XCTAssertTrue(SharedPackages.isPackageFailure("xcodebuild: error: Could not resolve package dependencies:"))
        XCTAssertFalse(SharedPackages.isPackageFailure("/a.swift:1:1: error: cannot find 'x' in scope"))
    }
}
