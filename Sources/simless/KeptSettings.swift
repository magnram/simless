// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import CryptoKit
import Foundation

/// Fork: `xcodebuild -showBuildSettings` takes seconds, and its answer follows from a few files, the environment and
/// Xcode. Their digest is kept with the answer, which is used again while the digest is the same.
extension Workspace {
    var settingsKeyPath: String { "\(work)/settings-key.txt" }

    /// Whether settings.json is the answer for `key`, and still the file that was written with it.
    func hasSettings(for key: String?) -> Bool {
        guard let key, let digest = Self.digest(settingsPath), (try? settings()) != nil else { return false }
        return (try? String(contentsOfFile: settingsKeyPath, encoding: .utf8)) == "\(key) \(digest)"
    }

    /// `key` is from before the settings were read: an edit meanwhile gives another key next time.
    func recordSettings(for key: String?) {
        guard let key, let digest = Self.digest(settingsPath) else { return forgetSettingsKey() }
        try? "\(key) \(digest)".write(toFile: settingsKeyPath, atomically: true, encoding: .utf8)
    }

    func forgetSettingsKey() { try? FileManager.default.removeItem(atPath: settingsKeyPath) }

    /// A digest of everything the settings simless reads depend on, or nil when it can't tell: then they are read again.
    func settingsKey(environment: [String: String] = ProcessInfo.processInfo.environment,
                     xcode: String = RuntimeBuild.toolVersions.xcode, developerDir: String = RuntimeBuild.developerDir) -> String? {
        guard !xcode.isEmpty else { return nil }
        var parts = ["1", version, xcode, RuntimeBuild.toolsKey(developerDir: developerDir, toolchains: environment["TOOLCHAINS"]),
                     root, config.project, config.scheme, config.appTarget, config.team ?? "", Self.configuration, destination]
        var texts: [String] = []
        /// Adds the file, and the ones an xcconfig includes. False when one can't be read or found.
        var added = Set<String>()
        func add(_ file: String, isConfig: Bool = false) -> Bool {
            guard added.insert(file).inserted else { return true }
            guard let data = FileManager.default.contents(atPath: file), let text = String(data: data, encoding: .utf8) else { return false }
            parts.append("\(file) \(Self.sha(data))")
            texts.append(text)
            guard isConfig || file.hasSuffix(".xcconfig") else { return true }
            for include in Self.includes(text) {
                guard !include.path.contains("<"), !include.path.contains("$") else { return false }
                let dirs = [(file as NSString).deletingLastPathComponent, projectDir]
                let places = include.path.hasPrefix("/") ? [include.path] : dirs.map { "\($0)/\(include.path)" }
                if let found = places.first(where: exists) {
                    guard add(URL(fileURLWithPath: found).standardizedFileURL.path, isConfig: true) else { return false }
                } else if include.optional { parts.append("no \(include.path)") } else { return false }
            }
            return true
        }

        let files = settingsFiles()
        for file in files { guard add(file) else { return nil } }
        guard let project = files.first(where: { $0.hasSuffix("/project.pbxproj") || $0.hasSuffix("/project.xcproj") }),
              let projectText = try? String(contentsOfFile: project, encoding: .utf8) else { return nil }
        // An xcconfig of the project that isn't among the files: somewhere this doesn't look.
        let known = Set(files.map { ($0 as NSString).lastPathComponent })
        guard let named = Self.xcconfigs(namedIn: projectText), named.isSubset(of: known) else { return nil }
        if let extra = environment["XCODE_XCCONFIG_FILE"], !extra.isEmpty {
            // Its path too: `add` skips one that is among the project's files already.
            parts.append("XCODE_XCCONFIG_FILE \(extra)")
            guard add(extra, isConfig: true) else { return nil }
        }
        // Xcode takes a setting nothing defines from the environment.
        var names = Set(["SIMLESS_TEAM", "PRODUCT_MODULE_NAME", "PRODUCT_NAME", "PRODUCT_BUNDLE_IDENTIFIER", "IPHONEOS_DEPLOYMENT_TARGET",
                         "DEVELOPMENT_TEAM", "WRAPPER_NAME", "TARGETED_DEVICE_FAMILY"])
        names.formUnion(environment.keys.filter { $0.hasPrefix("SWIFT_") })
        for text in texts { names.formUnion(Self.variables(text)) }
        for name in names.sorted() { if let value = environment[name] { parts.append("env \(name) \(Self.sha(Data(value.utf8)))") } }
        return Self.sha(Data(parts.joined(separator: "\n").utf8))
    }

    /// The project's own files (schemes, a user's too, and Package.resolved among them), and every xcconfig file and
    /// package manifest in its folder and its local packages.
    private func settingsFiles() -> [String] {
        let fm = FileManager.default
        var out = Set<String>()
        func scan(_ dir: String, _ wanted: (String) -> Bool, skipping skipped: Set<String> = []) {
            guard let e = fm.enumerator(atPath: dir) else { return }
            while let rel = e.nextObject() as? String {
                let name = (rel as NSString).lastPathComponent, type = e.fileAttributes?[.type] as? FileAttributeType
                if type == .typeDirectory { if skipped.contains(name) || name.hasPrefix(".") { e.skipDescendants() }; continue }
                if wanted(name) { out.insert("\(dir)/\(rel)") }
            }
        }
        let project: Set<String> = ["pbxproj", "xcproj", "xcscheme", "xcworkspacedata", "resolved"]
        scan("\(root)/\(config.project)", { project.contains(($0 as NSString).pathExtension) })
        for dir in Set([projectDir] + packages.map { URL(fileURLWithPath: "\(root)/\($0)").standardizedFileURL.path }) {
            scan(dir, { $0.hasSuffix(".xcconfig") || $0 == "Package.swift" || $0 == "Package.resolved" }, skipping: ["node_modules", "DerivedData"])
        }
        return out.sorted()
    }

    private static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func matches(_ pattern: String, _ text: String) -> [[String]] {
        let ns = text as NSString
        return try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
            .matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { m in (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) } }
    }

    /// `#include "file"`, and `#include? "file"`, which may be missing.
    static func includes(_ xcconfig: String) -> [(path: String, optional: Bool)] {
        matches(#"^\s*#include(\?)?\s*"([^"]+)""#, xcconfig).map { ($0[2], $0[1] == "?") }
    }

    /// The names of the xcconfig files in a project file, or nil when one lies outside the project's folder.
    static func xcconfigs(namedIn project: String) -> Set<String>? {
        // Not `lastKnownFileType = text.xcconfig`, the type of such a file.
        let paths = matches(#"[^"=;*\n]*\.xcconfig\b"#, project).map { $0[0].trimmingCharacters(in: .whitespaces) }.filter { $0 != "text.xcconfig" }
        guard !paths.contains(where: { $0.hasPrefix("/") || $0.contains("../") }) else { return nil }
        return Set(paths.map { ($0 as NSString).lastPathComponent })
    }

    /// The names in `$(NAME)`, `${NAME}` and `$(NAME:operator)`, also inside another one.
    static func variables(_ text: String) -> Set<String> {
        Set(matches(#"\$[({]([A-Za-z_][A-Za-z0-9_]*)"#, text).map { $0[1] })
    }
}
