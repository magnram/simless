// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import QuartzCore
import UIKit

@_silgen_name("simless_clock_set") private func simless_clock_set(_ t: Double)
@_silgen_name("simless_clock_real") private func simless_clock_real() -> Double
@_silgen_name("simless_clock_next") private func simless_clock_next() -> Double
@_silgen_name("simless_clock_held") private func simless_clock_held() -> Double

/// `simless film`: what moves after a step, 60 frames for each second of it. The app's clock stands still
/// (clock.c for SwiftUI and UIKit, a paused window layer for Core Animation) and goes on one frame at a time,
/// however long the picture of a frame takes. The curves are the app's own: each frame is worked out for its time.
@MainActor
enum Film {
    private static var now = 0.0
    static var isHeld: Bool { now > 0 }
    private static var on = false
    /// Lets the clock go when no film follows: whoever held it can be gone. It counts real time.
    private static var limit: Timer?
    private static var windows: [UIWindow] = []
    private static var before: [(String, CGRect)] = []
    private static var motion = Motion()
    private static var shots: [Shot] = []
    private static let encoding = OperationQueue()

    private final class Shot: @unchecked Sendable { var png: Data? }

    static func handle(_ cmd: String, _ req: [String: Any]) -> [String: Any] {
        switch cmd {
        case "frames.hold":
            hold()
            return ["ok": true]
        case "frames.film":
            return film(fps: req["fps"] as? Double ?? 60, length: (req["length"] as? Double ?? 3000) / 1000,
                        fixed: req["fixed"] as? Bool ?? false, pictures: req["pictures"] as? Bool ?? true)
        case "frames.shot":
            encoding.waitUntilAllOperationsAreFinished()
            guard let i = req["index"] as? Int, shots.indices.contains(i), let png = shots[i].png else { return ["ok": false, "error": "no such frame"] }
            shots[i].png = nil
            return ["ok": true, "png": png.base64EncodedString()]
        case "frames.release":
            release()
            return ["ok": true]
        default:
            return ["ok": false, "error": "unknown command \(cmd)"]
        }
    }

    /// Stops the clock, before the step.
    private static func hold() {
        release()
        // What was still fading in isn't part of the step.
        ScreenUpdates.apply()
        installDisplayLinks()
        installLayoutUpdates()
        installPhoneTransitions()
        installAppearance()
        on = true
        (motion, shots) = (Motion(), [])
        encoding.maxConcurrentOperationCount = 4
        // The first picture of a window takes longer and settles what was never drawn.
        _ = picture()
        // What the picture set off comes with the next turn of the run loop.
        StrictClock.run(0.02)
        appear()
        before = names()
        now = simless_clock_real()
        simless_clock_set(now)
        pause()
        Animations.start(at: now)
        motion.sample(windows, at: 0)
        let t = Timer(timeInterval: 30, repeats: false) { _ in MainActor.assumeIsolated { release() } }
        RunLoop.main.add(t, forMode: .common)
        limit = t
    }

    /// UIKit animates a push or a sheet only for a screen that has appeared, and in a window without a scene none does.
    private static func appear() {
        for w in UIAutomation.appWindows {
            guard let root = w.rootViewController, root.responds(to: NSSelectorFromString("_appearState")),
                  let state = root.value(forKey: "_appearState") as? Int, state != 2 else { continue }
            // 0 gone, 1 on its way in, 2 there, 3 on its way out.
            if state != 0 { root.endAppearanceTransition() }
            if state == 1 { continue }
            root.beginAppearanceTransition(true, animated: false)
            root.endAppearanceTransition()
        }
    }

    /// Core Animation's clock: a layer that stands still at a time of our own. Windows that come up meanwhile join.
    private static func pause() {
        for w in UIAutomation.appWindows where !windows.contains(where: { $0 === w }) { windows.append(w) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for w in windows { (w.layer.speed, w.layer.timeOffset, w.layer.beginTime) = (0, now, 0) }
        CATransaction.commit()
        CATransaction.flush()
    }

    private static func release() {
        limit?.invalidate()
        limit = nil
        on = false
        guard now > 0 else { return }
        // The clock never goes back: the film can have been faster than the time it took.
        while simless_clock_real() < now { StrictClock.run(0.01) }
        Animations.stop()
        now = 0
        simless_clock_set(0)
        for w in windows { (w.layer.speed, w.layer.timeOffset, w.layer.beginTime) = (1, 0, 0) }
        CATransaction.flush()
        windows = []
    }

    private static func film(fps: Double, length: Double, fixed: Bool, pictures: Bool) -> [String: Any] {
        guard now > 0 else { return ["ok": false, "error": "the clock isn't held"] }
        limit?.invalidate()
        defer { release() }
        let start = now, began = Date()
        var still = 0, count = 0, busy = "", rests = false, last: Data?, same: [Int] = []
        repeat {
            if count > 0 {
                now = start + Double(count) / fps
                simless_clock_set(now)
            }
            // The app's own work for this moment: what waited for the clock, and what SwiftUI changes for it.
            StrictClock.run(0.002)
            pause()
            layOut()
            Animations.advance(to: now, windows: windows)
            Animations.tick()
            let (stirred, image) = Animations.shown(windows) { (motion.sample(windows, at: now - start), pictures ? picture() : nil) }
            var moved = stirred
            if let image {
                let shot = Shot()
                shots.append(shot)
                let bytes = image.cgImage?.dataProvider?.data as Data?
                if bytes != last, !moved { moved = true; motion.redrawn() }
                if bytes == last { same.append(count) }
                last = bytes
                while encoding.operationCount > 8 { Thread.sleep(forTimeInterval: 0.002) }
                encoding.addOperation { shot.png = image.pngData() }
            }
            // Something the app put off for up to half a second belongs to the step, but a timer that comes again and
            // again must not keep the film going.
            let timer = Double(still) / fps < 0.75 && (0...0.5).contains(simless_clock_next())
            let waits = moved ? motion.stirred : Animations.running ? "an animation runs" : ""
            if !waits.isEmpty { busy = waits }
            still = waits.isEmpty ? still + 1 : 0
            count += 1
            rests = Double(still) / fps >= 0.25 && !timer
            // At rest for a quarter of a second, or the time is up.
        } while Double(count) / fps <= length && (fixed || !rests)
        let after = names()
        return ["ok": true, "times": motion.times.dropFirst().map { $0 * 1000 }, "pictures": shots.count, "stillMoving": !rests, "busy": busy, "same": same,
                "seconds": Date().timeIntervalSince(began), "tracks": motion.report(before: before, after: after)]
    }

    /// SwiftUI works an animation out when it lays a hosting view out, and nothing asks a hidden window to.
    private static func layOut() {
        func visit(_ v: UIView) {
            if NSStringFromClass(type(of: v)).contains("HostingView") { v.setNeedsLayout() }
            v.subviews.forEach(visit)
        }
        for w in windows { visit(w); w.layoutIfNeeded() }
        CATransaction.flush()
    }

    private static func picture() -> UIImage? {
        guard let w = UIAutomation.renderWindow else { return nil }
        return Picture.screen(UIAutomation.appWindows, bounds: w.bounds)
    }

    private static func names() -> [(String, CGRect)] {
        Snapshotter.take().0.compactMap { n in
            guard let name = n["label"] as? String ?? (n["id"] as? String).map({ "#\($0)" }), let f = n["frame"] as? [Double] else { return nil }
            return (name, CGRect(x: f[0], y: f[1], width: f[2], height: f[3]))
        }
    }

    /// An iPhone's display link updates SwiftUI's views, and here only a layout does (`layOut`). In a layout SwiftUI
    /// turns UIKit's animations off, so a push or a sheet came without one. The app's own `performWithoutAnimation`,
    /// and a transaction that disables animations, still do what they say.
    private static var layoutUpdates = false
    private static func installLayoutUpdates() {
        guard !layoutUpdates, let meta = object_getClass(UIView.self) else { return }
        layoutUpdates = true
        typealias Perform = @convention(c) (AnyClass, Selector, @convention(block) () -> Void) -> Void
        Look.replace(meta, "performWithoutAnimation:", Perform.self) { original, sel in
            { cls, work in
                let bySwiftUI = MainActor.assumeIsolated { now > 0 } && calledBySwiftUI()
                if bySwiftUI { work() } else { original(cls, sel, work) }
            } as @convention(block) (AnyClass, @convention(block) () -> Void) -> Void
        }
    }

    /// A picture moves the screen's view to another window and back, and UIKit told its controllers that they
    /// disappeared: a push in the middle of its transition was cut off.
    private static var appearance = false
    private static func installAppearance() {
        guard !appearance else { return }
        appearance = true
        typealias Will = @convention(c) (UIViewController, Selector, UIWindow?) -> Void
        Look.replace(UIViewController.self, "viewWillMoveToWindow:", Will.self) { original, sel in
            { controller, window in
                if MainActor.assumeIsolated({ on }), Picture.isDrawing { return }
                original(controller, sel, window)
            } as @convention(block) (UIViewController, UIWindow?) -> Void
        }
        typealias Did = @convention(c) (UIViewController, Selector, UIWindow?, Bool) -> Void
        for cls in [UINavigationController.self, UIViewController.self] as [AnyClass] {
            Look.replace(cls, "viewDidMoveToWindow:shouldAppearOrDisappear:", Did.self) { original, sel in
                { controller, window, appears in
                    if MainActor.assumeIsolated({ on }), Picture.isDrawing { return }
                    original(controller, sel, window, appears)
                } as @convention(block) (UIViewController, UIWindow?, Bool) -> Void
            }
        }
    }

    /// What SwiftUI asks a window's scene before it animates a push.
    private final class ActiveScene: NSObject {
        @objc let activationState = 0
    }

    /// Three answers the Mac gives in its own way. A sheet faded in with the Mac's transition instead of an iPhone's or
    /// iPad's, SwiftUI animates a push only in a window whose scene is active, and a page that comes in was as wide as
    /// the Mac's screen in its first frame.
    private static var phoneTransitions = false
    private static func installPhoneTransitions() {
        guard !phoneTransitions else { return }
        phoneTransitions = true
        typealias Flag = @convention(c) (UIPresentationController, Selector) -> Bool
        Look.replace(UISheetPresentationController.self, "_prefersiOSStyling", Flag.self) { original, sel in
            { sheet in
                MainActor.assumeIsolated { now > 0 } || original(sheet, sel)
            } as @convention(block) (UIPresentationController) -> Bool
        }
        typealias Bounds = @convention(c) (UIScreen, Selector) -> CGRect
        for name in ["bounds", "_referenceBounds"] {
            Look.replace(UIScreen.self, name, Bounds.self) { original, sel in
                { screen in
                    let canvas = Thread.isMainThread ? MainActor.assumeIsolated { now > 0 ? UIAutomation.renderWindow?.bounds : nil } : nil
                    return canvas ?? original(screen, sel)
                } as @convention(block) (UIScreen) -> CGRect
            }
        }
        let active = ActiveScene()
        typealias Scene = @convention(c) (UIWindow, Selector) -> AnyObject?
        Look.replace(UIWindow.self, "windowScene", Scene.self) { original, sel in
            { window in
                let own = original(window, sel)
                guard own == nil, Thread.isMainThread, MainActor.assumeIsolated({ now > 0 && window === UIAutomation.renderWindow }) else { return own }
                for address in Thread.callStackReturnAddresses.dropFirst().prefix(5) {
                    var info = Dl_info()
                    guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let name = info.dli_sname.map({ String(cString: $0) }) else { continue }
                    if name.contains("NavigationStackCoordinator") { return active }
                }
                return nil
            } as @convention(block) (UIWindow) -> AnyObject?
        }
    }

    /// The first caller outside this runtime and the frameworks' glue.
    private nonisolated static func calledBySwiftUI() -> Bool {
        for address in Thread.callStackReturnAddresses.dropFirst().prefix(8) {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let file = info.dli_fname else { continue }
            let name = String(cString: file).split(separator: "/").last.map(String.init) ?? ""
            if name.hasPrefix("SimlessRuntime") || name.hasPrefix("libobjc") || name == "Foundation" { continue }
            return name == "SwiftUI" || name == "SwiftUICore"
        }
        return false
    }

    /// A display link tells its frame's time, which must be the film's.
    private static var displayLinks = false
    private static func installDisplayLinks() {
        guard !displayLinks else { return }
        displayLinks = true
        typealias Get = @convention(c) (AnyObject, Selector) -> Double
        for name in ["timestamp", "targetTimestamp"] {
            Look.replace(CADisplayLink.self, name, Get.self) { original, sel in
                { link in
                    // UIKit asks from a thread of its own too.
                    let held = simless_clock_held()
                    return held > 0 ? held : original(link, sel)
                } as @convention(block) (AnyObject) -> Double
            }
        }
    }
}
