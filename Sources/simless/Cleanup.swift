// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Changed in a modified version of abacusai/simless, see NOTICE.

import Foundation

/// simless cleans up after itself:
/// - every command first collects garbage left by worktrees that no longer exist
///   (agents delete their worktrees when done), or that haven't used simless
///   for two weeks: host, slot, the app's data container, build cache;
/// - crash reports of its hosts go after a day, and a test run starts with an
///   empty tmp in the app's container;
/// - hosts exit on their own after 30 idle minutes;
/// - only the newest few patches are kept; the shared compile cache is capped.
enum Cleanup {
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let keepPatches = 3
    static let compileCacheLimitGB = 8.0

    /// Fork: whether a process runs from the slot's folder, or a test run
    /// says it goes on in the slot's worktree. Such a slot is never cleaned up.
    static func isLive(_ slotID: String, worktree: String? = nil) -> Bool {
        Native.hasProcess(under: "\(Paths.slots)/\(slotID)") || worktree.map { w in Budget.running().contains { $0.worktree == w } } ?? false
    }

    /// Fork: removes the slot, unless a command uses it. Says so with `log` first. Whether it's gone.
    static func removeUnused(_ slot: SlotRecord, _ log: () -> Void = {}) throws -> Bool {
        try SlotLock.ifUnused(slot.slotID) { log(); try removeSlot(slot) }
    }

    /// Stops the host, unregisters the install, deletes the slot directory.
    static func removeSlot(_ slot: SlotRecord) throws {
        Slots.stop(slot)
        Slots.terminateAll(slot)   // test and UI-test hosts don't answer the render protocol
        try removeSlotDir(slot.dir)
    }

    private static func removeSlotDir(_ dir: String) throws {
        // Fork: never between another command's check of the app's record and its start.
        let lock = try SlotLock.changing((dir as NSString).lastPathComponent)
        defer { lock.unlock() }
        let installed = "\(dir)/Debug-iphoneos/.XCInstall"
        for app in (try? FileManager.default.contentsOfDirectory(atPath: installed)) ?? [] where app.hasSuffix(".app") {
            // Fork: its data container stays. Emptying it takes a start of the app, and that has no isolation.
            _ = try? Shell.run([lsregister, "-u", "\(installed)/\(app)"], useXcode: false)
        }
        // A native slot's data is its home folder (deleted with the slot) and its
        // preferences domains, which cfprefsd keeps in ~/Library/Preferences.
        if exists("\(dir)/Native") {
            let id = (dir as NSString).lastPathComponent
            Native.wipePreferences(slotID: id, deleteFiles: true)
            for app in (try? FileManager.default.contentsOfDirectory(atPath: "\(dir)/Native")) ?? [] where app.hasSuffix(".app") {
                _ = try? Shell.run([lsregister, "-u", "\(dir)/Native/\(app)"], useXcode: false)
            }
        }
        removeCrashReports(slotID: (dir as NSString).lastPathComponent, olderThan: 0)
        try? FileManager.default.removeItem(atPath: dir)
    }

    /// Crash reports macOS wrote for simless hosts (a slot's, or every slot's),
    /// older than `age` seconds.
    static func removeCrashReports(slotID: String? = nil, olderThan age: TimeInterval) {
        let dir = "\(Paths.home)/Library/Logs/DiagnosticReports"
        for file in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".ips") {
            let path = "\(dir)/\(file)"
            guard Date().timeIntervalSinceReferenceDate - mtime(path) > age,
                  let handle = FileHandle(forReadingAtPath: path) else { continue }
            let head = String(decoding: handle.readData(ofLength: 600), as: UTF8.self)
            try? handle.close()
            guard let r = head.range(of: #""bundleID":"([^"]+)""#, options: .regularExpression) else { continue }
            let id = head[r].dropFirst("\"bundleID\":\"".count).dropLast()
            let ours = slotID.map { id == $0 } ?? (id.range(of: #"\.simless\d+(-[a-z0-9]+)?$"#, options: .regularExpression) != nil)
            if ours { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    /// How long a worktree's .simless.json must stay missing before its slots
    /// and builds go. A build machine that re-extracts a project's sources on
    /// every sync (rm -rf, then untar) would otherwise lose them to another
    /// project's command running inside that window.
    static var missingGrace: TimeInterval { env("SIMLESS_GONE_MINUTES").map { $0 * 60 } ?? 600 }

    /// Days without a simless command after which a worktree's hosts, slots and builds go.
    static var unusedDays: Double { env("SIMLESS_UNUSED_DAYS") ?? 14 }

    private static func env(_ name: String) -> Double? { ProcessInfo.processInfo.environment[name].flatMap(Double.init) }

    /// Whether `worktree` has been gone (no .simless.json) for longer than the grace period.
    /// The first time it's seen missing is recorded in its build folder.
    static func goneForGood(_ worktree: String) -> Bool {
        let marker = "\(Paths.workDir(forWorktree: worktree))/missing-since"
        if exists("\(worktree)/\(Workspace.configName)") {
            try? FileManager.default.removeItem(atPath: marker)
            return false
        }
        if !exists(marker) {
            try? mkdirp((marker as NSString).deletingLastPathComponent)
            FileManager.default.createFile(atPath: marker, contents: nil)
            return false
        }
        return Date().timeIntervalSinceReferenceDate - mtime(marker) > missingGrace
    }

    /// Cheap enough to run on every invocation. Throws, with nothing deleted, when the state can't be read.
    static func collectGarbage() throws {
        try withLock("state") {
            let known = Set(try collectSlots().slots.map(\.slotID))
            // Crash reports of simless hosts, after a day.
            removeCrashReports(olderThan: 86_400)
            Native.removeOrphanPreferences(known: known)
        }
    }

    /// The part of `collectGarbage` inside simless's own cache; returns the state it leaves. Under the "state" lock.
    static func collectSlots() throws -> GlobalState {
        var state = try GlobalState.load()
        /// Removes these slots and their worktrees' builds, but no slot in use (and nothing of its worktree).
        func remove(_ slots: [SlotRecord], _ why: (SlotRecord) -> String) throws {
            for (worktree, group) in Dictionary(grouping: slots, by: \.worktree) where !group.contains(where: { isLive($0.slotID, worktree: worktree) }) {
                let work = Paths.workDir(forWorktree: worktree)
                guard let lock = holdBuilds(work) else { continue }
                defer { lock.unlock() }
                var removed: [String] = []
                for slot in group where try removeUnused(slot, { Log.step("cleaning up \(slot.slotID): \(why(slot))") }) { removed.append(slot.slotID) }
                state.slots.removeAll { removed.contains($0.slotID) }
                if !removed.isEmpty { try state.save() }
                if removed.count == group.count { try? FileManager.default.removeItem(atPath: work) }
            }
        }
        try remove(state.slots.filter { goneForGood($0.worktree) }) { "worktree \($0.worktree) no longer exists" }

        // Slot dirs no record points at (e.g. after a crash mid-`simless up`).
        let known = Set(state.slots.map(\.slotID))
        for dir in (try? FileManager.default.contentsOfDirectory(atPath: Paths.slots)) ?? [] where !known.contains(dir) && !isLive(dir) {
            _ = try SlotLock.ifUnused(dir) { try removeSlotDir("\(Paths.slots)/\(dir)") }
        }
        // Worktrees that exist but haven't used simless for two weeks: their
        // hosts, slots and builds go (`simless up` makes them again).
        try remove(state.slots.filter { slot in
            let work = Paths.workDir(forWorktree: slot.worktree)
            let used = exists("\(work)/last-used") ? mtime("\(work)/last-used") : mtime(work)
            return used > 0 && Date().timeIntervalSinceReferenceDate - used > unusedDays * 86_400
        }) { "\($0.worktree) hasn't used simless for \(Int(unusedDays)) days" }
        // Build caches of worktrees that no longer exist.
        let work = "\(Paths.cache)/work"
        let kept = Set(state.slots.map { Paths.workDir(forWorktree: $0.worktree) })
        for dir in (try? FileManager.default.contentsOfDirectory(atPath: work)) ?? [] where !kept.contains("\(work)/\(dir)") {
            let owner = try? String(contentsOfFile: "\(work)/\(dir)/worktree.txt", encoding: .utf8)
            // Unmarked and recent: possibly being created right now.
            let recent = Date().timeIntervalSinceReferenceDate - mtime("\(work)/\(dir)") < 1800
            if owner.map({ goneForGood($0) }) ?? !recent { removeBuilds("\(work)/\(dir)") }
        }
        return state
    }

    /// Fork: the lock of a worktree's build folder (`Workspace.withBuildFolder`), from the name of its folder in `work`.
    static func buildLock(_ workDir: String) -> FileLock? {
        let hash = (workDir as NSString).lastPathComponent.prefix { $0 != "-" }
        return FileLock(path: "\(Paths.locks)/build-\(hash).lock")
    }

    /// Fork: that lock, or nil when a command builds there or copies from the builds. Whoever removes a worktree's slots
    /// and builds takes it before the first slot goes: builds left without their slots would pass for current. It is
    /// never waited for, since the one who holds it may wait for the "state" lock.
    static func holdBuilds(_ workDir: String) -> FileLock? {
        guard let lock = buildLock(workDir), lock.tryExclusive() else { return nil }
        return lock
    }

    /// Fork: removes the builds of a worktree without slots, unless they're in use. Whether they're gone.
    @discardableResult
    static func removeBuilds(_ workDir: String) -> Bool {
        guard let lock = holdBuilds(workDir) else { return false }
        defer { lock.unlock() }
        try? FileManager.default.removeItem(atPath: workDir)
        return !exists(workDir)
    }

    /// Keeps the newest patches of this worktree (the newest one is re-applied on relaunch).
    static func prunePatches(ws: Workspace) {
        let dir = "\(ws.work)/patches"
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        let modules = files.filter { $0.hasSuffix(".dylib") }
            .sorted { mtime("\(dir)/\($0)") > mtime("\(dir)/\($1)") }
            .map { String($0.dropLast(".dylib".count)) }
        for old in modules.dropFirst(keepPatches) {
            for f in files where f == "\(old).dylib" || f.hasPrefix("\(old)_") || f == "\(old).json" {
                try? fm.removeItem(atPath: "\(dir)/\(f)")
            }
        }
    }

    /// Runs a build, and if it failed on a damaged compilation cache (an
    /// entry left half-written, by a full disk for one), clears the cache and
    /// builds once more. For a cache only the caller builds with (a worktree's
    /// own); the shared one is cleared by `Workspace.buildWithCompilationCache`.
    static func retryingPoisonedCache(_ cache: String, _ build: () throws -> Shell.Result) rethrows -> Shell.Result {
        let r = try build()
        guard r.code != 0, CompilationCache.isPoisoned(r.out) else { return r }
        Log.step("the compilation cache is damaged; clearing it and building again")
        trashAndRemove(cache)
        return try build()
    }

    /// Deletes a directory by renaming it away first, so a build starting meanwhile makes a new one and never meets a
    /// half-deleted tree. Returns the trash's path (gone by then).
    @discardableResult
    static func trashAndRemove(_ path: String) -> String? {
        guard exists(path) else { return nil }
        let trash = "\(path).trash-\(UUID().uuidString)"
        guard (try? FileManager.default.moveItem(atPath: path, toPath: trash)) != nil else { return nil }
        try? FileManager.default.removeItem(atPath: trash)
        return trash
    }

    /// Deletes the shared compilation cache, if no build is using it: with the exclusive lock, which it only tries for.
    /// Returns false (and says so) when a build holds the cache.
    @discardableResult
    static func removeSharedCache(path: String = CompilationCache.shared, lockPath: String = CompilationCache.sharedLock, why: String) -> Bool {
        guard exists(path) else { return true }
        guard let lock = FileLock(path: lockPath), lock.tryExclusive() else {
            Log.step("not clearing the shared compilation cache (\(why)): a build is using it")
            return false
        }
        defer { lock.unlock() }
        trashAndRemove(path)
        return true
    }

    /// Everything simless keeps, across worktrees, in GB: SIMLESS_DISK_LIMIT_GB,
    /// then the project's `diskLimitGB`, then 25.
    static func diskLimitGB(_ ws: Workspace? = nil) -> Double {
        env("SIMLESS_DISK_LIMIT_GB") ?? (ws ?? (try? Workspace.load()))?.config.diskLimitGB ?? 25
    }

    static func sizeGB(_ path: String) -> Double {
        guard exists(path), let out = try? Shell.run(["/usr/bin/du", "-sk", path], useXcode: false).out,
              let kb = Double(out.split(separator: "\t").first ?? "") else { return 0 }
        return kb / 1_048_576
    }

    /// Keeps the whole cache under the limit: the builds and slots of the
    /// worktrees that used simless least recently go first (`simless up` there
    /// makes them again), then the shared compilation cache. The current
    /// worktree's are kept.
    static func enforceDiskLimit(keeping current: Workspace) throws {
        let limit = diskLimitGB(current)
        var total = sizeGB(Paths.cache)
        guard total > limit else { return checked(totalCheckedMarker) }
        let work = "\(Paths.cache)/work"
        let dirs = ((try? FileManager.default.contentsOfDirectory(atPath: work)) ?? []).map { "\(work)/\($0)" }
            .filter { $0 != current.work && isOld($0) }
            .sorted { lastUsed($0) < lastUsed($1) }
        for dir in dirs where total > limit {
            func slots(_ state: GlobalState) -> [SlotRecord] { state.slots.filter { Paths.workDir(forWorktree: $0.worktree) == dir } }
            // Fork: measured before the lock, which every simless command waits for.
            let freed = sizeGB(dir) + slots(try GlobalState.load()).reduce(0) { $0 + sizeGB("\(Paths.slots)/\($1.slotID)") }
            try withLock("state") {
                var state = try GlobalState.load()
                let slots = slots(state)
                // Fork: a test longer than an hour leaves the folder's time old, so look at what runs too.
                guard isOld(dir), !slots.contains(where: { isLive($0.slotID, worktree: $0.worktree) }), let lock = holdBuilds(dir) else { return }
                defer { lock.unlock() }
                let owner = (try? String(contentsOfFile: "\(dir)/worktree.txt", encoding: .utf8)) ?? dir
                let removed = Set(try slots.filter { try removeUnused($0) }.map(\.slotID))
                state.slots.removeAll { removed.contains($0.slotID) }
                try state.save()
                guard removed.count == slots.count else { return }
                try? FileManager.default.removeItem(atPath: dir)
                guard !exists(dir) else { return }
                total -= freed
                Log.step(String(format: "disk: simless was over %.0f GB, freed %.1f GB of builds for %@ (used least recently)", limit, freed, owner))
            }
        }
        if total > limit {
            let freed = sizeGB(CompilationCache.shared)
            if removeSharedCache(why: "disk: over \(Int(limit)) GB") {
                Log.step(String(format: "disk: simless was over %.0f GB, cleared the shared compilation cache (%.1f GB)", limit, freed))
            }
        }
        // Also when it's still over: what is left was used in the last hour, or is in use.
        checked(totalCheckedMarker)
    }

    // MARK: - After tests

    /// Fork: measuring what simless keeps reads every file of it, most of a minute for 30 GB on a busy Mac. `simless up`
    /// does it every time. A test run that built leaves it to a process of its own, which no command waits for, at most
    /// once an hour, except that the first build in a worktree, which adds gigabytes, is always followed by a look at
    /// the total.
    static let sizeCheckInterval: TimeInterval = 3600
    static var totalCheckedMarker: String { "\(Paths.cache)/size-checked" }
    static func cacheCheckedMarker(_ ws: Workspace) -> String { "\(ws.work)/cache-size-checked" }

    /// Whether it's time to measure again. A time in the future counts as none.
    static func isCheckDue(_ marker: String) -> Bool {
        guard exists(marker) else { return true }
        return !(0..<sizeCheckInterval).contains(Date().timeIntervalSinceReferenceDate - mtime(marker))
    }

    static func checked(_ marker: String) { FileManager.default.createFile(atPath: marker, contents: nil) }

    /// What a test run built in this command: nothing, a build, or the worktree's first.
    enum TestBuild { case none, again, first }
    static let testBuild = Locked(TestBuild.none)

    /// The command that process runs, with the worktree's root and, after its first build, `--first`.
    static let sizeCheckCommand = "check-sizes"

    /// Starts the checks a test run put off, when one is due.
    static func checkSizesAfterTests(_ ws: Workspace, built: TestBuild = testBuild.value, start: ([String]) throws -> Void = startSizeCheck) {
        guard built != .none, built == .first || isCheckDue(cacheCheckedMarker(ws)) || isCheckDue(totalCheckedMarker) else { return }
        // The run has its result, so a failure here is only a note.
        do { try start([sizeCheckCommand, ws.root] + (built == .first ? ["--first"] : [])) } catch {
            Log.info("note: simless didn't measure its caches: \(error)")
        }
    }

    static var sizeCheckLog: String { "\(Paths.cache)/size-check.log" }

    private static func startSizeCheck(_ args: [String]) throws {
        guard let simless = Bundle.main.executableURL?.path else { throw SimlessError("simless's own file wasn't found") }
        try? FileManager.default.removeItem(atPath: sizeCheckLog)
        _ = try Native.spawn(simless, args: args, env: ProcessInfo.processInfo.environment, log: sizeCheckLog)
    }

    /// What that process does. One at a time: the next one finds that nothing is due any more, unless it is for a first build.
    static func checkSizes(_ ws: Workspace, afterFirstBuild: Bool, cap: (Workspace) -> Void = capCompileCache,
                           limit: (Workspace) throws -> Void = { try enforceDiskLimit(keeping: $0) }) throws {
        try withLock("size-check") {
            if isCheckDue(cacheCheckedMarker(ws)) { cap(ws) }
            if afterFirstBuild || isCheckDue(totalCheckedMarker) { try limit(ws) }
        }
    }

    /// Not used in the last hour: a session may be testing with one that was.
    private static func isOld(_ workDir: String) -> Bool { Date().timeIntervalSinceReferenceDate - lastUsed(workDir) > 3600 }

    private static func lastUsed(_ workDir: String) -> Double {
        exists("\(workDir)/last-used") ? mtime("\(workDir)/last-used") : mtime(workDir)
    }

    /// The compile caches only speed up first builds; drop them when large. The worktree's own goes before its build
    /// (nothing else builds with it), the shared one when no build holds it.
    static func capCompileCache(_ ws: Workspace) {
        // A delete cut short (the process killed mid-way) leaves its renamed trash behind.
        for path in [CompilationCache.shared, ws.worktreeCompilationCache] {
            let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasPrefix("\(name).trash-") {
                try? FileManager.default.removeItem(atPath: "\(dir)/\(f)")
            }
        }
        for (path, shared) in [(CompilationCache.shared, true), (ws.worktreeCompilationCache, false)] {
            guard exists(path), let out = try? Shell.run(["/usr/bin/du", "-sk", path], useXcode: false).out,
                  let kb = Double(out.split(separator: "\t").first ?? "") else { continue }
            guard kb / 1_048_576 > compileCacheLimitGB else { continue }
            let size = String(format: "%.1f GB", kb / 1_048_576)
            if shared {
                if removeSharedCache(why: "it is \(size)") { Log.step("shared compile cache is \(size); cleared it") }
            } else if let lock = buildLock(ws.work), lock.tryExclusive() {
                Log.step("compile cache is \(size); clearing it")
                trashAndRemove(path)
                lock.unlock()
            }
        }
        if exists(ws.work) { checked(cacheCheckedMarker(ws)) }
    }

    /// Generated build-variant files next to the user's project.
    static func removeGenerated(ws: Workspace) {
        let fm = FileManager.default
        for dir in Set([ws.root, ws.projectDir]) {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            where f.hasSuffix(".simless.xcodeproj") || f.hasSuffix(".simless.xctestplan") {
                try? fm.removeItem(atPath: "\(dir)/\(f)")
            }
        }
    }

    /// `simless clean`: this worktree. `simless clean --all`: everything simless created except
    /// the agent and the files in your repos (SimlessKit, fixtures, config).
    static func clean(all: Bool) throws {
        if all {
            let state = try GlobalState.load()
            // Fork: nothing goes while another session tests, and what every simless relies on stays.
            let busy = Set(Budget.running().map(\.worktree))
            if !busy.isEmpty { throw SimlessError("a test run is going on in \(busy.sorted().joined(separator: ", ")); simless deleted nothing") }
            for slot in state.slots where try !removeUnused(slot) {
                throw SimlessError("another simless command uses \(slot.slotID); wait for it, then run this again")
            }
            removeCrashReports(olderThan: 0)
            // Every worktree simless built for (slot records and build-cache owner
            // markers), so generated project variants go too.
            let work = "\(Paths.cache)/work"
            var worktrees = Set(state.slots.map(\.worktree))
            for dir in (try? FileManager.default.contentsOfDirectory(atPath: work)) ?? [] {
                if let owner = try? String(contentsOfFile: "\(work)/\(dir)/worktree.txt", encoding: .utf8) { worktrees.insert(owner) }
            }
            for root in worktrees where exists("\(root)/\(Workspace.configName)") {
                if let ws = try? Workspace.load(at: root) { removeGenerated(ws: ws) }
            }
            let fm = FileManager.default
            for item in (try? fm.contentsOfDirectory(atPath: Paths.cache)) ?? [] where item != "locks" && item != LaunchGuard.stopFileName {
                try? fm.removeItem(atPath: "\(Paths.cache)/\(item)")
            }
            print("removed all simless hosts, slots and caches (\(Paths.cache))")
        } else {
            try clean(try Workspace.load())
            print("removed this worktree's host, slot and build cache")
        }
    }

    static func clean(_ ws: Workspace) throws {
        guard let lock = holdBuilds(ws.work) else { throw SimlessError("another simless command builds here or copies this build's packages; wait for it, then run this again") }
        defer { lock.unlock() }
        let settings = try? ws.settings()
        // The render slot and its test and UI-test siblings.
        for slot in try GlobalState.load().slots where settings.map({ $0.bundleID == slot.bundleBase }) ?? false && slot.worktree == ws.root {
            guard try removeUnused(slot) else { throw SimlessError("another simless command uses \(slot.slotID); wait for it, then run this again") }
            try GlobalState.release(slot)
        }
        try? FileManager.default.removeItem(atPath: ws.work)
        removeGenerated(ws: ws)
    }
}
