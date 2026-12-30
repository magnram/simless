// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// Fork: the render slot's app, previews and host. `simless up` makes them right after the build. A build for unit
/// tests only marks them as pending instead, and the first command that shows a screen makes them from that build.
enum RenderHost {
    static func pendingMarker(_ slot: SlotRecord) -> String { "\(slot.dir)/render-pending" }

    /// Whether the last build isn't in the render slot yet.
    static func isPending(_ slot: SlotRecord) -> Bool { slot.kind == nil && exists(pendingMarker(slot)) }

    /// Stops the host of an earlier build and sees to it that nothing starts from the slot, so that no
    /// screen of that build is shown for the new one. An older simless can't start it either.
    static func postpone(_ slot: SlotRecord) throws {
        Slots.stop(slot)
        let lock = try SlotLock.changing(slot.slotID)
        defer { lock.unlock() }
        Slots.stop(slot)
        try mkdirp(slot.dir)
        guard FileManager.default.createFile(atPath: pendingMarker(slot), contents: nil) else {
            throw SimlessError("could not write \(pendingMarker(slot))")
        }
        try Native.unprepare(slot)
    }

    /// Makes what a build for unit tests left out, from that build. No other build of the worktree runs meanwhile.
    static func finish(_ ws: Workspace) throws -> SlotRecord {
        try ws.withBuildFolder {
            let slot = try currentSlot(ws)
            // Another command did it while this one waited.
            guard isPending(slot) else { return slot }
            // A build that failed or stopped halfway may have replaced part of the last good one.
            guard BuildState.load(ws) != nil else {
                throw SimlessError("no build to show: the last one failed or isn't done, and the one before it was for unit tests only. Run `simless up`")
            }
            let t = now()
            Log.step("the last build was for unit tests only: making its previews and render host")
            let started = try start(slot, ws: ws, settings: ws.settings(), asBuilt: true)
            Log.step("render host ready in \(secs(t))")
            return started.slot
        }
    }

    struct Started {
        let slot: SlotRecord
        let stats: [String: Any]
        let previewsError: Error?
        let notLoaded: String?
    }

    /// Puts the build in the slot, compiles the previews (from the sources as built with `asBuilt`) and starts the host.
    static func start(_ slot: SlotRecord, ws: Workspace, settings: Workspace.Settings, asBuilt: Bool = false) throws -> Started {
        let kitInApp = slot.kitInBuild
        // Fixtures from #Preview blocks and the App, compiled while the slot gets ready.
        let previewsBuilt = DispatchGroup()
        var previewsError: Error?
        var notLoaded: String?
        // Without the kit, every fixture is in this dylib.
        if ws.config.previews != false || !kitInApp {
            DispatchQueue.global().async(group: previewsBuilt) {
                do { try Previews.build(ws: ws, slot: slot, settings: settings, asBuilt: asBuilt) } catch { previewsError = error }
            }
        }
        let embedded = ws.config.embeddedBundles ?? true
        try Slots.prepare(slot, ws: ws, settings: settings, embedded: embedded)
        do {
            try Slots.install(slot, ws: ws)
        } catch where embedded {
            // An extension or watch app the slot can't sign for shouldn't block renders.
            Log.info("note: installing with app extensions and the watch app failed; retrying without them (\(error))")
            try Slots.prepare(slot, ws: ws, settings: settings, embedded: false)
            try Slots.install(slot, ws: ws)
        }
        let live = try Slots.launch(slot, idleMinutes: ws.idleMinutes)
        previewsBuilt.wait()
        // Without the kit, the host's fixtures are all in the previews dylib.
        if !kitInApp, let previewsError { throw SimlessError("the fixtures weren't built: \(previewsError)") }
        if let previewsError { Log.info("note: fixtures from #Preview blocks weren't built: \(previewsError)") }
        else { notLoaded = Previews.load(live) }
        let stats = live.stats() ?? [:]
        if !kitInApp, stats["patch"] as? Int ?? 0 == 0 {
            throw SimlessError("the host started, but its fixtures weren't loaded into it: \(notLoaded ?? "the host answered no load"); log: \(live.dir)/host.log")
        }
        // Last: a command that was stopped before this point leaves the work to the next one.
        try? FileManager.default.removeItem(atPath: pendingMarker(slot))
        return Started(slot: live, stats: stats, previewsError: previewsError, notLoaded: notLoaded)
    }
}
