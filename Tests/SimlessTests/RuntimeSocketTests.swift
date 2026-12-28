// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation
import Testing
@testable import simless

/// Test and UI hosts are driven through a Unix socket in their slot.
struct RuntimeSocketTests {
    @Test func aSocketPathFitsInItsAddress() {
        let room = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        #expect(Native.runtimeSocket(inSlotDir: "/slots/app") == "/slots/app/host.sock")
        // The path and its terminating zero have to fit, or the host is reached by port.
        let longest = String(repeating: "a", count: room - 1 - "/host.sock".count)
        #expect(Native.runtimeSocket(inSlotDir: longest) != nil)
        #expect(Native.runtimeSocket(inSlotDir: longest + "a") == nil)
    }

    /// Writing to a host that went away is an error, not the end of simless (SIGPIPE).
    @Test func writingToAClosedHostThrows() throws {
        let path = "/tmp/simless-\(getpid()).sock"
        unlink(path)
        defer { unlink(path) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0 && listen(listener, 1) == 0)
        let client = try LineClient(unixPath: path, timeout: 2)
        close(accept(listener, nil, nil))
        #expect(throws: SimlessError.self) {
            for _ in 0..<10 { try client.send(["cmd": "hello"]) }
        }
    }
}
