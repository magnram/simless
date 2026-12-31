// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// The build settings are read again as soon as something they depend on changes, or may have.
final class KeptSettingsTests: MadeUpCacheTestCase {
    private var ws: Workspace!
    private let project = """
        isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = Base.xcconfig; /* Base.xcconfig */
        PRODUCT_BUNDLE_IDENTIFIER = "$(PREFIX).app";
        """

    override func setUpWithError() throws {
        try super.setUpWithError()
        try write("repo/.simless.json", """
            {"project": "ios/App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "", "kitDir": "ios/Src/Simless", "sourceDirs": ["ios/Src"], "packages": ["Kit"], "device": "iphone"}
            """)
        try write("repo/ios/App.xcodeproj/project.pbxproj", project)
        try write("repo/ios/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "<Scheme/>")
        try write("repo/ios/App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", "{}")
        try write("repo/ios/Config/Base.xcconfig", "#include? \"Local.xcconfig\"\nA = $(CHANNEL)\n")
        try write("repo/ios/Src/App.swift", "// app")
        try write("repo/Kit/Package.swift", "// swift-tools-version: 6.0")
        ws = try Workspace.load(at: "\(root)/repo")
        try mkdirp(ws.work)
    }

    private func write(_ path: String, _ text: String) throws {
        try mkdirp(("\(root)/\(path)" as NSString).deletingLastPathComponent)
        try text.write(toFile: "\(root)/\(path)", atomically: true, encoding: .utf8)
    }

    private func key(_ environment: [String: String] = [:], xcode: String = "Xcode 27.3") -> String? {
        ws.settingsKey(environment: environment, xcode: xcode, developerDir: "/none")
    }

    func testCodeAndUnrelatedVariablesKeepTheSettings() throws {
        let before = try XCTUnwrap(key())
        try write("repo/ios/Src/App.swift", "// edited")
        try write("repo/ios/Src/New.swift", "// new")
        XCTAssertEqual(key(["TERM": "xterm", "CHANNEL_2": "x"]), before)
    }

    func testEachThingTheyDependOnChangesTheKey() throws {
        var seen = Set([try XCTUnwrap(key())])
        func changed(_ what: String, _ key: String?) throws { XCTAssertTrue(seen.insert(try XCTUnwrap(key, what)).inserted, what) }
        for file in ["ios/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "ios/App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
                     "ios/App.xcodeproj/xcuserdata/me.xcuserdatad/xcschemes/App.xcscheme", "ios/Config/Local.xcconfig", "Kit/Package.swift"] {
            try write("repo/\(file)", "edited")
            try changed(file, key())
        }
        try write("repo/ios/App.xcodeproj/project.pbxproj", project + "\nA = 1;")
        try changed("project", key())
        try write("repo/ios/Config/Base.xcconfig", "A = 2\nB = $(CHANNEL)\n")
        try changed("xcconfig", key())
        try changed("Xcode", key(xcode: "Xcode 28.0"))
        try changed("a variable the xcconfig uses", key(["CHANNEL": "beta"]))
        try changed("a variable the project uses", key(["PREFIX": "com.example"]))
        try changed("a setting from the environment", key(["SWIFT_VERSION": "6"]))
        try changed("the team", key(["SIMLESS_TEAM": "ABC"]))
        try write("extra/Extra.xcconfig", "#include \"More.xcconfig\"")
        try write("extra/More.xcconfig", "X = 1")
        let extra = ["XCODE_XCCONFIG_FILE": "\(root)/extra/Extra.xcconfig"]
        try changed("XCODE_XCCONFIG_FILE", key(extra))
        try write("extra/More.xcconfig", "X = 2")
        try changed("what XCODE_XCCONFIG_FILE includes", key(extra))
        try write("extra/Extra.conf", "#include \"More.conf\"")
        try write("extra/More.conf", "#include \"Last.conf\"")
        try write("extra/Last.conf", "X = 1")
        let conf = ["XCODE_XCCONFIG_FILE": "\(root)/extra/Extra.conf"]
        try changed("an override with another extension", key(conf))
        try write("extra/Last.conf", "X = 2")
        try changed("what it includes", key(conf))
        // Both are among the project's own files, whose contents are in every key.
        for name in ["One", "Two"] { try write("repo/ios/Config/\(name).xcconfig", "PRODUCT_NAME = \(name)") }
        try changed("new xcconfig files", key())
        for name in ["One", "Two"] { try changed("override \(name)", key(["XCODE_XCCONFIG_FILE": "\(ws.root)/ios/Config/\(name).xcconfig"])) }
        let other = Workspace(root: ws.root, config: { var c = ws.config; c.scheme = "Other"; return c }())
        try changed("scheme", other.settingsKey(environment: [:], xcode: "Xcode 27.3", developerDir: "/none"))
    }

    func testInDoubtThereIsNoKey() throws {
        XCTAssertNil(key(xcode: ""))
        XCTAssertNil(key(["XCODE_XCCONFIG_FILE": "\(root)/missing.xcconfig"]))
        for include in ["#include \"Missing.xcconfig\"", "#include \"<DEVELOPER_DIR>/A.xcconfig\"", "#include \"$(DIR)/A.xcconfig\""] {
            try write("repo/ios/Config/Base.xcconfig", include)
            XCTAssertNil(key(), include)
        }
        try write("repo/ios/Config/Base.xcconfig", "")
        XCTAssertNotNil(key())
        for named in ["path = Elsewhere.xcconfig;", "path = \"../Shared/Base.xcconfig\";", "path = /etc/Base.xcconfig;"] {
            try write("repo/ios/App.xcodeproj/project.pbxproj", named)
            XCTAssertNil(key(), named)
        }
        try FileManager.default.removeItem(atPath: "\(root)/repo/ios/App.xcodeproj/project.pbxproj")
        XCTAssertNil(key())
    }

    func testEachTargetHasItsOwnSwiftVersion() throws {
        let shown: [[String: Any]] = [["target": "App", "buildSettings": ["SWIFT_VERSION": "6.0"]],
                                      ["target": "AppUITests", "buildSettings": ["SWIFT_VERSION": "5.0"]],
                                      ["target": "Old", "buildSettings": ["PRODUCT_NAME": "Old"]]]
        XCTAssertEqual(Workspace.swiftVersions(shown), ["App": "6", "AppUITests": "5", "Old": "5"])
        var settings = Workspace.Settings(moduleName: "App", deploymentTarget: "17.0", swiftVersion: "6", upcomingFeatures: [],
                                          conditions: [], bundleID: "a", team: "", wrapperName: "App.app")
        XCTAssertEqual(settings.swiftVersion(of: "AppUITests"), "6")
        settings.swiftVersions = Workspace.swiftVersions(shown)
        XCTAssertEqual(settings.swiftVersion(of: "AppUITests"), "5")
        XCTAssertEqual(settings.swiftVersion(of: "NotInTheScheme"), "6")
    }

    func testOnlyTheSettingsWrittenWithTheKeyAreUsed() throws {
        let settings = { (id: String) in
            try JSONEncoder().encode(Workspace.Settings(moduleName: "App", deploymentTarget: "17.0", swiftVersion: "5", upcomingFeatures: [],
                                                        conditions: [], bundleID: id, team: "", wrapperName: "App.app"))
                .write(to: URL(fileURLWithPath: self.ws.settingsPath))
        }
        XCTAssertFalse(ws.hasSettings(for: "k"))
        try settings("a")
        XCTAssertFalse(ws.hasSettings(for: "k"))
        ws.recordSettings(for: "k")
        XCTAssertTrue(ws.hasSettings(for: "k"))
        XCTAssertFalse(ws.hasSettings(for: "other"))
        XCTAssertFalse(ws.hasSettings(for: nil))
        // An older simless in the same worktree writes the settings without the key.
        try settings("b")
        XCTAssertFalse(ws.hasSettings(for: "k"))
        ws.recordSettings(for: nil)
        XCTAssertFalse(exists(ws.settingsKeyPath))
    }
}
