// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import ObjectiveC
import XCTest
@testable import simless

/// Which domains an app in a slot can empty (Runtime/PreferenceDomains.swift). Nothing here reaches cfprefsd:
/// UserDefaults' own methods are replaced by ones that write down the name.
final class PreferenceDomainsTests: XCTestCase {
    private let slot = "com.example.app.simless4-test", original = "com.example.app"

    func testOnlyTheSlotsOwnDomainsAreEmptied() {
        func removed(_ name: String) -> String? { PreferenceDomains.removed(name, slot: slot, original: original) }
        XCTAssertEqual(removed(original), slot)
        XCTAssertEqual(removed(slot), slot)
        XCTAssertEqual(removed(slot + ".suite.a"), slot + ".suite.a")
        // Another slot's id can start with this one's.
        for name in ["group.app", "com.apple.finder", slot + "2", ""] { XCTAssertEqual(removed(name), "\(slot).suite.\(name)") }
        for name in PreferenceDomains.global { XCTAssertNil(removed(name), name) }
    }

    func testTheHooksNeverPassOnTheMacsOwnSettings() throws {
        let remove = NSSelectorFromString("removePersistentDomainForName:"), set = NSSelectorFromString("setPersistentDomain:forName:")
        let methods = try [remove, set].map { try XCTUnwrap(class_getInstanceMethod(UserDefaults.self, $0)) }
        let real = methods.map(method_getImplementation)
        defer { for (m, imp) in zip(methods, real) { method_setImplementation(m, imp) } }
        var reached: [String] = []
        let removeRecorder: @convention(block) (AnyObject, NSString) -> Void = { _, name in reached.append("remove \(name)") }
        let setRecorder: @convention(block) (AnyObject, NSDictionary, NSString) -> Void = { _, _, name in reached.append("set \(name)") }
        method_setImplementation(methods[0], imp_implementationWithBlock(removeRecorder))
        method_setImplementation(methods[1], imp_implementationWithBlock(setRecorder))

        // The recorders are in place before any global name is used.
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: "com.example.simless-a")
        defaults.setPersistentDomain([:], forName: "com.example.simless-b")
        guard reached == ["remove com.example.simless-a", "set com.example.simless-b"] else { return XCTFail("the recorders aren't in place: \(reached)") }
        reached = []

        PreferenceDomains.install(slot: slot, original: original)
        for name in PreferenceDomains.global.union([UserDefaults.globalDomain]) {
            defaults.removePersistentDomain(forName: name)
            defaults.setPersistentDomain([:], forName: name)
        }
        XCTAssertEqual(reached, [])
        defaults.removePersistentDomain(forName: "group.app")
        defaults.setPersistentDomain([:], forName: slot)
        XCTAssertEqual(reached, ["remove \(slot).suite.group.app", "set \(slot)"])
    }
}
