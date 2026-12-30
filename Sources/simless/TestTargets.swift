// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, see NOTICE.

import Foundation

/// The test targets the last build has. With `testTargets` in .simless.json a test run builds only the ones it needs,
/// and a later run that needs another builds that one too. Builds of the same files add up.
enum TestTargets: Equatable {
    case all
    case only(Set<String>)

    static func path(_ ws: Workspace) -> String { "\(ws.work)/built-test-targets.json" }

    /// Without a record the whole scheme was built.
    static func load(_ ws: Workspace) -> TestTargets {
        guard let data = FileManager.default.contents(atPath: path(ws)) else { return .all }
        return .only((try? JSONDecoder().decode(Set<String>.self, from: data)) ?? [])
    }

    func save(_ ws: Workspace) throws {
        switch self {
        case .all: if exists(Self.path(ws)) { try FileManager.default.removeItem(atPath: Self.path(ws)) }
        case .only(let names): try JSONEncoder().encode(names.sorted()).write(to: URL(fileURLWithPath: Self.path(ws)), options: .atomic)
        }
    }

    /// What of `needed` (nil: the whole scheme) this build doesn't have, in words, or nil when it has it all.
    func missing(_ needed: Set<String>?) -> String? {
        guard case .only(let built) = self else { return nil }
        guard let needed else { return "a part of the scheme" }
        let missing = needed.subtracting(built)
        return missing.isEmpty ? nil : missing.sorted().joined(separator: ", ")
    }

    /// `targets` and those this build has.
    func adding(_ targets: Set<String>) -> Set<String> {
        guard case .only(let built) = self else { return targets }
        return targets.union(built)
    }

    /// The record after a build of `targets` (nil: the whole scheme): those that its .xctestrun names.
    static func afterBuild(of targets: Set<String>?, ws: Workspace) -> TestTargets {
        guard let targets else { return .all }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: ws.products)) ?? [])
            .filter { $0.hasPrefix("\(schemeName(ws))_") && $0.hasSuffix(".xctestrun") }.map { "\(ws.products)/\($0)" }
        guard let newest = files.max(by: { mtime($0) < mtime($1) }) else { return .only([]) }
        return .only(targets.intersection(Workspace.testTargets(inXCTestRun: newest).compactMap { $0["BlueprintName"] as? String }))
    }

    // MARK: - The scheme of such a build

    /// `build-for-testing` builds every test target of its scheme, whatever `-only-testing` says. So a build of a few
    /// uses a copy of the scheme with only those, in the user's own schemes, for as long as the build runs.
    static func schemeName(_ ws: Workspace) -> String { "\(ws.config.scheme) (simless tests)" }

    static func schemePath(_ ws: Workspace, project: String) -> String {
        "\(project)/xcuserdata/\(NSUserName()).xcuserdatad/xcschemes/\(schemeName(ws)).xcscheme"
    }

    static func writeScheme(_ ws: Workspace, project: String, only targets: Set<String>) throws -> String {
        let source = URL(fileURLWithPath: "\(project)/xcshareddata/xcschemes/\(ws.config.scheme).xcscheme")
        let path = schemePath(ws, project: project)
        try mkdirp((path as NSString).deletingLastPathComponent)
        try scheme(XMLDocument(contentsOf: source), only: targets).xmlData.write(to: URL(fileURLWithPath: path), options: .atomic)
        return schemeName(ws)
    }

    static func removeScheme(_ ws: Workspace, project: String) {
        try? FileManager.default.removeItem(atPath: schemePath(ws, project: project))
    }

    static func scheme(_ xml: XMLDocument, only targets: Set<String>) throws -> XMLDocument {
        for entry in try xml.nodes(forXPath: "//TestableReference | //BuildActionEntry") {
            guard let built = try entry.nodes(forXPath: "BuildableReference").first as? XMLElement,
                  built.attribute(forName: "BuildableName")?.stringValue?.hasSuffix(".xctest") == true else { continue }
            if !targets.contains(built.attribute(forName: "BlueprintName")?.stringValue ?? "") { entry.detach() }
        }
        return xml
    }

    // MARK: - What a run needs

    /// The test targets a run needs from the app's build, or nil for the whole scheme: without `testTargets`, for
    /// `all`, for a selection with a target that `testTargets` or the scheme's iOS tests don't have, and for a scheme
    /// that isn't shared or has a test plan, which names its targets itself. Package tests need none.
    /// `unit` and `ui`: the ids each part selects ([] for everything), or nil when the run doesn't have that part.
    static func needed(unit: [String]?, ui: [String]?, ws: Workspace) throws -> Set<String>? {
        guard ws.config.testTargets?.isEmpty == false else { return nil }
        let target = { (id: String) in String(id.split(separator: "/").first ?? "") }
        let shared = "\(ws.root)/\(ws.config.project)/xcshareddata/xcschemes/\(ws.config.scheme).xcscheme"
        // The dfi mode installs through the whole scheme's .xctestrun.
        guard ws.native, let xml = try? String(contentsOfFile: shared, encoding: .utf8), Workspace.testPlanReferences(in: xml).isEmpty else { return nil }
        let scheme = Set(SimulatorLane.schemes(ws).filter { $0.value == ws.config.scheme && SimulatorLane.platform($0.key, ws: ws) == "iOS" }.keys)
        var out = Set<String>()
        if let unit {
            let packages = Set(Packages.testTargets(ws: ws).flatMap(\.targets))
            let names = Set(TestEngine.unitFilters(unit, config: ws.config).map(target)).subtracting(packages)
            if unit == ["all"] || !names.isSubset(of: ws.config.unitTestTargets) { return nil }
            out.formUnion(names)
        }
        if let ui {
            let names = ui.isEmpty ? UITestEngine.uiTestTargets(ws).intersection(scheme) : Set(ui.map(target))
            if names.isEmpty || !names.isSubset(of: scheme) { return nil }
            out.formUnion(names)
        }
        return out
    }
}
