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

    /// The record after a build of `targets` (nil: the whole scheme): those that its .xctestrun names. `before`: those
    /// built from the same files, which count only while their bundles are still in the app.
    static func afterBuild(of targets: Set<String>?, before: TestTargets, ws: Workspace, app: String) -> TestTargets {
        guard let targets else { return .all }
        let named = Set([false, true].compactMap { ws.appXCTestRun(ui: $0) }.flatMap(Workspace.testTargets(inXCTestRun:))
            .compactMap { $0["BlueprintName"] as? String })
        let built = targets.intersection(named)
        // A build of a few targets leaves the others' products in place, but the .xctestrun no longer names them.
        guard case .only(let kept) = before else { return .only(built) }
        let ui = UITestEngine.uiTestTargets(ws)
        return .only(built.union(kept.filter { ui.contains($0) || exists("\(ws.productsIphoneos)/\(app)/PlugIns/\($0).xctest") }))
    }

    /// The test targets a run needs from the app's build, or nil for the whole scheme: without `testTargets`, for
    /// `all`, for a selection with a target that `testTargets` or the scheme's iOS tests don't have, and for a scheme
    /// with several test plans, since `-only-testing` reaches only the default one. Package tests need none.
    /// `unit` and `ui`: the ids each part selects ([] for everything), or nil when the run doesn't have that part.
    static func needed(unit: [String]?, ui: [String]?, ws: Workspace) throws -> Set<String>? {
        guard ws.config.testTargets?.isEmpty == false else { return nil }
        let target = { (id: String) in String(id.split(separator: "/").first ?? "") }
        guard SimulatorLane.testPlanCount(ws) < 2 else { return nil }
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
