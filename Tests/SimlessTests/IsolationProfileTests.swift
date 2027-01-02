// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// What the sandbox of an isolated host lets through, tried with sandbox-exec: no host starts here.
/// Each refusal is compared with the same call outside the sandbox.
final class IsolationProfileTests: XCTestCase {
    private var id = "", dir = "", slot = "", port = 50999

    override func setUpWithError() throws {
        id = "com.example.simless-isolation-" + UUID().uuidString.prefix(8).lowercased()
        // In the home folder, as real slots are.
        dir = "\(Paths.home)/Library/Caches/\(id)"
        slot = "\(dir)/slot"
        for sub in ["slot/home/Library", "slot/Native", "artifacts", "other"] { try mkdirp("\(dir)/\(sub)") }
        try "original".write(toFile: "\(slot)/SimlessRuntime.dylib", atomically: true, encoding: .utf8)
        try "secret".write(toFile: "\(dir)/other/file", atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        _ = try? Shell.run([Cleanup.lsregister, "-u", "\(slot)/Native/Dummy.app"], useXcode: false)
        for domain in [id, id + ".suite.a", id + "-test"] {
            _ = try? Shell.run(["/usr/bin/defaults", "delete", domain], useXcode: false)
            try? FileManager.default.removeItem(atPath: "\(Paths.home)/Library/Preferences/\(domain).plist")
        }
        try? FileManager.default.removeItem(atPath: dir)
    }

    private var env: [String: String] {
        ["SIMLESS_ISOLATE_SLOT": slot, "SIMLESS_ISOLATE_USER_HOME": Paths.home, "SIMLESS_ISOLATE_PORT": String(port), "SIMLESS_SLOT_ID": id]
    }

    private func host() throws -> String { try XCTUnwrap(IsolationProfile.make(env: env)) }

    private func runner() -> String {
        UITestEngine.Worker.runnerProfile(Dictionary(uniqueKeysWithValues: env.map { ("SIMLESS_HOST_ENV_" + $0.key, $0.value) }), artifacts: "\(dir)/artifacts")
    }

    private func run(_ profile: String?, _ command: String...) throws -> (ok: Bool, out: String) {
        let r = try Shell.run((profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + command, useXcode: false)
        return (r.code == 0, r.out)
    }

    /// Makes and removes a new file.
    private func canCreate(_ path: String, _ profile: String?) throws -> Bool {
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertFalse(exists(path))
        return try run(profile, "/usr/bin/touch", path).ok
    }

    /// Only opens the file.
    private func canRead(_ path: String, _ profile: String?) throws -> Bool { try run(profile, "/bin/sh", "-c", ": < \"$0\"", path).ok }

    // MARK: Files

    func testAHostWritesNowhereElseOnTheMac() throws {
        let name = "simless-isolation-\(UUID().uuidString)"
        let outside = ["/private/var/tmp/\(name)", "/Users/Shared/\(name)", "/private/tmp/\(name)", NSTemporaryDirectory() + name, "\(dir)/\(name)"]
        for path in outside {
            XCTAssertTrue(try canCreate(path, nil), path)   // the user could
            XCTAssertFalse(try canCreate(path, host()), path)
            XCTAssertFalse(try canCreate(path, runner()), path)
        }
        for profile in [try host(), runner()] {
            XCTAssertTrue(try canCreate("\(slot)/home/Library/new", profile))
            XCTAssertTrue(try run(profile, "/bin/sh", "-c", "echo x > /dev/null").ok)
        }
        XCTAssertFalse(try canCreate("\(dir)/artifacts/new", host()))
        XCTAssertTrue(try canCreate("\(dir)/artifacts/new", runner()))
    }

    /// The app and the runtime that isolates the next host are in the slot too.
    func testOfItsSlotAHostWritesOnlyItsHomeAndItsSocket() throws {
        for path in ["\(slot)/new", "\(slot)/Native/new", "\(slot)/host.log"] {
            XCTAssertFalse(try canCreate(path, host()), path)
            XCTAssertFalse(try canCreate(path, runner()), path)
        }
        for profile in [try host(), runner()] {
            XCTAssertFalse(try run(profile, "/bin/sh", "-c", "echo changed >> '\(slot)/SimlessRuntime.dylib'").ok)
            XCTAssertFalse(try run(profile, "/bin/mv", "\(slot)/SimlessRuntime.dylib", "\(slot)/home/taken").ok)
            XCTAssertTrue(try canCreate("\(slot)/host.sock", profile))
        }
        XCTAssertEqual(try String(contentsOfFile: "\(slot)/SimlessRuntime.dylib", encoding: .utf8), "original")
    }

    func testAHostWritesTheCoverageFolderSimlessNamed() throws {
        XCTAssertFalse(try canCreate("\(dir)/other/new", host()))
        let profile = try XCTUnwrap(IsolationProfile.make(env: env.merging(["LLVM_PROFILE_FILE": "\(dir)/other/%p.profraw"]) { $1 }))
        XCTAssertTrue(try canCreate("\(dir)/other/new", profile))
    }

    func testAHostReadsNoTemporaryFolderAndNothingElseInTheHome() throws {
        let name = "simless-isolation-\(UUID().uuidString)"
        for path in ["/private/tmp/\(name)", NSTemporaryDirectory() + name, "\(dir)/other/file"] {
            defer { if !path.hasPrefix(dir) { try? FileManager.default.removeItem(atPath: path) } }
            if !path.hasPrefix(dir) { try "secret".write(toFile: path, atomically: true, encoding: .utf8) }
            XCTAssertTrue(try canRead(path, nil), path)
            for profile in [try host(), runner()] { XCTAssertFalse(try canRead(path, profile), path) }
        }
        XCTAssertFalse(try run(host(), "/bin/ls", Paths.home).ok)
        XCTAssertTrue(try canRead("\(slot)/SimlessRuntime.dylib", host()))
        let readable = try XCTUnwrap(IsolationProfile.make(env: env.merging(["SIMLESS_ISOLATE_READ": "\(dir)/none\n\(dir)/other"]) { $1 }))
        XCTAssertTrue(try canRead("\(dir)/other/file", readable))
    }

    /// Only the chosen Xcode, and only when it is in the home folder: elsewhere a host can read it already.
    func testAHostReadsAnXcodeInTheHome() throws {
        let contents = "\(dir)/other/Xcode.app/Contents"
        try mkdirp("\(contents)/Developer")
        try "framework".write(toFile: "\(contents)/Developer/XCTest", atomically: true, encoding: .utf8)
        XCTAssertEqual(Native.xcode(developerDir: "\(contents)/Developer"), [contents])
        XCTAssertEqual(Native.xcode(developerDir: "/Applications/Xcode.app/Contents/Developer"), [])
        XCTAssertEqual(Native.xcode(developerDir: Paths.home), [])
        let profile = try XCTUnwrap(IsolationProfile.make(env: env.merging(["SIMLESS_ISOLATE_READ": contents]) { $1 }))
        XCTAssertTrue(try canRead("\(contents)/Developer/XCTest", profile))
        XCTAssertFalse(try canRead("\(dir)/other/file", profile))
        XCTAssertFalse(try canRead("\(contents)/Developer/XCTest", host()))
    }

    // MARK: LaunchServices

    /// With the folders above the slot hidden, macOS cut the path: `/slot/Native/Dummy.app`.
    func testAnAppsFullPathResolvesInTheSandbox() throws {
        for profile in [try host(), runner()] {
            XCTAssertEqual(try run(profile, "/bin/realpath", "\(slot)/Native").out, "\(slot)/Native\n")
        }
    }

    func testAHostCannotRegisterItsApp() throws {
        let app = "\(slot)/Native/Dummy.app"
        try mkdirp("\(app)/Contents/MacOS")
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: "\(app)/Contents/MacOS/Dummy")
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Dummy", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(fileURLWithPath: "\(app)/Contents/Info.plist"))
        for profile in [try host(), runner()] {
            let r = try run(profile, Cleanup.lsregister, "-f", app)
            XCTAssertFalse(r.ok)
            XCTAssertTrue(r.out.contains("-10822"), r.out)   // kLSServerCommunicationErr
            XCTAssertEqual(LaunchGuard.registered(id), [])
        }
        let dump = try run(nil, Cleanup.lsregister, "-dump").out
        XCTAssertFalse(dump.contains(id), "a record was made, without a usable path")
        LaunchGuard.register(app)
        XCTAssertEqual(LaunchGuard.registered(id), [app])
    }

    // MARK: Preferences

    func testAHostSavesPreferencesOnlyUnderItsSlot() throws {
        func saves(_ domain: String, _ profile: String?) throws -> Bool {
            _ = try run(profile, "/usr/bin/defaults", "write", domain, "probe", "1")
            defer { _ = try? Shell.run(["/usr/bin/defaults", "delete", domain], useXcode: false) }
            return try run(nil, "/usr/bin/defaults", "read", domain, "probe").ok
        }
        // Another slot's name can start with this one's: "<id>-test".
        XCTAssertTrue(try saves(id + "-test", nil))
        for profile in [try host(), runner()] {
            XCTAssertTrue(try saves(id, profile))
            XCTAssertTrue(try saves(id + ".suite.a", profile))
            XCTAssertFalse(try saves(id + "-test", profile))
        }
        // The settings of the Mac and of other apps: only asked about, never written.
        XCTAssertEqual(try ask(host(), "user-preference-write", 6, id, "kCFPreferencesAnyApplication", "com.apple.finder", "com.apple.Accessibility"), [0, 1, 1, 1])
    }

    // MARK: Network and services

    func testAHostConnectsOnlyToItsOwnPortAndSocket() throws {
        // Sockets that a program left behind: outside the sandbox nobody answers on them.
        try leaveSocket("host.sock", in: slot)
        try leaveSocket("other.sock", in: dir)
        XCTAssertEqual(try connect(nil, "/private/var/run/mDNSResponder", "\(dir)/other.sock"), [0, ECONNREFUSED])
        for profile in [try host(), runner()] {
            XCTAssertEqual(try connect(profile, "/private/var/run/mDNSResponder", "\(dir)/other.sock"), [EPERM, EPERM])
            // TEST-NET-1 is never routed, so nothing is sent out.
            for (address, other) in [("127.0.0.1", port + 1), ("192.0.2.1", 443), ("192.0.2.1", port)] {
                XCTAssertTrue(try run(profile, "/usr/bin/nc", "-v", "-z", "-G", "3", address, String(other)).out.contains("Operation not permitted"), "\(address):\(other)")
            }
            // Nobody listens on the slot's port and socket here: refused by them, not by the sandbox.
            XCTAssertFalse(try run(profile, "/usr/bin/nc", "-v", "-z", "-G", "3", "127.0.0.1", String(port)).out.contains("Operation not permitted"))
            XCTAssertEqual(try connect(profile, "\(slot)/host.sock"), [ECONNREFUSED])
        }
    }

    func testServicesThatWouldActForTheHostAreDenied() throws {
        let names = ["com.apple.lsd.modifydb", "com.apple.cloudd", "com.apple.apsd", "com.apple.bird", "com.apple.nsurlsessiond", "com.apple.pasteboard.1"]
        XCTAssertEqual(try ask(nil, "mach-lookup", 2, names), names.map { _ in 0 })
        for profile in [try host(), runner()] {
            XCTAssertEqual(try ask(profile, "mach-lookup", 2, names), names.map { _ in 1 })
            // What every app needs to find itself.
            XCTAssertEqual(try ask(profile, "mach-lookup", 2, "com.apple.lsd.mapdb"), [0])
            for operation in ["appleevent-send", "job-creation", "lsopen"] { XCTAssertEqual(try ask(profile, operation, 0, ""), [1], operation) }
        }
        XCTAssertEqual(try ask(nil, "appleevent-send", 0, ""), [0])
    }

    /// Signal 0 only asks whether a signal may be sent.
    func testAHostSignalsOnlyItsOwnProcesses() throws {
        func idle(_ command: [String]) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: command[0])
            p.arguments = Array(command.dropFirst())
            try p.run()
            return p
        }
        let wait = ["/usr/bin/tail", "-f", "/dev/null"]
        let outside = try idle(wait)
        defer { outside.terminate() }
        // Another host: a sandbox of its own, here even with the same text.
        let neighbor = try idle(["/usr/bin/sandbox-exec", "-p", host()] + wait)
        defer { neighbor.terminate() }
        let script = """
            try() { if kill -0 "$2" 2>/dev/null; then echo "$1 yes"; else echo "$1 no"; fi; }
            try outside $0; try neighbor $1; try self $$
            /usr/bin/tail -f /dev/null & child=$!
            try child $child; kill $child
            orphan=$(/bin/sh -c '/usr/bin/tail -f /dev/null >/dev/null 2>&1 & echo $!')
            try orphan $orphan; kill $orphan
            """
        func answers(_ profile: String?) throws -> [String] {
            try run(profile, "/bin/sh", "-c", script, String(outside.processIdentifier), String(neighbor.processIdentifier)).out
                .split(separator: "\n").map(String.init).filter { $0.hasSuffix(" yes") || $0.hasSuffix(" no") }
        }
        XCTAssertEqual(try answers(nil), ["outside yes", "neighbor yes", "self yes", "child yes", "orphan yes"])
        for profile in [try host(), runner()] {
            XCTAssertEqual(try answers(profile), ["outside no", "neighbor no", "self yes", "child yes", "orphan yes"])
        }
    }

    // MARK: Whose sandbox

    /// A UI host skips its own sandbox only inside its runner's, not inside any other.
    func testOnlyTheSlotsOwnSandboxCounts() throws {
        let marker = [IsolationProfile.marker(id), IsolationProfile.marker("none")]
        func holds(_ profile: String?) throws -> Bool { try run(profile, tool(), "marker", marker[0], marker[1]).out == "1\n" }
        XCTAssertTrue(try holds(host()))
        XCTAssertTrue(try holds(runner()))
        XCTAssertFalse(try holds(nil))
        XCTAssertFalse(try holds("(version 1)(allow default)"))
        XCTAssertFalse(try holds("(version 1)(allow default)(deny mach-lookup)"))
        let other = try XCTUnwrap(IsolationProfile.make(env: env.merging(["SIMLESS_SLOT_ID": id + "-ui2"]) { $1 }))
        XCTAssertFalse(try holds(other))
    }

    func testAProfileIsMadeOnlyForAKnownSlot() {
        XCTAssertNil(IsolationProfile.make(env: ["SIMLESS_SLOT_ID": id]))
        XCTAssertNil(IsolationProfile.make(env: ["SIMLESS_ISOLATE_SLOT": slot]))
        XCTAssertEqual(UITestEngine.Worker.runnerProfile([:], artifacts: dir), "(version 1)(deny default)")
    }

    // MARK: Asking the kernel

    /// Runtime/isolation.c, with a main that prints its answer, sandbox_check's (0 allowed, 1 denied), or what
    /// connecting to a Unix socket gave (0 or errno; nothing is sent).
    private func tool() throws -> String {
        let program = "\(slot)/home/ask"
        if exists(program) { return program }
        try """
            #include <stdio.h>
            #include <stdlib.h>
            #include <string.h>
            #include <errno.h>
            #include <sys/socket.h>
            #include <sys/un.h>
            #include <unistd.h>
            extern int sandbox_check(pid_t pid, const char *operation, int type, ...);
            extern const int SANDBOX_CHECK_NO_REPORT;
            int simless_sandbox_has_marker(const char *marker, const char *control);
            int main(int count, char **args) {
                if (!strcmp(args[1], "marker")) { printf("%d\\n", simless_sandbox_has_marker(args[2], args[3])); return 0; }
                if (!strcmp(args[1], "connect")) {
                    for (int i = 2; i < count; i++) {
                        struct sockaddr_un to = { .sun_family = AF_UNIX };
                        strlcpy(to.sun_path, args[i], sizeof to.sun_path);
                        printf("%d\\n", connect(socket(AF_UNIX, SOCK_STREAM, 0), (struct sockaddr *)&to, sizeof to) ? errno : 0);
                    }
                    return 0;
                }
                int type = atoi(args[2]);
                for (int i = 3; i < count; i++)
                    printf("%d\\n", type ? sandbox_check(getpid(), args[1], type | SANDBOX_CHECK_NO_REPORT, args[i]) : sandbox_check(getpid(), args[1], 0));
            }
            """.write(toFile: "\(dir)/ask.c", atomically: true, encoding: .utf8)
        try Shell.check(["xcrun", "clang", "-w", "-o", program, "\(dir)/ask.c", "\(Paths.toolRoot)/Runtime/isolation.c"])
        return program
    }

    private func connect(_ profile: String?, _ paths: String...) throws -> [Int32] {
        let r = try Shell.run((profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + [tool(), "connect"] + paths, useXcode: false)
        return r.out.split(separator: "\n").compactMap { Int32($0) }
    }

    /// A Unix socket nobody listens on any more.
    private func leaveSocket(_ name: String, in folder: String) throws {
        try Shell.check(["/usr/bin/perl", "-MSocket", "-e", "socket(S, PF_UNIX, SOCK_STREAM, 0); bind(S, sockaddr_un($ARGV[0])) or die $!", "\(folder)/\(name)"])
    }

    private func ask(_ profile: String?, _ operation: String, _ type: Int, _ names: String...) throws -> [Int] { try ask(profile, operation, type, names) }

    private func ask(_ profile: String?, _ operation: String, _ type: Int, _ names: [String]) throws -> [Int] {
        let r = try Shell.run((profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + [tool(), operation, String(type)] + names, useXcode: false)
        return r.out.split(separator: "\n").compactMap { Int($0) }
    }
}
