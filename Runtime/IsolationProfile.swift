// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

// Fork: the sandbox profile of an isolated host and of the UI test runner. simless compiles this file too,
// through a link in Sources/simless, so that the two profiles can't drift apart.

import Foundation

enum IsolationProfile {
    /// The profile of a host started with `env`, or nil for one that isn't isolated. `writable` is what the
    /// UI test runner writes on top: the run's artifacts.
    static func make(env: [String: String], writable: [String] = []) -> String? {
        guard let slot = env["SIMLESS_ISOLATE_SLOT"].map(real), let home = env["SIMLESS_ISOLATE_USER_HOME"].map(real) else { return nil }
        let readable = (env["SIMLESS_ISOLATE_READ"] ?? "").split(separator: "\n").map { real(String($0)) }
        // Without a port the host gets none: a profile takes no port 0.
        let port = env["SIMLESS_ISOLATE_PORT"].map { "(remote ip \(q("localhost:" + $0))) " } ?? ""
        var writable = writable.map(real)
        // simless names the folder for a host's coverage profile (SIMLESS_COVERAGE_DIR), one per slot.
        if let coverage = env["LLVM_PROFILE_FILE"], coverage.hasPrefix("/") { writable.append(real((coverage as NSString).deletingLastPathComponent)) }
        let more = writable.map { " (subpath \(q($0)))" }.joined()
        return """
            (version 1)
            (allow default)
            (deny file-write*)
            (allow file-write* (subpath \(q(slot + "/home"))) (literal \(q(slot + "/host.sock")))\(more))
            (allow file-write-data (literal "/dev/null") (literal "/dev/zero") (literal "/dev/dtracehelper"))
            (deny file-read* (subpath \(q(home))) (subpath "/private/tmp") (subpath \(q(userTemp))))
            (allow file-read* (subpath \(q(slot)))\(readable.map { " (subpath \(q($0)))" }.joined())\(more))
            (allow file-read-metadata (path-ancestors \(q(slot))))
            (deny network-outbound)
            (allow network-outbound \(port)(literal \(q(slot + "/host.sock"))))
            (deny user-preference-write)
            \(preferences(env["SIMLESS_SLOT_ID"]))
            \(services)
            (deny mach-lookup (global-name \(q(marker(env["SIMLESS_SLOT_ID"])))))
            """
    }

    /// A service that doesn't exist and that only this slot's profile denies by name, so a process can ask the
    /// kernel whether the sandbox it is in is this one (Isolation.swift).
    static func marker(_ id: String?) -> String { "simless.isolation.\(id ?? "")" }

    /// Services that would do network calls, open programs, or change something for the process, outside its own sandbox,
    /// and signals, which could stop any program of the user. A test runner stops the hosts it started.
    static let services = """
        (deny mach-lookup (global-name-prefix "com.apple.nsurlsessiond") (global-name-prefix "com.apple.WebKit") (xpc-service-name-prefix "com.apple.WebKit"))
        (deny mach-lookup (global-name-prefix "com.apple.storekit") (global-name-prefix "com.apple.pasteboard") (global-name-prefix "com.apple.UIKit.pasteboard") (global-name-prefix "com.apple.spotlight"))
        (deny mach-lookup (global-name-prefix "com.apple.cloudd") (global-name-prefix "com.apple.apsd") (global-name-prefix "com.apple.bird"))
        (deny mach-lookup (global-name "com.apple.lsd.modifydb"))
        (deny lsopen)
        (deny appleevent-send)
        (deny job-creation)
        (deny signal)
        (allow signal (target self) (target children) (target same-sandbox))
        """

    /// The slot's own preference domains, the ones Native.wipePreferences clears: its id, and names under it.
    private static func preferences(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "" }
        return "(allow user-preference-write (preference-domain \(q(id))) (preference-domain-prefix \(q(id + "."))))"
    }

    /// The user's shared temporary folder, not the slot's (native.c redirects the app's calls, not this library's own).
    private static var userTemp: String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 else { return "/private/tmp" }
        return real(String(cString: buf))
    }

    /// The kernel compares paths without symlinks; /tmp and /var are links.
    private static func real(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
