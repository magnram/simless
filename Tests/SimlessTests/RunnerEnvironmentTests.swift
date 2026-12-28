// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

final class RunnerEnvironmentTests: XCTestCase {
    /// A shell's secrets never reach the tests, whatever they're called.
    func testOnlyListedNamesReachTheRunner() {
        let secrets = ["AWS_SECRET_ACCESS_KEY", "GITHUB_TOKEN", "NPM_TOKEN", "DATABASE_URL", "SSH_AUTH_SOCK", "PGPASSWORD", "SIMLESS_X", "DYLD_INSERT_LIBRARIES"]
        let kept = ["PATH": "/usr/bin", "HOME": "/Users/x", "LANG": "de_DE.UTF-8", "LC_ALL": "C", "DEVELOPER_DIR": "/X", "SIMLESS_UI_TIMEOUT_SCALE": "2"]
        let shell = kept.merging(secrets.map { ($0, "made up") }) { $1 }.merging(["TEST_RUNNER_FLAVOR": "a", "TEST_RUNNER_LANG": "en_US"]) { $1 }
        XCTAssertEqual(UITestEngine.runnerEnvironment(shell), kept.merging(["FLAVOR": "a", "LANG": "en_US"]) { $1 })
    }
}
