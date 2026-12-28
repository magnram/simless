// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// What a unit test host answers as an iPhone does, not as the Mac (Runtime/Native.swift).
/// Slow: runs only with SIMLESS_SLOW_TESTS=1.
final class PhoneHostTests: XCTestCase {
    func testAUnitTestHostAnswersAsAnIPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMLESS_SLOW_TESTS"] == "1", "set SIMLESS_SLOW_TESTS=1 to build and load SimlessRuntime")
        let dir = NSTemporaryDirectory() + "simless-phone-host-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let out = try ProbeApp.run(dir: dir, source: Self.probe, env: ["SIMLESS_UNIT_CANVAS": "402,874,62,34"])
        let seen = out.split(separator: "\n").filter { $0.hasPrefix("probe ") }.map { String($0.dropFirst("probe ".count)) }
        XCTAssertEqual(seen, [
            "focus 5-5",
            "typed 3 0007",
            "focusAgain 6-6",
            "clearsOnInsertion 0-6",
            "scale 3 3 3",
            "window 402x874 62/34 on 402x874",
            "controller light 402x54",
            "cover default 402x54",
            "sheet light 402x54",
            "hidden 0x0",
        ])
    }

    private static let probe = """
        import UIKit

        final class Page: UIViewController {
            var style = UIStatusBarStyle.default, hides = false
            override var preferredStatusBarStyle: UIStatusBarStyle { style }
            override var prefersStatusBarHidden: Bool { hides }
        }

        @MainActor func check(_ scene: UIWindowScene) async {
            func say(_ s: String) { print("probe " + s); fflush(stdout) }
            let window = UIWindow(windowScene: scene), root = Page()
            root.style = .lightContent
            let field = UITextField(frame: CGRect(x: 0, y: 100, width: 200, height: 40))
            field.text = "3 000"
            root.view.addSubview(field)
            window.rootViewController = root
            window.makeKeyAndVisible()
            func selection() -> String {
                guard let r = field.selectedTextRange else { return "none" }
                return "\\(field.offset(from: field.beginningOfDocument, to: r.start))-\\(field.offset(from: field.beginningOfDocument, to: r.end))"
            }
            field.becomeFirstResponder()
            say("focus " + selection())
            field.insertText("7")
            say("typed " + field.text!)
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.beginningOfDocument)
            field.resignFirstResponder()
            field.becomeFirstResponder()
            say("focusAgain " + selection())
            field.resignFirstResponder()
            field.clearsOnInsertion = true
            field.becomeFirstResponder()
            say("clearsOnInsertion " + selection())
            field.resignFirstResponder()

            say("scale \\(Int(UIScreen.main.scale)) \\(Int(window.traitCollection.displayScale)) \\(Int(UITraitCollection.current.displayScale))")

            let size = window.bounds.size, safe = window.safeAreaInsets, screen = UIScreen.main.bounds.size
            say("window \\(Int(size.width))x\\(Int(size.height)) \\(Int(safe.top))/\\(Int(safe.bottom)) on \\(Int(screen.width))x\\(Int(screen.height))")

            func bar() -> String {
                let m = scene.statusBarManager!
                let size = "\\(Int(m.statusBarFrame.width))x\\(Int(m.statusBarFrame.height))"
                return m.isStatusBarHidden ? size : (m.statusBarStyle == .lightContent ? "light " : "default ") + size
            }
            func shown(_ name: String, _ page: UIViewController) async {
                root.present(page, animated: false)
                say(name + " " + bar())
                await withCheckedContinuation { c in root.dismiss(animated: false) { c.resume() } }
            }
            say("controller " + bar())
            let cover = Page()
            cover.modalPresentationStyle = .fullScreen
            await shown("cover", cover)
            await shown("sheet", Page())
            root.hides = true
            say("hidden " + bar())
            exit(0)
        }

        final class Probe: NSObject, UIApplicationDelegate {
            func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
                Task { @MainActor in
                    while true {
                        if let scene = application.connectedScenes.first as? UIWindowScene { await check(scene) }
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
                return true
            }
        }

        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Probe.self))
        """
}
