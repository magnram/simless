// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

// Fork: which preferences domain an app in a slot empties or replaces by name. In a file of its own, which
// simless compiles too (a link in Sources/simless), so that a test can run it on the Mac.

import Foundation
import ObjectiveC

enum PreferenceDomains {
    /// The names of the user's settings for the whole Mac. An iPhone app can't change those either.
    static let global: Set<String> = ["NSGlobalDomain", "kCFPreferencesAnyApplication", "Apple Global Domain", ".GlobalPreferences"]

    /// The domain `removePersistentDomain(forName: name)` empties, or nil for none.
    static func removed(_ name: String, slot: String, original: String) -> String? {
        if global.contains(name) { return nil }
        if name == slot || name.hasPrefix(slot + ".") { return name }
        return name == original ? slot : "\(slot).suite.\(name)"
    }

    /// Tests empty a suite by its own name, which left the values for the next test: the slot keeps it under another
    /// one. Neither call reaches the Mac's own settings, also in a host that isn't isolated.
    static func install(slot: String, original: String) {
        let removeSel = NSSelectorFromString("removePersistentDomainForName:")
        if let m = class_getInstanceMethod(UserDefaults.self, removeSel) {
            typealias Remove = @convention(c) (AnyObject, Selector, NSString) -> Void
            let call = unsafeBitCast(method_getImplementation(m), to: Remove.self)
            let block: @convention(block) (AnyObject, NSString) -> Void = { obj, name in
                guard let domain = removed(name as String, slot: slot, original: original) else { return }
                call(obj, removeSel, domain as NSString)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        // Replacing a domain with nothing empties it too.
        let setSel = NSSelectorFromString("setPersistentDomain:forName:")
        if let m = class_getInstanceMethod(UserDefaults.self, setSel) {
            typealias Replace = @convention(c) (AnyObject, Selector, NSDictionary, NSString) -> Void
            let call = unsafeBitCast(method_getImplementation(m), to: Replace.self)
            let block: @convention(block) (AnyObject, NSDictionary, NSString) -> Void = { obj, values, name in
                if !global.contains(name as String) { call(obj, setSel, values, name) }
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }
}
