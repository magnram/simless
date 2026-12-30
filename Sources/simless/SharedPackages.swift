// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// Fork: a new worktree's first build fetches and unpacks every Swift package again. When another worktree of the same
/// repository has a finished build with the same Package.resolved, its packages are cloned instead (APFS, so they take
/// almost no disk). When anything about that is in doubt or fails, Xcode fetches them as usual.
enum SharedPackages {
    static func folder(_ workDir: String) -> String { "\(workDir)/DerivedData/SourcePackages" }

    static func resolvedPath(root: String, project: String) -> String {
        "\(root)/\(project)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    }

    /// Clones the packages for the worktree's first build, which holds its build folder. Whether it did.
    static func clone(into ws: Workspace, repository: (String) -> Set<String> = repository) -> Bool {
        let target = folder(ws.work), new = "\(target).new"
        guard !exists(target), let resolved = Workspace.digest(resolvedPath(root: ws.root, project: ws.config.project)) else { return false }
        let t = now()
        var mine: Set<String>?
        for donor in finishedBuilds() where donor != ws.work {
            guard let owner = try? String(contentsOfFile: "\(donor)/worktree.txt", encoding: .utf8),
                  // Every build and every cleanup of the donor takes this lock: neither runs until the clone is done.
                  let lock = Cleanup.buildLock(donor), lock.tryExclusive() else { continue }
            defer { lock.unlock() }
            // What the packages there are: those of the last finished build, not of the worktree's files now.
            guard isFinished(donor), packages(of: donor, owner: owner, project: ws.config.project) == resolved else { continue }
            if mine == nil { mine = repository(ws.root) }
            guard let mine, !mine.isDisjoint(with: repository(owner)) else { continue }
            let from = folder(donor)
            do {
                try? FileManager.default.removeItem(atPath: new)
                try mkdirp((target as NSString).deletingLastPathComponent)
                // The whole folder in one call: `cp -c` clones file by file, most of a minute for 40,000 files.
                guard clonefile(from, new, 0) == 0 else { throw SimlessError(String(cString: strerror(errno))) }
                try correctPaths(in: new, from: from, to: target)
                // An older simless takes no lock when it builds or cleans up.
                guard isFinished(donor) else { throw SimlessError("the build it copied from changed meanwhile") }
                guard rename(new, target) == 0 else { throw SimlessError(String(cString: strerror(errno))) }
                Log.step("Swift packages copied from the build of \(owner) in \(secs(t))")
                return true
            } catch {
                try? FileManager.default.removeItem(atPath: new)
                Log.info("note: couldn't copy the Swift packages of \(owner), so Xcode fetches them (\(error))")
                return false
            }
        }
        return false
    }

    /// The worktrees' folders in `work` whose last build finished, the newest first.
    private static func finishedBuilds() -> [String] {
        let work = "\(Paths.cache)/work"
        return ((try? FileManager.default.contentsOfDirectory(atPath: work)) ?? []).map { "\(work)/\($0)" }.filter(isFinished)
            .map { ($0, mtime("\($0)/\(BuildState.fileName)")) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// `up` removes the record of what the build was made from as it starts, and writes it when the build has worked.
    private static func isFinished(_ workDir: String) -> Bool {
        exists("\(workDir)/\(BuildState.fileName)") && exists("\(folder(workDir))/workspace-state.json")
    }

    /// The digest of the Package.resolved that build was made with.
    private static func packages(of workDir: String, owner: String, project: String) -> String? {
        FileManager.default.contents(atPath: "\(workDir)/\(BuildState.fileName)")
            .flatMap { try? JSONDecoder().decode([String: BuildState.Entry].self, from: $0) }?[resolvedPath(root: owner, project: project)]?.digest
    }

    /// What says that two worktrees are of one repository: its shared git folder, and its origin.
    static func repository(_ root: String) -> Set<String> {
        let asked = [["rev-parse", "--path-format=absolute", "--git-common-dir"], ["remote", "get-url", "origin"]].map { args -> String in
            guard let r = try? Shell.run(["git", "-C", root] + args, stdoutOnly: true), r.code == 0 else { return "" }
            return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Set(asked.filter { !$0.isEmpty })
    }

    /// The files that hold the folder's full path: the list of packages, and what ties a checkout to its repository.
    static func correctPaths(in folder: String, from: String, to: String) throws {
        let checkouts = "\(folder)/checkouts"
        let git = ((try? FileManager.default.contentsOfDirectory(atPath: checkouts)) ?? []).flatMap {
            ["\(checkouts)/\($0)/.git/config", "\(checkouts)/\($0)/.git/objects/info/alternates"]
        }
        for file in ["\(folder)/workspace-state.json"] + git.filter(exists) {
            let text = try String(contentsOfFile: file, encoding: .utf8)
            // JSON may write a slash as \/.
            let escaped = { (path: String) in path.replacingOccurrences(of: "/", with: "\\/") }
            let corrected = text.replacingOccurrences(of: from + "/", with: to + "/").replacingOccurrences(of: escaped(from + "/"), with: escaped(to + "/"))
            if corrected != text { try corrected.write(toFile: file, atomically: true, encoding: .utf8) }
        }
    }

    /// Whether a failed build failed on its packages, and not on the code.
    static func isPackageFailure(_ out: String) -> Bool {
        out.contains("Could not resolve package dependencies") || out.contains("Missing package product")
    }
}
