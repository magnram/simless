// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import XCTest
@testable import simless

/// `simless test --allow-local-port <port>`: who may ask, and what the sandbox then lets through.
/// No host starts here: curl and nc run with sandbox-exec under the profile a host would get.
final class LocalPortTests: XCTestCase {
    private var dir = ""
    private let test = "com.example.app.simless4-test"
    private let others = ["com.example.app.simless4", "com.example.app.simless4-ui1", "com.example-test", "com.example.app.simless4-test-ui1", ""]

    override func setUpWithError() throws {
        // A short path in the home folder: a Unix socket's path has at most 103 bytes.
        dir = "\(Paths.home)/Library/Caches/simless-port-\(UUID().uuidString.prefix(8))"
        try mkdirp("\(dir)/slot/home")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func env(_ id: String, _ localPort: String?) -> [String: String] {
        var env = ["SIMLESS_ISOLATE_SLOT": "\(dir)/slot", "SIMLESS_ISOLATE_USER_HOME": Paths.home, "SIMLESS_ISOLATE_PORT": "1", "SIMLESS_SLOT_ID": id]
        env[LocalPort.environmentKey] = localPort
        return env
    }

    private func profile(_ id: String, _ localPort: String?) -> String? { IsolationProfile.make(env: env(id, localPort)) }

    private func runner(_ id: String, _ localPort: String?) -> String {
        UITestEngine.Worker.runnerProfile(Dictionary(uniqueKeysWithValues: env(id, localPort).map { ("SIMLESS_HOST_ENV_" + $0.key, $0.value) }), artifacts: dir)
    }

    // MARK: The profile

    func testTheProfileOpensOnePortForAUnitTestHostAndNothingWithoutTheChoice() throws {
        for id in [test, test + "2"] {
            let closed = try XCTUnwrap(profile(id, nil)).components(separatedBy: "\n"), open = try XCTUnwrap(profile(id, "54321")).components(separatedBy: "\n")
            let rule = #"(allow network-outbound (remote tcp4 "localhost:54321"))"#
            XCTAssertEqual(open.filter { $0 != rule }, closed)
            XCTAssertEqual(open.count, closed.count + 1)
        }
    }

    func testRenderFlowAndRunnerNeverHaveThePort() throws {
        for id in others {
            XCTAssertFalse(try XCTUnwrap(profile(id, nil)).contains("tcp4"), id)
            XCTAssertFalse(runner(id, nil).contains("tcp4"), id)
            // Asked for it anyway: no profile, so the host exits, and a runner that may do nothing.
            XCTAssertNil(profile(id, "54321"), id)
            XCTAssertEqual(IsolationProfile.localPortRefusal(env(id, "54321")), "only a unit test host may get a local port", id)
            XCTAssertEqual(runner(id, "54321"), "(version 1)(deny default)", id)
        }
    }

    func testTheProfileTakesNothingButOnePortNumber() {
        for port in ["", "0", "80", "1023", "65536", "99999", "*", "054321", "54321 ", "54321\n", "5432,54321", "5432-54321", "-1",
                     #"54321")) (allow network-outbound (remote ip "*:*"#] {
            XCTAssertNil(profile(test, port), port)
            XCTAssertEqual(IsolationProfile.localPortRefusal(env(test, port)), "the local port isn't one number from 1024 to 65535", port)
        }
    }

    // MARK: The kernel

    func testOnlyTheChosenPortAnswersInTheSandbox() throws {
        let chosen = try HTTPListener(), other = try HTTPListener()
        let v6 = try HTTPListener(port: chosen.port, v6: true), otherV6 = try HTTPListener(port: other.port, v6: true)
        let socket = try HTTPListener(path: "\(dir)/other.sock")
        defer { for l in [chosen, other, v6, otherV6, socket] { l.stop() } }
        func run(_ command: [String], _ profile: String?) throws -> String {
            try Shell.run((profile.map { ["/usr/bin/sandbox-exec", "-p", $0] } ?? []) + command, useXcode: false).out
        }
        func answers(_ target: [String], _ profile: String?) throws -> Bool {
            try run(["/usr/bin/curl", "-s", "--noproxy", "*", "-m", "5", "-o", "/dev/null", "-w", "%{http_code}"] + target, profile).contains("200")
        }
        /// Refused by the sandbox (EPERM), not by a server or the network.
        func refused(_ target: [String], _ profile: String) throws -> Bool {
            try run(["/usr/bin/nc", "-v", "-z", "-G", "3"] + target, profile).contains("Operation not permitted")
        }
        let unix = ["--unix-socket", "\(dir)/other.sock", "http://localhost/"]
        // Without a sandbox all of them answer, so a refusal below is the sandbox's.
        for target in [["http://127.0.0.1:\(chosen.port)/"], ["http://127.0.0.1:\(other.port)/"], ["http://[::1]:\(chosen.port)/"], ["http://[::1]:\(other.port)/"], unix] {
            XCTAssertTrue(try answers(target, nil), "\(target)")
        }
        let datagram = ["/usr/bin/perl", "-MSocket", "-e", "socket(S, PF_INET, SOCK_DGRAM, 0); print defined send(S, 'x', 0, sockaddr_in($ARGV[1], inet_aton($ARGV[0]))) ? 'sent' : $!"]
        XCTAssertEqual(try run(datagram + ["127.0.0.1", String(chosen.port)], nil), "sent")
        let port = String(chosen.port), otherPort = String(other.port)
        let open = try XCTUnwrap(profile(test, port)), closed = try XCTUnwrap(profile(test, nil))
        XCTAssertTrue(try answers(["http://127.0.0.1:\(port)/"], open))
        XCTAssertFalse(try answers(["http://127.0.0.1:\(port)/"], closed))
        XCTAssertTrue(try refused(["127.0.0.1", port], closed))
        for profile in [open, closed] {
            // The kernel refuses the call, so nothing is sent to the outside address.
            for target in [["127.0.0.1", otherPort], ["::1", port], ["::1", otherPort],
                           ["1.1.1.1", "443"], ["1.1.1.1", port]] {
                XCTAssertTrue(try refused(target, profile), "\(target)")
            }
            for (address, port) in [("127.0.0.1", port), ("127.0.0.1", otherPort), ("1.1.1.1", "53")] {
                XCTAssertEqual(try run(datagram + [address, port], profile), "Operation not permitted", "UDP \(address):\(port)")
            }
            XCTAssertFalse(try answers(unix, profile))
            for path in ["\(dir)/other.sock", "/private/var/run/mDNSResponder"] {
                XCTAssertTrue(try run(["/usr/bin/perl", "-MSocket", "-e", "socket(S, PF_UNIX, SOCK_STREAM, 0); connect(S, sockaddr_un($ARGV[0])) or print $!", path], profile)
                    .contains("Operation not permitted"), path)
            }
        }
        // Render, flow and runner: the chosen port is closed without the choice, and with it nothing runs at all.
        for id in others.dropLast() {
            XCTAssertTrue(try refused(["127.0.0.1", port], XCTUnwrap(profile(id, nil))), id)
            XCTAssertTrue(try refused(["127.0.0.1", port], runner(id, nil)), id)
            XCTAssertFalse(try answers(["http://127.0.0.1:\(port)/"], runner(id, port)), id)
        }
    }

    // MARK: Who may ask

    func testOnlySimlessTestTakesThePort() throws {
        let ask = [LocalPort.option, "54321"]
        XCTAssertEqual(try LocalPort.requested(command: "test", arguments: ["AppTests"] + ask), 54321)
        XCTAssertNil(try LocalPort.requested(command: "test", arguments: ["AppTests"]))
        for command in ["up", "render", "act", "frames", "start", "reload", "calibrate", "down"] {
            XCTAssertNil(try LocalPort.requested(command: command, arguments: ["root"]))
            XCTAssertThrowsError(try LocalPort.requested(command: command, arguments: ["root"] + ask), command) {
                XCTAssertTrue("\($0)".contains("only for unit tests"), "\($0)")
            }
        }
        // The parser takes the number as the option's value, not as a test to run.
        let args = Args(["AppTests"] + ask)
        XCTAssertEqual(args.positional, ["AppTests"])
        XCTAssertEqual(args.values[LocalPort.option], "54321")
    }

    func testAMissingOrWrongPortIsRefused() {
        let option = LocalPort.option
        for arguments in [[option], [option, "--no-build"], [option, "AppTests"], [option, ""], [option, "0"], [option, "22"], [option, "65536"],
                          [option, "+54321"], [option, "127.0.0.1:54321"], [option, "54321,54322"], [option, "٥٤٣٢١"], ["\(option)=54321"],
                          [option, "54321", option, "54322"]] {
            XCTAssertThrowsError(try LocalPort.requested(command: "test", arguments: arguments), "\(arguments)")
        }
    }

    func testUITestsAndOtherHostsPortsAreRefused() {
        XCTAssertNoThrow(try LocalPort.check(54321, runsUI: false, hostPorts: [50001]))
        XCTAssertThrowsError(try LocalPort.check(54321, runsUI: true, hostPorts: []))
        XCTAssertThrowsError(try LocalPort.check(50001, runsUI: false, hostPorts: [50001]))
    }

    func testTheNoticeIsOneLineAndSaysWhere() {
        XCTAssertFalse(LocalPort.notice(54321).contains("\n"))
        XCTAssertTrue(LocalPort.notice(54321).contains("OPEN to 127.0.0.1:54321"))
    }

    // MARK: Which hosts get it

    func testOnlyTheHostThatRunsTheTestsGetsThePort() throws {
        try #"{"project":"A.xcodeproj","scheme":"A","appTarget":"A","testTarget":"ATests","kitDir":"A","sourceDirs":["A"],"device":"iphone","isolate":true}"#
            .write(toFile: "\(dir)/.simless.json", atomically: true, encoding: .utf8)
        let ws = try Workspace.load(at: dir)
        // A variable in the caller's shell opens nothing.
        setenv(LocalPort.environmentKey, "54321", 1)
        defer { unsetenv(LocalPort.environmentKey) }
        for kind in [nil, "test", "test2", "ui1"] as [String?] {
            var slot = SlotRecord(bundleBase: "com.example.app", n: 4, worktree: dir, port: 50001)
            slot.kind = kind
            XCTAssertNil(try RuntimeHost.baseEnvironment(slot)[LocalPort.environmentKey])
            XCTAssertNil(try Native.environment(slot)[LocalPort.environmentKey])
        }
        var slot = SlotRecord(bundleBase: "com.example.app", n: 4, worktree: dir, port: 50001)
        slot.kind = "test"
        let open = Session(ws: ws, slot: slot, targets: [], timeout: 1, width: nil, localPort: 54321)
        XCTAssertEqual(open.runEnvironment()[LocalPort.environmentKey], "54321")
        // The standby host for the next run starts from this one.
        XCTAssertNil(open.environment()[LocalPort.environmentKey])
        XCTAssertNil(Session(ws: ws, slot: slot, targets: [], timeout: 1, width: nil).runEnvironment()[LocalPort.environmentKey])
    }

    func testTestsThatNeedAServerAreLeftOutUnlessAPortIsOpen() {
        var tests = Config.Tests()
        XCTAssertEqual(tests.leftOut(localPort: nil), [:])
        tests.simulatorOnly = ["AppTests/Status": "no status bar"]
        tests.needsLocalPort = ["AppTests/Server": "a local server"]
        XCTAssertEqual(tests.leftOut(localPort: nil), ["AppTests/Status": "no status bar", "AppTests/Server": "a local server"])
        XCTAssertEqual(tests.leftOut(localPort: 54321), ["AppTests/Status": "no status bar"])
    }
}

/// Answers every connection on loopback, or to a Unix socket, with an empty 200.
private final class HTTPListener: @unchecked Sendable {
    let port: Int
    private let fd: Int32

    init(port wanted: Int = 0, v6: Bool = false, path: String? = nil) throws {
        let fd = socket(path != nil ? AF_UNIX : v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        var bound: Int32 = -1, port = 0
        if let path {
            var a = sockaddr_un()
            a.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
            bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        } else if v6 {
            var a = sockaddr_in6()
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_port = in_port_t(UInt16(wanted).bigEndian)
            a.sin6_addr = in6addr_loopback
            bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
            port = wanted
        } else {
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(UInt16(wanted).bigEndian)
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            bound = withUnsafeMutablePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 ? getsockname(fd, $0, &len) : -1 }
            }
            port = Int(UInt16(bigEndian: a.sin_port))
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); throw SimlessError("no listener on port \(wanted)") }
        self.fd = fd
        self.port = port
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                var request = [UInt8](repeating: 0, count: 4096)
                _ = read(c, &request, request.count)
                let answer = Array("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                _ = write(c, answer, answer.count)
                close(c)
            }
        }
    }

    func stop() { shutdown(fd, SHUT_RDWR); close(fd) }
}
