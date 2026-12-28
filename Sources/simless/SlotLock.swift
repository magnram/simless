// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// Fork: a command holds `use` on its slot until it exits, and cleaning up spares such slots. `changing` is held
/// while the slot's app starts, or is replaced or unregistered. Both are flocks: they end with their process.
enum SlotLock {
    private static let used = Locked<[String: FileLock]>([:])

    private static func open(_ slotID: String, _ what: String) throws -> FileLock {
        guard let lock = FileLock(path: "\(Paths.locks)/slot-\(slotID).\(what).lock") else { throw SimlessError("can't open the lock of \(slotID)") }
        return lock
    }

    /// Marks the slot as used by this command until it exits. Waits for a cleanup that is removing the slot, so
    /// look after this whether the slot is still there. Not under the "state" lock, which that cleanup may need.
    static func use(_ slotID: String) throws {
        if used.value[slotID] != nil { return }
        let lock = try open(slotID, "use")
        lock.lockShared()
        used.mutate { if $0[slotID] == nil { $0[slotID] = lock } }
    }

    /// Runs `body` while no command can use the slot. False, without running it, when one does.
    static func ifUnused(_ slotID: String, _ body: () throws -> Void) throws -> Bool {
        let lock = try open(slotID, "use")
        guard lock.tryExclusive() else { return false }
        defer { lock.unlock() }
        try body()
        return true
    }

    /// The lock to start, replace or unregister the slot's app. Whoever has it lets go within a minute or two.
    static func changing(_ slotID: String, timeout: Double = 300) throws -> FileLock {
        let lock = try open(slotID, "app")
        let deadline = now() + timeout
        var said = false
        while !lock.tryExclusive() {
            if now() > deadline { throw SimlessError("another simless command has been starting or replacing \(slotID)'s app for \(Int(timeout)) s") }
            if !said { said = true; Log.debug("waiting for another start of \(slotID)") }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return lock
    }

    /// Forgets what this process uses (for tests).
    static func forget() { used.mutate { $0 = [:] } }
}
