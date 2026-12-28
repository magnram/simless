// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import Foundation

/// Fork: `simless test --allow-local-port <port>` lets the run's unit test hosts reach one TCP port on
/// 127.0.0.1, for tests against a server on this Mac. Hosts reach nothing otherwise.
///
/// Only the command line can ask for it, for one run: no setting in .simless.json and no environment variable
/// does. Render and UI test hosts never get it. The limit is a rule in the host's sandbox
/// (Runtime/IsolationProfile.swift), so the app's code can't widen it.
enum LocalPort {
    static let option = "--allow-local-port"
    static let environmentKey = IsolationProfile.localPortKey

    /// The port `arguments` (everything after the command) ask for, or nil when they don't.
    /// Throws for every other command than `test`, and for anything but one port number.
    static func requested(command: String, arguments: [String]) throws -> Int? {
        let uses = arguments.indices.filter { arguments[$0] == option || arguments[$0].hasPrefix(option + "=") }
        guard let i = uses.first else { return nil }
        guard command == "test" else { throw SimlessError("\(option) is only for unit tests (`simless test`): `simless \(command)` never opens the network block") }
        guard uses.count == 1 else { throw SimlessError("\(option) opens one port: give it once") }
        let value = arguments[i] == option && i + 1 < arguments.count ? arguments[i + 1] : ""
        guard let port = IsolationProfile.localPort(value) else {
            throw SimlessError("\(option) takes one port number from 1024 to 65535, e.g. \(option) 54321\(value.isEmpty ? "" : ", not \"\(value)\"")")
        }
        return port
    }

    /// Refuses a run where the choice makes no sense or would open something else than a server of the caller's.
    static func check(_ port: Int, runsUI: Bool, hostPorts: Set<Int>) throws {
        if runsUI { throw SimlessError("\(option) is only for unit tests: run the UI tests without it") }
        if hostPorts.contains(port) { throw SimlessError("port \(port) belongs to a simless host: \(option) never opens the way to another host") }
    }

    static func notice(_ port: Int) -> String {
        "network block OPEN to 127.0.0.1:\(port) (TCP) for this run's unit test hosts (\(option)); all other network stays blocked"
    }
}
