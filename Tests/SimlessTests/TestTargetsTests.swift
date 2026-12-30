// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

/// Which test targets a run builds, and which the last build has.
final class TestTargetsTests: MadeUpCacheTestCase {
    private var folder: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = try makeSlot(1).worktree
        let schemes = "\(folder!)/App.xcodeproj/xcshareddata/xcschemes"
        try mkdirp(schemes)
        let unit = ["AppTests", "SnapshotTests", "OtherTests"].map { "/* \($0) */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = \($0);\n\t\t\tproductType = \"com.apple.product-type.bundle.unit-test\";\n\t\t};\n" }
        let ui = "/* AppUITests */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = AppUITests;\n\t\t\tproductType = \"com.apple.product-type.bundle.ui-testing\";\n\t\t};\n"
        try (unit.joined() + ui).write(toFile: "\(folder!)/App.xcodeproj/project.pbxproj", atomically: true, encoding: .utf8)
        let names = ["AppTests", "SnapshotTests", "OtherTests", "AppUITests"].map { "BlueprintName = \"\($0)\"" }.joined(separator: "\n")
        try "<TestAction>\n\(names)\n</TestAction>".write(toFile: "\(schemes)/App.xcscheme", atomically: true, encoding: .utf8)
    }

    private func workspace(_ testTargets: String = #""testTargets": ["AppTests", "SnapshotTests"], "#) throws -> Workspace {
        try """
            {"project": "App.xcodeproj", "scheme": "App", "appTarget": "App", "testTarget": "AppTests", \(testTargets)"kitDir": "Src/Simless", "sourceDirs": ["Src"], "packages": [], "device": "iphone"}
            """.write(toFile: "\(folder!)/.simless.json", atomically: true, encoding: .utf8)
        let ws = try Workspace.load(at: folder)
        try mkdirp(ws.work)
        return ws
    }

    func testARunNeedsOnlyTheTargetsItSelects() throws {
        let ws = try workspace()
        XCTAssertEqual(try TestTargets.needed(unit: ["AppTests/A", "AppTests/B/test()"], ui: nil, ws: ws), ["AppTests"])
        XCTAssertEqual(try TestTargets.needed(unit: ["SnapshotTests"], ui: nil, ws: ws), ["SnapshotTests"])
        XCTAssertEqual(try TestTargets.needed(unit: [], ui: nil, ws: ws), ["AppTests", "SnapshotTests"])
        XCTAssertEqual(try TestTargets.needed(unit: nil, ui: [], ws: ws), ["AppUITests"])
        XCTAssertEqual(try TestTargets.needed(unit: ["AppTests"], ui: ["AppUITests/A"], ws: ws), ["AppTests", "AppUITests"])
    }

    func testTheWholeSchemeIsBuiltForAllAndForATargetThatIsNotListed() throws {
        let ws = try workspace()
        XCTAssertNil(try TestTargets.needed(unit: ["all"], ui: nil, ws: ws))
        XCTAssertNil(try TestTargets.needed(unit: ["OtherTests/A"], ui: nil, ws: ws))
        XCTAssertNil(try TestTargets.needed(unit: nil, ui: ["MissingUITests/A"], ws: ws))
    }

    func testAConfigurationWithOneTestTargetWorksAsBefore() throws {
        let ws = try workspace("")
        XCTAssertNil(try TestTargets.needed(unit: ["AppTests/A"], ui: nil, ws: ws))
        XCTAssertEqual(TestEngine.unitFilters([], config: ws.config), ["AppTests"])
        XCTAssertEqual(TestTargets.load(ws), .all)
        XCTAssertNil(TestTargets.load(ws).missing(nil))
    }

    func testTheRecordSaysWhatIsMissing() throws {
        let ws = try workspace()
        try TestTargets.only(["AppTests"]).save(ws)
        let built = TestTargets.load(ws)
        XCTAssertNil(built.missing(["AppTests"]))
        XCTAssertNil(built.missing([]), "package tests need nothing of the app's tests")
        XCTAssertEqual(built.missing(["AppTests", "SnapshotTests"]), "SnapshotTests")
        XCTAssertNotNil(built.missing(nil))
        try TestTargets.all.save(ws)
        XCTAssertEqual(TestTargets.load(ws), .all)
    }

    func testATargetThatOnlyTestTargetsNamesNeedsNoTestTarget() throws {
        var config = try workspace().config
        config.testTarget = ""
        XCTAssertEqual(config.unitTestTargets, ["AppTests", "SnapshotTests"])
    }

    /// A test plan names its own targets, so a copy of the scheme can't leave some out.
    func testASchemeWithATestPlanIsBuiltWhole() throws {
        let ws = try workspace()
        let path = "\(folder!)/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme"
        try (try String(contentsOfFile: path, encoding: .utf8) + #"reference = "container:A.xctestplan""#).write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertNil(try TestTargets.needed(unit: ["AppTests"], ui: nil, ws: ws))
    }

    /// Only targets that Xcode did build count, and a build of the same files keeps those of the last one.
    func testBuildsOfTheSameFilesAddUp() throws {
        let ws = try workspace()
        try mkdirp(ws.products)
        let run = Dictionary(uniqueKeysWithValues: ["AppTests", "SnapshotTests"].map { ($0, ["BlueprintName": $0, "TestHostPath": "App.app"]) })
        try PropertyListSerialization.data(fromPropertyList: run, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: "\(ws.products)/\(TestTargets.schemeName(ws))_iphoneos.xctestrun"))
        XCTAssertEqual(TestTargets.only(["AppTests"]).adding(["SnapshotTests"]), ["AppTests", "SnapshotTests"])
        XCTAssertEqual(TestTargets.all.adding(["SnapshotTests"]), ["SnapshotTests"])
        XCTAssertEqual(TestTargets.afterBuild(of: ["AppTests", "SnapshotTests"], ws: ws), .only(["AppTests", "SnapshotTests"]))
        XCTAssertEqual(TestTargets.afterBuild(of: ["AppTests", "AppUITests"], ws: ws), .only(["AppTests"]), "Xcode built no UI tests")
        XCTAssertEqual(TestTargets.afterBuild(of: nil, ws: ws), .all)
    }

    func testTheSchemeOfABuildHasOnlyTheTargetsItNeeds() throws {
        let ws = try workspace()
        let project = "\(folder!)/App.xcodeproj"
        let reference = { (name: String, file: String) in #"<BuildableReference BuildableName="\#(file)" BlueprintName="\#(name)"/>"# }
        let entries = [("App", "App.app"), ("AppTests", "AppTests.xctest"), ("SnapshotTests", "SnapshotTests.xctest")]
            .map { "<BuildActionEntry>\(reference($0.0, $0.1))</BuildActionEntry>" }.joined()
        let tests = ["AppTests", "SnapshotTests", "AppUITests"].map { "<TestableReference skipped=\"NO\">\(reference($0, "\($0).xctest"))</TestableReference>" }.joined()
        try "<Scheme><BuildAction><BuildActionEntries>\(entries)</BuildActionEntries></BuildAction><TestAction><Testables>\(tests)</Testables></TestAction></Scheme>"
            .write(toFile: "\(project)/xcshareddata/xcschemes/App.xcscheme", atomically: true, encoding: .utf8)
        XCTAssertEqual(try TestTargets.writeScheme(ws, project: project, only: ["AppTests"]), TestTargets.schemeName(ws))
        let path = TestTargets.schemePath(ws, project: project)
        let names = try XMLDocument(contentsOf: URL(fileURLWithPath: path)).nodes(forXPath: "//BuildableReference/@BlueprintName").compactMap(\.stringValue)
        XCTAssertEqual(names, ["App", "AppTests", "AppTests"])
        TestTargets.removeScheme(ws, project: project)
        XCTAssertFalse(exists(path))
    }

    func testAChangedFileStartsTheRecordAgain() throws {
        let ws = try workspace()
        try mkdirp("\(folder!)/Src")
        try "let a = 1".write(toFile: "\(folder!)/Src/A.swift", atomically: true, encoding: .utf8)
        XCTAssertEqual(try BuildState.begin(ws).testTargets, .only([]), "nothing was built yet")
        try TestTargets.only(["AppTests"]).save(ws)
        BuildState.save(ws, BuildState.current(ws))
        let same = try BuildState.begin(ws)
        XCTAssertEqual(same.testTargets, .only(["AppTests"]))
        BuildState.save(ws, same.inputs)
        try "let a = 2".write(toFile: "\(folder!)/Src/A.swift", atomically: true, encoding: .utf8)
        XCTAssertEqual(try BuildState.begin(ws).testTargets, .only([]))
    }

    /// The .xctestrun names only the last build's targets, so both kinds of run read the record.
    func testRunsFindTheTargetsOfEarlierBuilds() throws {
        let ws = try workspace()
        try TestTargets.only(["AppTests", "SnapshotTests", "AppUITests"]).save(ws)
        XCTAssertEqual(try TestEngine.appTestTargets(ws), ["AppTests", "SnapshotTests"])
        XCTAssertEqual(UITestEngine.builtTargetNames(ws), ["AppUITests"])
    }

    func testARunOfAFewClassesUsesOneHostAndAWholeTargetAllOfThem() throws {
        var ws = try workspace()
        ws = Workspace(root: ws.root, config: { var c = ws.config; c.tests = .init(hosts: 4); return c }())
        try mkdirp("\(folder!)/AppTests")
        try (1...12).map { "final class T\($0): XCTestCase {\n}\n" }.joined()
            .write(toFile: "\(folder!)/AppTests/T.swift", atomically: true, encoding: .utf8)
        XCTAssertEqual(TestEngine.hostsNeeded(Args(["AppTests/T1", "AppTests/T2"]), ws: ws), 1)
        XCTAssertEqual(TestEngine.hostsNeeded(Args(["AppTests"]), ws: ws), 4)
        XCTAssertEqual(TestEngine.hostsNeeded(Args(["AppTests/T1", "SnapshotTests/A"]), ws: ws), 2)
    }
}
