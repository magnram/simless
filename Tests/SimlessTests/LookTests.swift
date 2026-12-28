// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// What Runtime/Look.swift and fonts.c make the same as on an iPhone; the numbers are an iPhone 17 Pro's
/// on iOS 26.5. Slow: runs only with SIMLESS_SLOW_TESTS=1.
final class LookTests: XCTestCase {
    func testAHostLooksLikeAnIPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMLESS_SLOW_TESTS"] == "1", "set SIMLESS_SLOW_TESTS=1 to build and load SimlessRuntime")
        let dir = NSTemporaryDirectory() + "simless-look-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let out = try ProbeApp.run(dir: dir, source: Self.probe)
        let seen = out.split(separator: "\n").filter { $0.hasPrefix("probe ") }.map { String($0.dropFirst("probe ".count)) }
        XCTAssertEqual(seen, [
            "style 1",
            "scale 3",
            "label 0,0,0,1.00 255,255,255,1.00",
            "background 255,255,255,1.00 0,0,0,1.00",
            "sheet 28,28,30,1.00",
            "grouped 242,242,247,1.00 0,0,0,1.00",
            "separator 60,60,67,0.12 235,235,245,0.17",
            "body 20.33 caption 14.33",
            "switch 52,199,89,1.00",
            "picture 1206x2622",
            "small 750x1334",
        ])
    }

    private static let probe = """
        import SwiftUI
        import UIKit

        final class Probe: NSObject, UIApplicationDelegate {
            func say(_ s: String) { print("probe " + s); fflush(stdout) }

            func parts(_ color: UIColor, _ style: UIUserInterfaceStyle, _ level: UIUserInterfaceLevel = .base) -> String {
                let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.userInterfaceLevel = level }
                var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
                color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
                return [r, g, b].map { "\\(Int(($0 * 255).rounded()))" }.joined(separator: ",") + String(format: ",%.2f", a)
            }

            func both(_ color: UIColor) -> String { parts(color, .light) + " " + parts(color, .dark) }

            func height(_ font: Font) -> String {
                let size = UIHostingController(rootView: Text("Hg").font(font)).sizeThatFits(in: CGSize(width: 300, height: 300))
                return String(format: "%.2f", size.height)
            }

            func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }

            func picture(_ window: UIWindow, _ width: Double, _ height: Double) -> String {
                typealias Device = @convention(c) (Double, Double) -> Double
                typealias Take = @convention(c) (UnsafeMutableRawPointer, Double, Double) -> UnsafeMutableRawPointer?
                let me = UnsafeMutableRawPointer(bitPattern: -2)
                _ = unsafeBitCast(dlsym(me, "simless_runtime_device")!, to: Device.self)(width, height)
                let data = unsafeBitCast(dlsym(me, "simless_runtime_picture")!, to: Take.self)(Unmanaged.passUnretained(window).toOpaque(), width, height)!
                let image = UIImage(data: Unmanaged<NSData>.fromOpaque(data).takeRetainedValue() as Data)!.cgImage!
                return "\\(image.width)x\\(image.height)"
            }

            func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874)), root = UIViewController()
                let toggle = UISwitch()
                root.traitOverrides.userInterfaceIdiom = .phone  // the probe itself has the Mac's, whose switch is a checkbox
                toggle.isOn = true
                root.view.addSubview(toggle)
                window.rootViewController = root
                window.isHidden = false
                window.layoutIfNeeded()
                say("style \\(window.traitCollection.userInterfaceStyle.rawValue)")
                say("scale \\(Int(window.traitCollection.displayScale))")
                say("label " + both(.label))
                say("background " + both(.systemBackground))
                say("sheet " + parts(.systemBackground, .dark, .elevated))
                say("grouped " + both(.systemGroupedBackground))
                say("separator " + both(.separator))
                say("body \\(height(.body)) caption \\(height(.caption))")
                let fills = views(toggle).compactMap(\\.backgroundColor).map { parts($0, .light) }
                say("switch " + (fills.first { $0.hasPrefix("52,") } ?? "\\(fills)"))
                say("picture " + picture(window, 402, 874))
                say("small " + picture(window, 375, 667))
                exit(0)
            }
        }

        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Probe.self))
        """
}
