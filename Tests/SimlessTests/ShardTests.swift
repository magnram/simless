// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.

import XCTest
@testable import simless

/// One big test target split over hosts by class.
final class ShardTests: XCTestCase {
    let app = TestEngine.Target(name: "AppTests", module: "AppTests", bundle: "/x/AppTests.xctest")
    let kit = TestEngine.Target(name: "KitTests", module: "KitTests", bundle: "/x/KitTests.xctest")

    func testOneTargetIsSplitOverTheHosts() {
        let classes = ["AppTests": (1...10).map { "AppTests/C\($0)" }]
        let shards = TestEngine.shard([[app]], hosts: 4, classes: classes, weights: [:])
        XCTAssertEqual(shards.count, 4)
        // The first host runs everything the others don't: nothing is left out.
        XCTAssertNil(shards[0].classes)
        let others = shards.dropFirst().flatMap { $0.classes ?? [] }
        XCTAssertEqual(Set(shards[0].skip), Set(others))
        XCTAssertEqual(others.count + 3, 10)   // the first host keeps 3 by name
        XCTAssertTrue(shards.allSatisfy { $0.targets.map(\.name) == ["AppTests"] })
    }

    func testOnlyTheHeaviestTargetIsSplit() {
        let classes = ["AppTests": (1...8).map { "AppTests/C\($0)" }, "KitTests": (1...8).map { "KitTests/K\($0)" }]
        let shards = TestEngine.shard([[app], [kit]], hosts: 3, classes: classes, weights: ["AppTests": 900, "KitTests": 30])
        XCTAssertEqual(shards.count, 3)
        XCTAssertEqual(shards.filter { $0.targets[0].name == "AppTests" }.count, 2)
    }

    func testATinyTargetGetsNoHostOfItsOwn() {
        let small = { (seconds: [String: Double], hosts: Int) in
            TestEngine.smallTargets([self.app, self.kit], hosts: hosts, weights: seconds).map(\.name)
        }
        XCTAssertEqual(small(["AppTests": 67, "KitTests": 0.8], 4), ["KitTests"])
        XCTAssertEqual(small(["AppTests": 67, "KitTests": 1.5], 4), [])
        // Without a time for it, or with one host, nothing is set aside.
        XCTAssertEqual(small(["AppTests": 67], 4), [])
        XCTAssertEqual(small([:], 4), [])
        XCTAssertEqual(small(["AppTests": 67, "KitTests": 0.8], 1), [])
        // Many equal targets are spread: only as many as fit in a twentieth of a host's share go together.
        let many = (0..<200).map { TestEngine.Target(name: "T\($0)", module: "T\($0)", bundle: "") }
        XCTAssertEqual(TestEngine.smallTargets(many, hosts: 4, weights: Dictionary(uniqueKeysWithValues: many.map { ($0.name, 1) })).count, 2)
    }

    func testFewClassesAreNotSplit() {
        let shards = TestEngine.shard([[app]], hosts: 4, classes: ["AppTests": ["AppTests/A", "AppTests/B", "AppTests/C"]], weights: [:])
        XCTAssertEqual(shards.count, 1)
        XCTAssertNil(shards[0].classes)
        XCTAssertEqual(shards[0].skip, [])
    }

    func testLongClassesAreSpreadByTime() {
        let classes = (1...8).map { "AppTests/C\($0)" }
        // By count, C1 and C5 land on the same host.
        let times = ["AppTests/C1": 20.0, "AppTests/C5": 20.0, "AppTests/C2": 1.0, "AppTests/C3": 1.0]
        let shards = TestEngine.shard([[app]], hosts: 4, classes: ["AppTests": classes], weights: [:], classWeights: times)
        XCTAssertEqual(shards.count, 4)
        let named = shards.dropFirst().map { $0.classes ?? [] }
        let first = classes.filter { !shards[0].skip.contains($0) }
        XCTAssertEqual((named + [first]).flatMap { $0 }.sorted(), classes)
        XCTAssertFalse((named + [first]).contains { $0.contains("AppTests/C1") && $0.contains("AppTests/C5") })
    }

    func testOneClassAloneKeepsTheTimesOfTheOthers() {
        let old = ["AppTests/A": 5.0, "AppTests/Gone": 9.0, "KitTests/K": 2.0]
        XCTAssertEqual(TestEngine.classSeconds(old, tests: ["AppTests/A/testX": 1], whole: []), old)
        let new = TestEngine.classSeconds(old, tests: ["AppTests/A/testX": 1, "AppTests/A/testY": 2, "AppTests/B/testZ": 4], whole: ["AppTests"])
        XCTAssertEqual(new, ["AppTests/A": 3, "AppTests/B": 4, "KitTests/K": 2])
    }

    func testALeftOutTestKeepsTheLongerTimeOfItsClass() {
        let old = ["AppTests/A": 5.0, "AppTests/B": 9.0, "AppTests/Gone": 1.0]
        let new = TestEngine.classSeconds(old, tests: ["AppTests/A/testX": 1, "AppTests/C/testZ": 4], whole: ["AppTests"],
                                          leftOut: ["AppTests/A/testY", "AppTests/B/testZ"])
        XCTAssertEqual(new, ["AppTests/A": 5, "AppTests/B": 9, "AppTests/C": 4])
    }

    func testAgentsWaitTwoMinutesForATest() {
        XCTAssertEqual(TestEngine.defaultTimeout(Args(["test", "--agent"])), 120)
        XCTAssertEqual(TestEngine.defaultTimeout(Args(["test"])), ProcessInfo.processInfo.environment["SIMLESS_AGENT"] == "1" ? 120 : 600)
    }
}
