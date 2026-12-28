// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Changed in a modified version of abacusai/simless, see NOTICE.

// Isolation for native hosts on shared machines (SIMLESS_ISOLATE=1, or
// "isolate": true in .simless.json). A native host runs outside the app
// sandbox, so the app's code could read and write anything its user can: on
// a build machine serving many projects as one user, other projects' files.
// Before the app's own code runs, the runtime puts the process in a sandbox
// of its own (the mechanism behind sandbox-exec, no entitlement needed).
// Fork: it is always on, and its rules are in IsolationProfile.swift.

import Foundation

@_silgen_name("simless_sandbox_apply")
private func simless_sandbox_apply(_ profile: UnsafePointer<CChar>, _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@_silgen_name("simless_sandbox_has_marker")
private func simless_sandbox_has_marker(_ marker: UnsafePointer<CChar>, _ control: UnsafePointer<CChar>) -> Int32

enum Isolation {
    /// Fork: whether the kernel holds this process to the profile of slot `id`, not just to any sandbox.
    static func holds(_ id: String?) -> Bool {
        simless_sandbox_has_marker(IsolationProfile.marker(id), IsolationProfile.marker("none")) == 1
    }

    static func apply(env: [String: String]) {
        let id = env["SIMLESS_SLOT_ID"]
        // Fork: a UI host starts inside the test runner's sandbox, and macOS refuses a second one.
        // In any other sandbox it goes on, is refused, and exits.
        if env["SIMLESS_ISOLATE_INHERITED"] == "1", holds(id) { runtimeLog("isolation: inherited from the test runner"); return }
        guard let profile = IsolationProfile.make(env: env) else {
            guard env["SIMLESS_ISOLATE_SLOT"] != nil else { return }
            runtimeLog("isolation failed: \(IsolationProfile.localPortRefusal(env) ?? "SIMLESS_ISOLATE_USER_HOME isn't set")")
            exit(70)
        }
        if env["SIMLESS_ISOLATE_DEBUG"] == "1" { runtimeLog("isolation profile:\n" + profile) }
        var error: UnsafeMutablePointer<CChar>?
        let rc = simless_sandbox_apply(profile, &error)
        // Fork: the call can return 0 and deny nothing (docs/findings.md), so the kernel is asked too.
        if rc != 0 || !holds(id) {
            runtimeLog("isolation failed: \(error.map { String(cString: $0) } ?? "the kernel doesn't hold this process to the profile")")
            exit(70)   // never run unisolated when isolation was asked for
        }
    }
}
