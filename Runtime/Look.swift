// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import Foundation
import ObjectiveC
import UIKit

/// Gives a host iOS's colors, screen scale, line heights and light or dark mode, which Mac Catalyst takes from the Mac.
/// SIMLESS_IOS_LOOK=0 turns it off.
enum Look {
    static let isOn = ProcessInfo.processInfo.environment["SIMLESS_IOS_LOOK"] != "0"

    static func install() {
        guard isOn, ProcessInfo.processInfo.isiOSAppOnMac else { return }
        // A Mac in dark mode made every app dark that wasn't asked to be light. This is light from the first
        // window on, as a new iPhone is; a render, XCUIDevice.appearance or the app itself still makes it dark.
        UserDefaults.standard.register(defaults: ["NSRequiresAquaSystemAppearance": true])
        SystemColors.install()
        Device.install()
        LineHeight.install()
        HomeIndicator.install()
        Sheets.install()
        Followers.install()
        Picture.install()
    }

    static func replace<T>(_ cls: AnyClass?, _ name: String, _ type: T.Type, _ make: (T, Selector) -> Any) {
        let sel = NSSelectorFromString(name)
        guard let cls, let m = class_getInstanceMethod(cls, sel) else { return }
        let block = make(unsafeBitCast(method_getImplementation(m), to: type), sel)
        let imp = imp_implementationWithBlock(block)
        // A method the class only inherits is added to it, so its superclass keeps its own.
        if !class_addMethod(cls, sel, imp, method_getTypeEncoding(m)) { method_setImplementation(m, imp) }
    }
}

// MARK: - Line height

/// The text system rounds lines of up to 21 pt text to whole points, except in fonts it takes for UIKit's. On the Mac,
/// a font SwiftUI made isn't one: a 17 pt line was 21 pt tall, and is 20.29 on an iPhone.
enum LineHeight {
    static func install() {
        guard ProcessInfo.processInfo.environment["SIMLESS_IOS_FONTS"] != "0" else { return }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        Look.replace(NSClassFromString("NSFont"), "_isUIFontWithUIKitBehavior", Fn.self) { _, _ in
            { _ in true } as @convention(block) (AnyObject) -> Bool
        }
    }
}

// MARK: - Colors

enum SystemColors {
    /// iOS's value of a semantic color: RGB and alpha, light and dark, and dark in an elevated
    /// place (a sheet) where that differs. With increased contrast the Mac's colors stay.
    private struct Value {
        let light: (Int, CGFloat), dark: (Int, CGFloat)
        var elevated: Int?
    }

    private static let values: [String: Value] = [
        "labelColor": Value(light: (0x000000, 1), dark: (0xFFFFFF, 1)),
        "secondaryLabelColor": Value(light: (0x3C3C43, 0.6), dark: (0xEBEBF5, 0.6)),
        "tertiaryLabelColor": Value(light: (0x3C3C43, 0.3), dark: (0xEBEBF5, 0.3)),
        "quaternaryLabelColor": Value(light: (0x3C3C43, 0.18), dark: (0xEBEBF5, 0.16)),
        "placeholderTextColor": Value(light: (0x3C3C43, 0.3), dark: (0xEBEBF5, 0.3)),
        "separatorColor": Value(light: (0x3C3C43, 0.12), dark: (0xEBEBF5, 0.17)),
        "systemBackgroundColor": Value(light: (0xFFFFFF, 1), dark: (0x000000, 1), elevated: 0x1C1C1E),
        "secondarySystemBackgroundColor": Value(light: (0xF2F2F7, 1), dark: (0x1C1C1E, 1), elevated: 0x2C2C2E),
        "tertiarySystemBackgroundColor": Value(light: (0xFFFFFF, 1), dark: (0x2C2C2E, 1), elevated: 0x3A3A3C),
        "systemGroupedBackgroundColor": Value(light: (0xF2F2F7, 1), dark: (0x000000, 1), elevated: 0x1C1C1E),
        "secondarySystemGroupedBackgroundColor": Value(light: (0xFFFFFF, 1), dark: (0x1C1C1E, 1), elevated: 0x2C2C2E),
        "tertiarySystemGroupedBackgroundColor": Value(light: (0xF2F2F7, 1), dark: (0x2C2C2E, 1), elevated: 0x3A3A3C),
        "tableCellGroupedBackgroundColor": Value(light: (0xFFFFFF, 1), dark: (0x1C1C1E, 1), elevated: 0x2C2C2E),
        "tableCellPlainBackgroundColor": Value(light: (0xFFFFFF, 1), dark: (0x000000, 1), elevated: 0x1C1C1E),
        "opaqueSeparatorColor": Value(light: (0xC6C6C8, 1), dark: (0x38383A, 1)),
        "systemGrayColor": Value(light: (0x8E8E93, 1), dark: (0x8E8E93, 1)),
        // What a sheet or an alert dims the screen behind it with.
        "_alertControllerDimmingViewColor": Value(light: (0x000000, 0.2), dark: (0x000000, 0.48)),
    ]

    static func color(_ name: String, _ traits: UITraitCollection?) -> UIColor? {
        guard let v = values[name], traits?.accessibilityContrast != .high else { return nil }
        let dark = traits?.userInterfaceStyle == .dark
        var (rgb, alpha) = dark ? v.dark : v.light
        if dark, traits?.userInterfaceLevel == .elevated, let e = v.elevated { rgb = e }
        return UIColor(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    /// CoreUI's numbers for the label colors, which SwiftUI (`.primary`, `.secondary`) and UIKit ask it for.
    private static let coreUI: [Int: String] = [
        15: "labelColor", 16: "secondaryLabelColor", 17: "tertiaryLabelColor", 18: "quaternaryLabelColor",
    ]

    /// A CUIDesignColor of another color, in the same gamut.
    private static func design(_ color: CGColor, like answer: AnyObject) -> AnyObject? {
        let make = NSSelectorFromString("initWithColor:blendMode:displayGamut:"), gamut = NSSelectorFromString("displayGamut")
        guard let cls = object_getClass(answer), let get = class_getMethodImplementation(cls, gamut), class_getInstanceMethod(cls, gamut) != nil,
              let m = class_getInstanceMethod(cls, make), let blank = class_createInstance(cls, 0) as AnyObject? else { return nil }
        typealias Gamut = @convention(c) (AnyObject, Selector) -> Int
        typealias Make = @convention(c) (Unmanaged<AnyObject>, Selector, CGColor, Int32, Int) -> Unmanaged<AnyObject>?
        let own = unsafeBitCast(get, to: Gamut.self)(answer, gamut)
        // `init` takes over the reference it is given and hands one back.
        return unsafeBitCast(method_getImplementation(m), to: Make.self)(Unmanaged.passRetained(blank), make, color, 0, own)?.takeRetainedValue()
    }

    /// `+[CUIDesignLibrary colorWithTraits:error:]` and its newer form take a struct of 64-bit numbers (by reference,
    /// since it's large): the color, design system, palette, color scheme, contrast, and more.
    private static func installCoreUI() {
        guard let cls = NSClassFromString("CUIDesignLibrary").flatMap({ object_getClass($0) }) else { return }
        typealias Get = @convention(c) (AnyObject, Selector, UnsafePointer<Int>, UnsafeMutableRawPointer?) -> AnyObject?
        for name in ["colorWithTraits:error:", "colorWithTraits2:error:"] {
            Look.replace(cls, name, Get.self) { original, sel in
                let block: @convention(block) (AnyObject, UnsafePointer<Int>, UnsafeMutableRawPointer?) -> AnyObject? = { c, t, error in
                    let traits = UITraitCollection { $0.userInterfaceStyle = t[3] == 1 ? .dark : .light }
                    guard t[4] == 0, let color = coreUI[t[0]].flatMap({ color($0, traits) }), let answer = original(c, sel, t, error),
                          let out = design(color.cgColor, like: answer) else { return original(c, sel, t, error) }
                    return out
                }
                return block
            }
        }
    }

    static func install() {
        installCoreUI()
        // A switch without a tint is green on an iPhone, the accent color on the Mac.
        typealias Tint = @convention(c) (AnyObject, Selector) -> UIColor?
        Look.replace(NSClassFromString("UISwitchModernVisualElement"), "_defaultOnTintColor", Tint.self) { _, _ in
            { _ in .systemGreen } as @convention(block) (AnyObject) -> UIColor?
        }
        typealias Resolve = @convention(c) (AnyObject, Selector, UITraitCollection?) -> UIColor?
        let systemName = NSSelectorFromString("_systemColorName")
        for name in ["UIMacSystemColor", "UIDynamicSystemColor", "UIDynamicCatalogSystemColor"] {
            guard let cls = NSClassFromString(name), class_getInstanceMethod(cls, systemName) != nil else { continue }
            Look.replace(cls, "_resolvedColorWithTraitCollection:", Resolve.self) { original, sel in
                let block: @convention(block) (AnyObject, UITraitCollection?) -> UIColor? = { c, traits in
                    (c.perform(systemName)?.takeUnretainedValue() as? String).flatMap { color($0, traits) } ?? original(c, sel, traits)
                }
                return block
            }
        }
    }
}

// MARK: - Device

/// The device the canvas is of. A render sets it per picture, a test host has the one of its canvas.
enum Device {
    /// Pixels per point: an iPhone SE and an iPad have 2.
    private(set) static var scale: CGFloat = 3
    /// An iPhone without a home button.
    private(set) static var hasHomeIndicator = true

    static func set(width: Double, height: Double) {
        let phone = width < 600, homeButton = height < 700
        scale = phone && !homeButton ? 3 : 2
        hasHomeIndicator = phone && !homeButton
    }

    static func install() {
        let env = ProcessInfo.processInfo.environment
        let canvas = (env["SIMLESS_UI_CANVAS"] ?? env["SIMLESS_UNIT_CANVAS"] ?? "").split(separator: ",").compactMap { Double($0) }
        if canvas.count >= 2 { set(width: canvas[0], height: canvas[1]) }
        typealias Get = @convention(c) (AnyObject, Selector) -> CGFloat
        for name in ["scale", "nativeScale"] {
            Look.replace(UIScreen.self, name, Get.self) { _, _ in
                let block: @convention(block) (AnyObject) -> CGFloat = { _ in scale }
                return block
            }
        }
        NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let w = note.object as? UIWindow, !w.traitOverrides.contains(UITraitDisplayScale.self) else { return }
                w.traitOverrides.displayScale = scale
                // The Mac paints buttons and glass gray in a window that isn't in front; an iPhone's app always is.
                w.traitOverrides.activeAppearance = .active
            }
        }
    }
}

// MARK: - Home indicator

/// What UIKit asks the screen about the home indicator, which a Mac's has no answer to: a tab bar
/// keeps 21 pt under it on an iPhone, but kept the whole 34 pt safe area here and stood 13 pt too high.
enum HomeIndicator {
    static func install() {
        typealias Flag = @convention(c) (AnyObject, Selector) -> Bool
        typealias Length = @convention(c) (AnyObject, Selector) -> CGFloat
        typealias Insets = @convention(c) (AnyObject, Selector) -> UIEdgeInsets
        typealias Info = @convention(c) (AnyObject, Selector) -> AnyObject?
        Look.replace(UIScreen.self, "_isEmbeddedScreen", Flag.self) { original, sel in
            { Device.hasHomeIndicator || original($0, sel) } as @convention(block) (AnyObject) -> Bool
        }
        let sel = NSSelectorFromString("_displayInfoProvider")
        guard let m = class_getInstanceMethod(UIScreen.self, sel) else { return }
        guard let info = unsafeBitCast(method_getImplementation(m), to: Info.self)(UIScreen.main, sel) else { return }
        Look.replace(object_getClass(info), "homeAffordanceOverlayAllowance", Length.self) { original, sel in
            { Device.hasHomeIndicator ? 21 : original($0, sel) } as @convention(block) (AnyObject) -> CGFloat
        }
        Look.replace(object_getClass(info), "safeAreaInsetsPortrait", Insets.self) { original, sel in
            {
                var insets = original($0, sel)
                if Device.hasHomeIndicator { insets.bottom = 34 }
                return insets
            } as @convention(block) (AnyObject) -> UIEdgeInsets
        }
    }
}

// MARK: - Sheets

/// SwiftUI puts a sheet in the middle of the screen on the Mac (placement 2), as a form sheet is on an
/// iPad; on an iPhone every sheet comes up from the bottom edge, which is UIKit's own choice (0).
enum Sheets {
    /// While the root view's own insets are worked out.
    private static var forRoot = false
    private static var root: UIViewController? { (UIAutomation.renderWindow ?? Picture.source)?.rootViewController }
    private static func withoutWindow<T>(_ body: () -> T) -> T {
        let outer = forRoot
        forRoot = true
        defer { forRoot = outer }
        return body()
    }

    static func install() {
        typealias Set = @convention(c) (UIPresentationController, Selector, Int) -> Void
        for name in ["setPreferredPlacement:", "_setPreferredPlacement:"] {
            Look.replace(UISheetPresentationController.self, name, Set.self) { original, sel in
                { sheet, placement in
                    // Set before the sheet has its traits, so the screen it comes from tells which device this is.
                    let phone = sheet.presentingViewController.traitCollection.userInterfaceIdiom == .phone
                    original(sheet, sel, placement == 2 && phone ? 0 : placement)
                } as @convention(block) (UIPresentationController, Int) -> Void
            }
        }
        // A sheet ends below the status bar, which it asks the window about. The render window is the Mac's and has
        // no safe area; its root has the device's as additional insets.
        // That root itself works its insets out from the window's, by way of the views it is in, and must not get them twice.
        typealias InSuperview = @convention(c) (UIView, Selector, UIView?) -> UIEdgeInsets
        Look.replace(UIView.self, "_safeAreaInsetsInSuperview:", InSuperview.self) { original, sel in
            { view, superview in
                guard Thread.isMainThread, let own = root?.viewIfLoaded, own.isDescendant(of: view) else { return original(view, sel, superview) }
                return withoutWindow { original(view, sel, superview) }
            } as @convention(block) (UIView, UIView?) -> UIEdgeInsets
        }
        typealias Update = @convention(c) (UIViewController, Selector) -> Void
        Look.replace(UIViewController.self, "_updateContentOverlayInsetsFromParentIfNecessary", Update.self) { original, sel in
            { controller in
                guard Thread.isMainThread, root === controller else { return original(controller, sel) }
                withoutWindow { original(controller, sel) }
            } as @convention(block) (UIViewController) -> Void
        }
        typealias Insets = @convention(c) (UIWindow, Selector) -> UIEdgeInsets
        Look.replace(UIWindow.self, "safeAreaInsets", Insets.self) { original, sel in
            { window in
                let own = original(window, sel)
                guard own == .zero, !forRoot, let root = (window === UIAutomation.renderWindow ? window : Picture.source)?.rootViewController else { return own }
                return window === UIAutomation.renderWindow || Picture.isSnapshot(window) ? root.additionalSafeAreaInsets : own
            } as @convention(block) (UIWindow) -> UIEdgeInsets
        }
    }
}

// MARK: - Followers

/// A tab bar's glass gets its size from animations that only the window server works out (CAMatchPropertyAnimation),
/// so in a picture of a hidden window it had none. Its layer gets the values themselves instead.
enum Followers {
    private final class Leader {
        weak var layer: CALayer?
        let path: String
        init(_ layer: CALayer, _ path: String) { (self.layer, self.path) = (layer, path) }
    }

    private static var leadersKey = 0
    private static var settling = Set<ObjectIdentifier>()

    static func install() {
        typealias Add = @convention(c) (CALayer, Selector, CAAnimation?, NSString?) -> Void
        Look.replace(NSClassFromString("CASDFElementLayer"), "addAnimation:forKey:", Add.self) { original, sel in
            { layer, animation, key in
                guard let animation, NSStringFromClass(type(of: animation)).hasPrefix("CAMatch"),
                      let path = animation.value(forKey: "keyPath") as? String,
                      let source = animation.value(forKey: "sourceLayer") as? CALayer else { return original(layer, sel, animation, key) }
                let others = leaders(layer).filter { $0.path != path }
                objc_setAssociatedObject(layer, &leadersKey, others + [Leader(source, path)], .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                follow(layer)
                // UIKit adds them before the glass is in the window, and its place is known only then.
                if let view = layer.delegate as? UIView { followLayout(of: type(of: view)) }
            } as @convention(block) (CALayer, CAAnimation?, NSString?) -> Void
        }
    }

    static func settle(in layer: CALayer) {
        follow(layer)
        layer.sublayers?.forEach(settle)
    }

    private static func leaders(_ layer: CALayer) -> [Leader] { objc_getAssociatedObject(layer, &leadersKey) as? [Leader] ?? [] }

    private static func followLayout(of cls: AnyClass) {
        guard settling.insert(ObjectIdentifier(cls)).inserted else { return }
        typealias Event = @convention(c) (UIView, Selector) -> Void
        for name in ["didMoveToWindow", "layoutSubviews"] {
            Look.replace(cls, name, Event.self) { original, sel in
                { view in
                    original(view, sel)
                    follow(view.layer)
                } as @convention(block) (UIView) -> Void
            }
        }
    }

    private static func follow(_ layer: CALayer) {
        let leaders = leaders(layer)
        guard !leaders.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for leader in leaders {
            guard let source = leader.layer else { continue }
            if leader.path == "position" {
                guard let parent = layer.superlayer else { continue }
                let b = source.bounds, anchor = layer.anchorPoint
                layer.position = source.convert(CGPoint(x: b.minX + b.width * anchor.x, y: b.minY + b.height * anchor.y), to: parent)
            } else {
                layer.setValue(source.value(forKeyPath: leader.path), forKeyPath: leader.path)
            }
        }
        CATransaction.commit()
    }
}

// MARK: - Pictures

enum Picture {
    private static weak var moved: UIView?
    static var isDrawing: Bool { moved != nil }
    /// The window whose view is being drawn.
    private(set) static weak var source: UIWindow?
    static func isSnapshot(_ window: UIWindow) -> Bool { NSStringFromClass(type(of: window)) == "_UISnapshotWindow" }
    private static let visibility = NSSelectorFromString("_notifySubtreeVisibilityDidChange:isRoot:")

    static func install() {
        typealias Notify = @convention(c) (UIView, Selector, Int, Bool) -> Void
        Look.replace(UIView.self, NSStringFromSelector(visibility), Notify.self) { original, sel in
            { view, state, isRoot in
                if let moved, view === moved || view is UIWindow { return }
                original(view, sel, state, isRoot)
            } as @convention(block) (UIView, Int, Bool) -> Void
        }
        // The other window has the Mac's size and traits: a sheet laid itself out for an iPad, and in light mode, while it was drawn.
        typealias Add = @convention(c) (UIWindow, Selector, UIView) -> Void
        Look.replace(NSClassFromString("_UISnapshotWindow"), "addSubview:", Add.self) { original, sel in
            { window, view in
                if let own = view.window, view === moved { MainActor.assumeIsolated { copyTraits(of: own, to: window) } }
                original(window, sel, view)
            } as @convention(block) (UIWindow, UIView) -> Void
        }
    }

    @MainActor private static func copyTraits(of own: UIWindow, to window: UIWindow) {
        window.frame = own.frame
        let traits = own.traitCollection
        window.traitOverrides.userInterfaceIdiom = traits.userInterfaceIdiom
        window.traitOverrides.horizontalSizeClass = traits.horizontalSizeClass
        window.traitOverrides.verticalSizeClass = traits.verticalSizeClass
        window.traitOverrides.userInterfaceStyle = traits.userInterfaceStyle
        window.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
        window.traitOverrides.displayScale = traits.displayScale
        window.traitOverrides.activeAppearance = traits.activeAppearance
        // A film stands still in time (Film.swift): the other window would draw its own moment.
        (window.layer.speed, window.layer.timeOffset) = (own.layer.speed, own.layer.timeOffset)
    }

    /// Tells the views that they are in sight, as they are on an iPhone when the screen is taken: glass
    /// that missed it (its screen faded in while the window wasn't drawn) comes back.
    @MainActor private static func show(_ view: UIView) {
        typealias Notify = @convention(c) (UIView, Selector, Int, Bool) -> Void
        guard let m = class_getInstanceMethod(UIView.self, visibility) else { return }
        unsafeBitCast(method_getImplementation(m), to: Notify.self)(view, visibility, 1, true)
        view.window?.layoutIfNeeded()
    }

    /// UIKit draws a hidden window's view by moving it to another window and back, and the tab bar then takes its glass
    /// away. So the moved view doesn't tell its subviews, and what is drawn behind it stays under it.
    @MainActor static func draw(_ view: UIView, in rect: CGRect, over behind: CGImage? = nil) {
        let backdrop = behind.map { image in
            let layer = CALayer()
            layer.contents = image
            layer.frame = view.bounds
            return layer
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let backdrop { view.layer.insertSublayer(backdrop, at: 0) }
        CATransaction.commit()
        defer { backdrop?.removeFromSuperlayer() }
        // What SwiftUI animates moves on only when it lays out, and nothing asks a hidden window to.
        view.setNeedsLayout()
        view.window?.layoutIfNeeded()
        show(view)
        Followers.settle(in: view.layer)
        (moved, source) = (view, view.window)
        defer { (moved, source) = (nil, nil) }
        // Afterwards UIKit can put the view back in front of its siblings: the app's screen then hid its own sheet, in the
        // next picture and for touches.
        let parent = view.superview, place = parent?.subviews.firstIndex(of: view)
        view.drawHierarchy(in: rect, afterScreenUpdates: true)
        if let parent, let place, view.superview === parent, parent.subviews.firstIndex(of: view) != place { parent.insertSubview(view, at: place) }
    }

    /// The screen as an iPhone's screenshot: every window's views, the keyboard and the status bar, in sRGB (the Mac's
    /// Display P3 made every color duller in a viewer that ignores the profile), at the device's scale.
    @MainActor static func screen(_ windows: [UIWindow], bounds: CGRect) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = Device.scale
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            for (n, window) in windows.enumerated() {
                // A window that is never ordered on screen (the render host's) draws nothing as a whole, so each of
                // its views is drawn in turn: the app's root, then a presented sheet's or alert's container above it.
                for view in window.subviews where !view.isHidden && view.alpha > 0 {
                    let rect = view.convert(view.bounds, to: window).offsetBy(dx: window.frame.minX, dy: window.frame.minY)
                    let first = n == 0 && view === window.subviews.first
                    draw(view, in: rect, over: !first && rect == bounds ? context.currentImage.cgImage : nil)
                }
            }
            if Keyboard.visible {
                KeyboardPicture.draw(in: Keyboard.frame(), for: Keyboard.firstResponder() as? UITextInputTraits,
                                     dark: windows.first?.rootViewController?.traitCollection.userInterfaceStyle == .dark)
                if let a = Keyboard.accessoryView, a.window != nil { draw(a, in: a.convert(a.bounds, to: nil)) }
            }
            if let root = windows.first?.rootViewController { StatusBar.draw(in: bounds, root: root) }
        }
    }
}

/// SimlessKit's picture of the window its fixture is in, as PNG data, retained; the kit draws its own without this.
@_cdecl("simless_runtime_picture")
public func simlessRuntimePicture(_ window: UnsafeMutableRawPointer, _ width: Double, _ height: Double) -> UnsafeMutableRawPointer? {
    guard Look.isOn else { return nil }
    return MainActor.assumeIsolated {
        UIAutomation.renderWindow = Unmanaged<UIWindow>.fromOpaque(window).takeUnretainedValue()
        let image = Picture.screen(UIAutomation.appWindows, bounds: CGRect(x: 0, y: 0, width: width, height: height))
        return image.pngData().map { Unmanaged.passRetained($0 as NSData).toOpaque() }
    }
}

/// SimlessKit tells which device the next render is for, before it lays the fixture out.
@_cdecl("simless_runtime_device")
public func simlessRuntimeDevice(_ width: Double, _ height: Double) -> Double {
    guard Look.isOn else { return 2 }
    Device.set(width: width, height: height)
    return Double(Device.scale)
}
