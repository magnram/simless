// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// Fork: whether a host really is in its sandbox. The kernel answers, not the host, so a host that never loaded
/// SimlessRuntime can't pass.
enum Protection {
    enum State: Equatable {
        case isolated   // in a sandbox that keeps it out of the user's home, as simless's profiles do
        case open       // in none, or in one that lets it into the user's home
        case ended
    }

    /// A folder that no host may list or write to. It has to exist: about a path that
    /// doesn't, the kernel says no for any sandbox.
    private static let forbidden = "\(Paths.home)/Library"

    /// `sandbox_check(pid, operation, filter type, ...)`: 1 when the process may not. The path is a variadic
    /// argument, which arm64 macOS passes on the stack, where the ninth argument of a plain function goes too.
    private typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int, Int, Int, Int, Int, Int, UnsafePointer<CChar>?) -> Int32
    private static let check: Check? = dlsym(dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW), "sandbox_check")
        .map { unsafeBitCast($0, to: Check.self) }
    private static let pathFilter = 1 | 0x4000_0000   // SANDBOX_FILTER_PATH, SANDBOX_CHECK_NO_REPORT

    static func state(_ pid: pid_t) -> State {
        guard pid > 0, isAlive(pid) else { return .ended }
        guard let check, exists(forbidden) else { return .open }
        func denies(_ operation: String, _ path: String) -> Bool { check(pid, operation, pathFilter, 0, 0, 0, 0, 0, path) == 1 }
        let isolated = check(pid, nil, 0, 0, 0, 0, 0, 0, nil) == 1 && denies("file-read-data", forbidden) && denies("file-write-create", forbidden)
        // The kernel also says no about a process that is gone.
        return isAlive(pid) ? (isolated ? .isolated : .open) : .ended
    }

    private static func isAlive(_ pid: pid_t) -> Bool { Native.info(pid) != nil }

    /// Waits until the kernel says that the new host is isolated. Kills it and throws when it isn't in time, or `answers`
    /// requests and still isn't. Also returns when the host has ended: that's the caller's to report.
    static func confirm(_ pid: pid_t, of slotID: String, timeout: Double = 30, answers: () -> Bool) throws {
        let deadline = now() + timeout
        var answered = 0
        while true {
            guard state(pid) == .open else { return }
            if answers() { answered += 1 }
            // Asked again after the answer: it can have come right after the sandbox.
            if now() > deadline || answered > 1 {
                guard state(pid) == .open else { return }
                kill(pid, SIGKILL)
                throw SimlessError("stopped \(slotID): the kernel says that it runs without its sandbox"
                    + (answered > 1 ? "" : ", \(Int(timeout)) s after its start"))
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// Throws unless the process is the slot's app and isolated now. Kills the slot's app when it isn't. The number comes
    /// from inside the sandbox, so it can name any process of the user: one that isn't the slot's app is left alone.
    static func require(_ pid: pid_t, of slot: SlotRecord) throws {
        guard Native.isApp(pid, of: slot) else {
            throw SimlessError(state(pid) == .ended ? "\(slot.slotID) has ended" : "process \(pid) isn't the app of \(slot.slotID), so simless doesn't use it")
        }
        switch state(pid) {
        case .isolated: return
        case .ended: throw SimlessError("\(slot.slotID) has ended")
        case .open:
            kill(pid, SIGKILL)
            throw SimlessError("stopped \(slot.slotID): the kernel says that it runs without its sandbox")
        }
    }

    /// Whether the process a host says it is, is the slot's app in its sandbox.
    static func holds(_ pid: pid_t, of slot: SlotRecord) -> Bool { Native.isApp(pid, of: slot) && state(pid) == .isolated }

    /// The process id in a host's answer, 0 (which is no process) for anything that can't be one.
    static func pid(in answer: [String: Any]) -> pid_t { (answer["pid"] as? Int).flatMap { pid_t(exactly: $0) }.map { max($0, 0) } ?? 0 }
}
