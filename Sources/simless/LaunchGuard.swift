// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import CoreServices
import Foundation

/// UIKitSystem crashes when an app that starts has a LaunchServices record without a location, and that stops every
/// Mac Catalyst app. An isolated host can make such a record itself, so simless reads it back before every start.
enum LaunchGuard {
    static let service = "UIKitSystem"
    /// How long a crash counts as a new one for a start.
    static let pause = 150.0

    /// Throws when starting the slot's app could take the service down. From before the check
    /// until the host is up (`started`), no other command replaces or unregisters the app.
    static func check(_ slot: SlotRecord) throws {
        try begin()
        try hold(slot.slotID)
        do { try checkNow(slot) } catch { letGo(slot.slotID); throw error }
    }

    private static func checkNow(_ slot: SlotRecord) throws {
        do {
            try refuseAfterCrash(newestCrash(in: CrashReport.reportsDir), try Service.read())
        } catch let crash as Crash {
            leaveStopFile(crash.evidence)
            try refuseIfStopped()
        }
        try checkRecord(app: Native.app(slot), id: slot.slotID)
    }

    /// For a command that may start a host, before it does anything: throws when simless is
    /// stopped, and watches the service from here on.
    static func begin() throws {
        try refuseIfStopped()
        try watch()
    }

    // MARK: - LaunchServices

    /// Everything LaunchServices says about the app must be right: the record it finds, and those it doesn't.
    /// `verify` (its whole database, 1.3 s) runs once per installed app and command.
    static func checkRecord(app: String, id: String, register: (String) -> Void = register) throws {
        let installed = inode(app)
        if registered(id) == [real(app)], installed != nil, verified.value[app] == installed { return }
        verified.mutate { $0[app] = nil }
        if registered(id) != [real(app)] { register(app) }
        let found = registered(id)
        guard found == [real(app)] else {
            throw SimlessError("not starting \(id): LaunchServices has \(found.isEmpty ? "no usable record of it" : "it at \(found.joined(separator: " and "))"), "
                + "and must have only \(real(app)); starting it could stop every Mac Catalyst app on this Mac")
        }
        // A record without a location hides behind a good one: only the database itself shows it.
        var all = try Records.paths(of: id)
        for path in all where path == cutPath(app) && !exists(path) {
            Log.debug("removing the record of \(id) at \(path), which has no location")
            _ = try Shell.run([Cleanup.lsregister, "-u", path], useXcode: false)
        }
        if all.contains(where: { real($0) != real(app) }) { all = try Records.paths(of: id) }
        guard all.map(real) == [real(app)], registered(id) == [real(app)] else {
            throw SimlessError("not starting \(id): LaunchServices has \(all.isEmpty ? "no record of it" : "records of it at \(all.joined(separator: " and "))"), "
                + "and must have only \(real(app)); starting it could stop every Mac Catalyst app on this Mac")
        }
        verified.mutate { $0[app] = installed }
    }

    /// The apps whose records this command found right, with the folder's inode: a new install is a new one.
    private static let verified = Locked<[String: UInt64]>([:])

    private static func inode(_ path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }

    /// What macOS stores for `<slots>/<slot>/Native/App.app` when it can't read the folders above the slot. It's
    /// simless's own record: this slot's id at this slot's path, only without the start. No other is ever removed.
    static func cutPath(_ app: String) -> String? {
        let parts = app.split(separator: "/").suffix(3)
        return parts.count == 3 && parts.dropFirst().first == "Native" && app.hasSuffix(".app") ? "/" + parts.joined(separator: "/") : nil
    }

    enum Records {
        /// Every path LaunchServices's database has for this id, also those no lookup returns.
        static func paths(of id: String) throws -> [String] {
            let r = try Shell.run([Cleanup.lsregister, "-dump", "Bundle"], useXcode: false)
            let all = parse(r.out)
            // Every Mac has hundreds: fewer means that the dump was cut short or its form changed.
            guard r.code == 0, all.count > 20 else { throw SimlessError("not starting \(id): can't read LaunchServices's records (lsregister -dump: code \(r.code), \(all.count) records)") }
            return all.filter { $0.id == id }.map(\.path)
        }

        /// Blocks between lines of dashes, each with `path: <path> (0x<id>)` and `identifier: <id>`.
        static func parse(_ dump: String) -> [(id: String, path: String)] {
            var all: [(String, String)] = [], id = "", path = ""
            func close() { if !id.isEmpty { all.append((id, path)) }; id = ""; path = "" }
            for line in dump.split(separator: "\n") {
                if line.hasPrefix("-----") { close(); continue }
                func value(_ key: String) -> String? { line.hasPrefix(key) ? line.dropFirst(key.count).trimmingCharacters(in: .whitespaces) : nil }
                func bare(_ s: String) -> String { s.replacingOccurrences(of: #" \(0x[0-9a-f]+\)$"#, with: "", options: .regularExpression) }
                if id.isEmpty, let v = value("identifier:") { id = bare(v) }
                if path.isEmpty, let v = value("path:") { path = bare(v) }
            }
            close()
            return all
        }
    }

    static func register(_ app: String) {
        verified.mutate { $0[app] = nil }
        _ = try? Shell.run([Cleanup.lsregister, "-f", app], useXcode: false)
    }

    /// Where LaunchServices has apps with this id. A record without a location isn't among them.
    static func registered(_ id: String) -> [String] {
        let urls = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] ?? []
        return urls.map { real($0.path) }
    }

    private static func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    // MARK: - While a host starts

    /// A start this command is in the middle of: the slot's lock, and which start it is.
    private struct Start { let lock: FileLock, number: Int; var pid: pid_t? }
    private static let starting = Locked<[String: Start]>([:])
    private static let count = Locked(0)
    /// A host answers before macOS has shown its first screen, so it counts as started this much later.
    static let settling = 2.0
    /// How long a host may take to answer.
    static let startLimit = 60.0
    /// Hosts that this command started and that didn't answer in time.
    private static let stuck = Locked<[(slot: SlotRecord, pid: pid_t, answers: () -> Bool)]>([])

    /// Takes the slot's lock, or keeps it for another start of the same slot by this command.
    @discardableResult
    static func hold(_ slotID: String, pid: pid_t? = nil) throws -> Int {
        var number = 0
        count.mutate { $0 += 1; number = $0 }
        var kept = false
        func keep() { starting.mutate { if let s = $0[slotID] { $0[slotID] = Start(lock: s.lock, number: number, pid: pid); kept = true } } }
        keep()
        if kept { return number }
        let lock = try SlotLock.changing(slotID)
        starting.mutate { $0[slotID] = Start(lock: lock, number: number, pid: pid) }
        return number
    }

    /// Ends the hold: any, or only that start's.
    static func letGo(_ slotID: String, number: Int? = nil) {
        starting.mutate {
            guard let s = $0[slotID], number == nil || s.number == number else { return }
            s.lock.unlock()
            $0[slotID] = nil
        }
    }

    /// The host runs: keeps the slot's lock, and this command (`linger`), until it's up, it has ended or `limit` seconds passed.
    static func started(_ slot: SlotRecord, pid: pid_t, limit: Double = startLimit, answers: @escaping () -> Bool) throws {
        let slotID = slot.slotID
        let number = try hold(slotID, pid: pid)
        _ = lingers
        Thread.detachNewThread {
            let start = now()
            var up: Double?
            while now() - start < limit, starting.value[slotID]?.number == number, Native.info(pid) != nil {
                if up == nil, answers() { up = now() }
                if let up, now() - up > settling { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            if up == nil, now() - start >= limit { stuck.mutate { $0.append((slot, pid, answers)) } }
            letGo(slotID, number: number)
        }
    }

    /// A command that is done still watches the service until the hosts it started are up: a bad start takes it down then.
    /// Nobody would watch a host that hasn't answered by then, so that one is stopped.
    private static let lingers: Void = { atexit { LaunchGuard.linger() } }()

    static func linger() {
        fflush(nil)
        // Each start ends by its own limit.
        while starting.value.values.contains(where: { $0.pid != nil }) { Thread.sleep(forTimeInterval: 0.05) }
        for host in stuck.value where Native.isApp(host.pid, of: host.slot) && !host.answers() {
            kill(host.pid, SIGKILL)
            Log.info("note: stopped \(host.slot.slotID), which didn't answer in time after its start")
        }
        stuck.mutate { $0 = [] }
    }

    // MARK: - The service

    /// What launchd says about the service. Only ever read.
    struct Service: Equatable {
        var runs = 0, pid: pid_t = 0, signal = 0, successiveCrashes = 0, waiting = false
        /// How often it has ended.
        var ends: Int { runs - (pid > 0 ? 1 : 0) }

        /// SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGBUS, SIGSEGV, SIGSYS. macOS stopping an idle service leaves none of them.
        var endedInACrash: Bool { [4, 5, 6, 8, 10, 11, 12].contains(signal) }

        /// Whether it crashed since `old`. An old crash alone, or an idle stop, is none.
        func crashed(since old: Service) -> Bool {
            // Fewer: launchd loaded the service anew and counts from the start.
            let before = runs < old.runs ? Service() : old
            return ends > before.ends && (endedInACrash || successiveCrashes > before.successiveCrashes)
        }

        /// The service's own lines of `launchctl print`: one tab in, before or after its nested blocks.
        static func parse(_ text: String) -> Service? {
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") where line.hasPrefix("\t") && !line.hasPrefix("\t\t") {
                guard let eq = line.range(of: " = ") else { continue }
                values[line[..<eq.lowerBound].trimmingCharacters(in: .whitespaces)] = String(line[eq.upperBound...])
            }
            guard let state = values["state"], let runs = values["runs"].flatMap(Int.init) else { return nil }
            var s = Service()
            s.runs = runs
            s.pid = values["pid"].flatMap(pid_t.init) ?? 0
            s.successiveCrashes = values["successive crashes"].flatMap(Int.init) ?? 0
            // "Trace/BPT trap: 5"
            s.signal = values["last terminating signal"]?.split(separator: ":").last.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 0
            s.waiting = state.contains("scheduled")
            return s
        }

        static func read() throws -> Service {
            let r = try Shell.run(["/bin/launchctl", "print", "gui/\(getuid())/com.apple.uikitsystemapp"], useXcode: false)
            guard r.code == 0, let s = parse(r.out) else {
                throw SimlessError("can't read the state of macOS's \(service), which every Mac Catalyst app needs, so simless starts no host: \(r.out.prefix(200))")
            }
            return s
        }
    }

    struct Crash: Error { let evidence: String }

    /// Throws a `Crash` when the service crashed lately, or waits after one for launchd to start it again.
    static func refuseAfterCrash(_ report: (path: String, date: Date)?, _ state: Service, started: (pid_t) -> Date? = startDate) throws {
        if let report, Date().timeIntervalSince(report.date) < pause { throw Crash(evidence: "crash report \(report.path)") }
        guard state.endedInACrash else { return }
        if state.waiting { throw Crash(evidence: "signal \(state.signal) after \(state.runs) runs, and launchd waits before it starts it again") }
        if state.pid > 0, let date = started(state.pid), Date().timeIntervalSince(date) < pause {
            throw Crash(evidence: "signal \(state.signal), and launchd started it again at \(date.formatted(date: .omitted, time: .standard))")
        }
    }

    /// When a process that still runs started.
    static func startDate(_ pid: pid_t) -> Date? {
        Native.info(pid).map { Date(timeIntervalSince1970: Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1e6) }
    }

    // MARK: - The stop file

    /// While this file is there, no simless of this Mac's user starts a host, and those that run stop theirs.
    /// A person removes it. No simless command does, `clean --all` included.
    static let stopFileName = "STOPPED"
    static var stopFile: String { "\(Paths.cache)/\(stopFileName)" }

    /// Also when the file can't be looked at.
    static var isStopped: Bool { isThere(stopFile) }

    private static func isThere(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
    }

    static func refuseIfStopped() throws {
        guard isStopped else { return }
        let why = (try? String(contentsOfFile: stopFile, encoding: .utf8)) ?? "(can't read \(stopFile))"
        throw SimlessError("simless is stopped and starts no host.\n\(why)")
    }

    /// Never over one that is there: the first crash is the one to look into.
    static func leaveStopFile(_ evidence: String) {
        let text = """
            \(Date().formatted(.iso8601)): macOS's \(service) service crashed (\(evidence)).
            Every Mac Catalyst app on this Mac needs it, so every simless stopped its hosts and starts no new ones.
            A person must look at this; simless never removes this file. In this order:
            1. Find the cause: the newest \(CrashReport.reportsDir)/\(service)-*.ips, and records without a full path in
               \(Cleanup.lsregister) -dump Bundle | grep 'path: */[^/]*/Native/'
            2. See that the service runs, or isn't needed now, and doesn't crash again within some minutes:
               launchctl print gui/\(getuid())/com.apple.uikitsystemapp | grep -E 'state|runs|pid|signal'
            3. Let simless start hosts again: rm '\(stopFile)'

            """
        try? mkdirp(Paths.cache)
        // Whole or not at all, and only when there is none.
        let tmp = "\(stopFile).\(UUID().uuidString)"
        try? text.write(toFile: tmp, atomically: false, encoding: .utf8)
        if link(tmp, stopFile) != 0, errno != EEXIST {
            let fd = open(stopFile, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 { close(fd) } else if errno != EEXIST { Log.info("could not write \(stopFile): \(String(cString: strerror(errno)))") }
        }
        unlink(tmp)
    }

    // MARK: - UI test runner

    /// The test runner's sandbox can't read the record, so it asks here (Templates/XCUI): `<n>.ask` in `dir`, and an
    /// empty `<n>.answer` means yes. Empty asks "may I start the app?", a process id "is this app in its sandbox?".
    final class Desk {
        let dir: String
        private let slotID: String
        private let closed = Locked(false)

        init(dir: String, slot: SlotRecord) throws {
            self.dir = dir
            slotID = slot.slotID
            try? FileManager.default.removeItem(atPath: dir)
            try mkdirp(dir)
            let folder = try SharedFolder((dir as NSString).deletingLastPathComponent, (dir as NSString).lastPathComponent)
            Thread.detachNewThread { [closed] in
                while !closed.value {
                    for name in folder.names() where name.hasSuffix(".ask") {
                        let question = folder.read(name, limit: 32)
                        folder.remove(name)
                        var answer = ""
                        do { try Self.reply(question ?? "?", slot) } catch { answer = "\(error)" }
                        try? folder.write("\(name.dropLast(4)).answer", Data(answer.utf8))
                    }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
        }

        private static func reply(_ question: String, _ slot: SlotRecord) throws {
            if question.isEmpty {
                guard exists(RuntimeHost.runtime(slot)) else {
                    throw SimlessError("not starting \(slot.slotID): \(RuntimeHost.runtime(slot)), which isolates it, is missing; run `simless up`")
                }
                try check(slot)
            } else {
                guard let pid = pid_t(question) else { throw SimlessError("simless doesn't know what the test runner asks") }
                do { try Protection.require(pid, of: slot); try refuseIfStopped() } catch { letGo(slot.slotID); throw error }
                try started(slot, pid: pid) { slot.answers }
            }
        }

        /// The runner has ended, so a start it asked for and never made won't come.
        func close() {
            closed.mutate { $0 = true }
            if let s = starting.value[slotID], s.pid == nil { letGo(slotID, number: s.number) }
        }
    }

    // MARK: - Watch

    private static let watching = Locked(false)

    /// While simless runs: at the first crash of the service, or a stop file another simless left,
    /// stops every simless host on this Mac and this command.
    private static func watch() throws {
        guard !watching.value else { return }
        let watcher = try Watcher()
        var first = false
        watching.mutate { first = !$0; $0 = true }
        guard first else { return }
        Thread.detachNewThread {
            while true {
                if let why = watcher.look() {
                    if case .blind(let error) = why {
                        // No crash is known, so other sessions' hosts and the stop file are left alone. No host starts
                        // meanwhile: a start needs the same answer.
                        _ = Native.killOwn()
                        Log.info("STOPPED: simless can't see whether macOS's \(service) crashed, so it stopped the hosts of this command: \(error)")
                        fflush(nil)
                        _exit(70)
                    }
                    // First the file, so that nobody starts a host while they go.
                    if let evidence = why.crash { leaveStopFile(evidence) }
                    let left = Native.killEverything()
                    Log.info("STOPPED: simless stopped all its hosts\(left.isEmpty ? "" : " but these processes: \(left)").\n"
                        + ((try? String(contentsOfFile: stopFile, encoding: .utf8)) ?? why.crash ?? stopFile))
                    fflush(nil)
                    _exit(70)
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    /// Why simless stops: a crash, the stop file that is there already, or no answer from launchd about the service.
    enum Stop {
        case crash(String), stopFile, blind(String)
        var crash: String? { if case .crash(let evidence) = self { return evidence }; return nil }
    }

    /// Looks for a new crash. Cheap enough for twice a second: launchctl runs only when the service's process is gone.
    final class Watcher {
        private let reports: String, stopFile = LaunchGuard.stopFile, since = Date(), read: () throws -> Service, started: (pid_t) -> Date?
        private var known: Service, start: Date?, skip = false, failures = 0
        /// So many failures of launchctl in a row, some seconds, end the watch.
        static let patience = 5

        init(reports: String = CrashReport.reportsDir, read: @escaping () throws -> Service = Service.read,
             started: @escaping (pid_t) -> Date? = startDate) throws {
            self.reports = reports; self.read = read; self.started = started
            known = try read()
            start = started(known.pid)
        }

        /// Why to stop, or nil.
        func look() -> Stop? {
            if isThere(stopFile) { return .stopFile }
            if let report = newestCrash(in: reports), report.date > since { return .crash("crash report \(report.path)") }
            if let start, started(known.pid) == start { return nil }
            // It doesn't run, which is fine while nothing needs it. Then once a second.
            skip.toggle()
            guard skip || start != nil || failures > 0 else { return nil }
            let new: Service
            do { new = try read() } catch {
                failures += 1
                Log.info("note: \(error) (\(failures) of \(Self.patience))")
                return failures >= Self.patience ? .blind("\(error)") : nil
            }
            failures = 0
            defer { known = new; start = started(new.pid) }
            return new.crashed(since: known) ? .crash("signal \(new.signal), \(new.ends) ends, \(known.ends) before") : nil
        }
    }

    static func newestCrash(in dir: String) -> (path: String, date: Date)? {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix("\(service)-") && $0.hasSuffix(".ips") }
            .compactMap { name in
                let path = "\(dir)/\(name)"
                return ((try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date).map { (path, $0) }
            }
            .max { $0.date < $1.date }
    }
}
