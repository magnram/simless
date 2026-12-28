// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import QuartzCore
import UIKit

@_silgen_name("simless_clock_held") private func simless_clock_held() -> Double

/// Core Animation's part of a film (Film.swift): what UIKit animates. The render window has no scene, so its layers
/// are in no Core Animation context: `presentation()` is nil there and an animation is over before it began. While a
/// film is taken, animations are kept here instead of in their layers. Each has a stand-in layer in a context of its
/// own that never leaves the process, where Core Animation works out the values for the film's time. The real layers
/// get those values for as long as it takes to look at a frame, and their own back.
@MainActor
enum Animations {
    private final class Entry {
        weak var layer: CALayer?
        let key: String, animation: CAAnimation
        /// In the film's time.
        let begin: Double, end: Double
        let standIn = CALayer(), paths: [String]
        var began = false, ended = false, wasShown = false

        @MainActor init(_ layer: CALayer, _ key: String, _ animation: CAAnimation, now: Double) {
            (self.layer, self.key, self.animation) = (layer, key, animation)
            // A delay is a begin time in the layer's own time, which stands still at `now` with the window's.
            // UIKit's own are counted from when they are added, which Core Animation calls relative.
            let mode = NSSelectorFromString("beginTimeMode")
            let relative = animation.responds(to: mode) ? animation.value(forKey: "beginTimeMode") as? String == "relative" : animation.beginTime < 1000
            begin = animation.beginTime == 0 || relative ? now + animation.beginTime : animation.beginTime
            let once = animation.duration + (animation.autoreverses ? animation.duration : 0)
            let whole = animation.repeatDuration > 0 ? animation.repeatDuration : once * Double(max(1, animation.repeatCount))
            end = begin + whole / Double(animation.speed > 0 ? animation.speed : 1)
            paths = Set(Self.keyPaths(animation)).sorted()
            let copy = animation.copy() as! CAAnimation
            (copy.delegate, copy.beginTime, copy.isRemovedOnCompletion) = (nil, begin, false)
            if animation.responds(to: mode) { copy.setValue("absolute", forKey: "beginTimeMode") }
            standIn.name = "film"
            standIn.add(copy, forKey: "film")
        }

        /// What it changes: a whole property (`transform` for `transform.scale`), or one value of a filter.
        private static func keyPaths(_ a: CAAnimation) -> [String] {
            if let g = a as? CAAnimationGroup { return (g.animations ?? []).flatMap(keyPaths) }
            guard let path = (a as? CAPropertyAnimation)?.keyPath else { return [] }
            return [path.lowercased().contains("filter") ? path : String(path.prefix { $0 != "." })]
        }
    }

    private static var entries: [Entry] = []
    private static var installed = false
    private(set) static var on = false
    private static var now = 0.0
    private static let root = CALayer()
    private static var context: NSObject?
    /// Whether one is running or waits for its delay; an endless one doesn't count.
    static var running: Bool { entries.contains { !$0.ended && $0.end - $0.begin < 1000 } }

    static func start(at time: Double) {
        install()
        (now, on, entries) = (time, true, [])
        if context == nil, let c = NSClassFromString("CAContext") as? NSObject.Type {
            context = c.perform(NSSelectorFromString("localContext"))?.takeUnretainedValue() as? NSObject
            context?.setValue(root, forKey: "layer")
        }
        root.speed = 0
    }

    /// UIKit's own springs (a push, a tab's lens) don't use Core Animation's animations: UIKit works the values out itself
    /// at each tick of a display link, on a thread of its own, and hands them to the layers as presentation modifiers.
    private final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var last = 0.0, real = 0.0
        func came(for time: Double) { lock.withLock { (last, real) = (time, ProcessInfo.processInfo.systemUptime) } }
        /// The film's time of the last tick, and whether there was one just now.
        var state: (last: Double, runs: Bool) { lock.withLock { (last, ProcessInfo.processInfo.systemUptime - real < 0.1) } }
    }
    private static let ticks = Ticks()

    /// Waits for the values of this frame's time, and lets what is over by then tell the app.
    static func tick() {
        let began = ProcessInfo.processInfo.systemUptime
        while ticks.state.runs, ticks.state.last < now, ProcessInfo.processInfo.systemUptime - began < 0.05 { StrictClock.run(0.001) }
        StrictClock.run(0.001)
    }

    private static func modified(_ value: Any?, by m: NSObject) -> Any? {
        let new = m.value(forKey: "value")
        guard m.value(forKey: "additive") as? Bool == true else { return new }
        // A number is an NSValue too, so it comes first.
        if let a = value as? NSNumber, let b = new as? NSNumber { return a.doubleValue + b.doubleValue }
        guard let a = value as? NSValue, let b = new as? NSValue else { return new }
        switch String(cString: b.objCType) {
        case let t where t.hasPrefix("{CGPoint"): return CGPoint(x: a.cgPointValue.x + b.cgPointValue.x, y: a.cgPointValue.y + b.cgPointValue.y)
        case let t where t.hasPrefix("{CGRect"):
            let (r, d) = (a.cgRectValue, b.cgRectValue)
            return CGRect(x: r.minX + d.minX, y: r.minY + d.minY, width: r.size.width + d.size.width, height: r.size.height + d.size.height)
        case let t where t.hasPrefix("{CATransform3D"): return CATransform3DConcat(b.caTransform3DValue, a.caTransform3DValue)
        default: return new
        }
    }

    private static func modifiers(under layer: CALayer, _ found: (CALayer, NSObject, String) -> Void) {
        for m in layer.value(forKey: "presentationModifiers") as? [NSObject] ?? [] where m.value(forKey: "enabled") as? Bool != false {
            if let path = m.value(forKey: "keyPath") as? String { found(layer, m, path) }
        }
        layer.sublayers?.forEach { modifiers(under: $0, found) }
    }

    /// Moves on to `time`, and tells the ones that are over by then.
    static func advance(to time: Double, windows: [UIWindow]) {
        now = time
        for e in entries where !e.began {
            e.began = true
            e.animation.delegate?.animationDidStart?(e.animation)
        }
        // What a finished one's delegate starts belongs to this frame too.
        let over = entries.filter { e in
            guard let layer = e.layer else { return true }
            var top = layer
            while let up = top.superlayer { top = up }
            let shown = windows.contains { $0.layer === top }
            if shown { e.wasShown = true }
            // Core Animation drops the animations of a layer that leaves the screen.
            return !e.ended && (e.end <= time + 1e-6 || e.wasShown && !shown)
        }
        for e in over { stop(e, finished: e.end <= time + 1e-6) }
        // One that isn't removed when it is over holds its last value until the app removes it.
        entries.removeAll { e in e.ended && (e.animation.isRemovedOnCompletion || e.layer == nil || e.end > time + 1e-6) }
    }

    private static func stop(_ e: Entry, finished: Bool) {
        guard !e.ended else { return }
        e.ended = true
        e.animation.delegate?.animationDidStop?(e.animation, finished: finished)
    }

    /// What a layer shows for as long as a frame is looked at, and the value it has of its own.
    private struct Pin { let layer: CALayer; var own: [String: Any?]; var shown: [String: Any?] }
    private static var pins: [ObjectIdentifier: Pin] = [:]

    private static func quietly(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    /// Runs `body` with every layer where it is at this time.
    static func shown<T>(_ windows: [UIWindow], _ body: () -> T) -> T {
        var next: [ObjectIdentifier: Pin] = [:]
        quietly {
            root.timeOffset = now
            for e in entries where e.layer != nil && e.standIn.superlayer == nil { root.addSublayer(e.standIn) }
        }
        // Several animations of one property build on each other, in the order they came.
        for e in entries {
            guard let layer = e.layer else { continue }
            quietly { for p in e.paths { e.standIn.setValue(layer.value(forKeyPath: p), forKeyPath: p) } }
            CATransaction.flush()
            guard let value = e.standIn.presentation() else { continue }
            var pin = next[ObjectIdentifier(layer)] ?? Pin(layer: layer, own: [:], shown: [:])
            for p in e.paths {
                if pin.own[p] == nil { pin.own[p] = .some(layer.value(forKeyPath: p)) }
                pin.shown[p] = .some(value.value(forKeyPath: p))
                quietly { layer.setValue(value.value(forKeyPath: p), forKeyPath: p) }
            }
            next[ObjectIdentifier(layer)] = pin
        }
        for w in windows {
            modifiers(under: w.layer) { layer, m, path in
                var pin = next[ObjectIdentifier(layer)] ?? Pin(layer: layer, own: [:], shown: [:])
                let was = layer.value(forKeyPath: path), value = modified(was, by: m)
                if pin.own[path] == nil { pin.own[path] = .some(was) }
                pin.shown[path] = .some(value)
                quietly { layer.setValue(value, forKeyPath: path) }
                next[ObjectIdentifier(layer)] = pin
            }
        }
        pins = next
        defer {
            let last = pins
            pins = [:]
            quietly { for pin in last.values { for (p, v) in pin.own { pin.layer.setValue(v, forKeyPath: p) } } }
        }
        return body()
    }

    /// A picture lays the screen out, which puts a layer at its own values again: they are kept for later.
    private static func write(_ layer: CALayer, _ original: () -> Void) {
        guard !pins.isEmpty, var pin = pins.removeValue(forKey: ObjectIdentifier(layer)) else { return original() }
        quietly {
            for (p, v) in pin.own { layer.setValue(v, forKeyPath: p) }
            original()
            for p in pin.own.keys { pin.own[p] = .some(layer.value(forKeyPath: p)) }
            for (p, v) in pin.shown { layer.setValue(v, forKeyPath: p) }
        }
        pins[ObjectIdentifier(layer)] = pin
    }

    private static func installWrites() {
        typealias SetRect = @convention(c) (CALayer, Selector, CGRect) -> Void
        for name in ["setFrame:", "setBounds:"] {
            Look.replace(CALayer.self, name, SetRect.self) { original, sel in
                { layer, value in Thread.isMainThread ? MainActor.assumeIsolated { write(layer) { original(layer, sel, value) } } : original(layer, sel, value) } as @convention(block) (CALayer, CGRect) -> Void
            }
        }
        typealias SetPoint = @convention(c) (CALayer, Selector, CGPoint) -> Void
        Look.replace(CALayer.self, "setPosition:", SetPoint.self) { original, sel in
            { layer, value in Thread.isMainThread ? MainActor.assumeIsolated { write(layer) { original(layer, sel, value) } } : original(layer, sel, value) } as @convention(block) (CALayer, CGPoint) -> Void
        }
        typealias SetFloat = @convention(c) (CALayer, Selector, Float) -> Void
        Look.replace(CALayer.self, "setOpacity:", SetFloat.self) { original, sel in
            { layer, value in Thread.isMainThread ? MainActor.assumeIsolated { write(layer) { original(layer, sel, value) } } : original(layer, sel, value) } as @convention(block) (CALayer, Float) -> Void
        }
        typealias SetTransform = @convention(c) (CALayer, Selector, CATransform3D) -> Void
        Look.replace(CALayer.self, "setTransform:", SetTransform.self) { original, sel in
            { layer, value in Thread.isMainThread ? MainActor.assumeIsolated { write(layer) { original(layer, sel, value) } } : original(layer, sel, value) } as @convention(block) (CALayer, CATransform3D) -> Void
        }
    }

    /// Ends what still runs: the app's own values are the last ones already.
    static func stop() {
        on = false
        let left = entries
        entries = []
        for e in left {
            if !e.began { e.animation.delegate?.animationDidStart?(e.animation) }
            stop(e, finished: true)
        }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private static func add(_ animation: CAAnimation, _ layer: CALayer, _ key: String?) {
        let key = key ?? "film-\(entries.count)-\(ObjectIdentifier(animation).hashValue)"
        remove(layer, key)
        let own = animation.copy() as! CAAnimation
        // None given means the transaction's, as in a layer.
        if own.duration == 0 { own.duration = CATransaction.animationDuration() }
        entries.append(Entry(layer, key, own, now: now))
    }

    private static func remove(_ layer: CALayer, _ key: String? = nil) {
        let gone = entries.filter { $0.layer === layer && (key == nil || $0.key == key) }
        entries.removeAll { e in gone.contains { $0 === e } }
        for e in gone { stop(e, finished: false) }
    }

    private static func keep(_ animation: CAAnimation, _ layer: CALayer) -> Bool {
        on && Thread.isMainThread && (animation is CAPropertyAnimation || animation is CAAnimationGroup)
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        installWrites()
        // After each move to another window, which a picture is, UIKit drops these springs if the layer is in no context.
        typealias Drop = @convention(c) (UIView, Selector) -> Void
        Look.replace(UIView.self, "_removeAllRetargetableAnimationsIfDetatchedFromContext", Drop.self) { original, sel in
            { view in
                if Thread.isMainThread, MainActor.assumeIsolated({ on && view.window != nil }) { return }
                original(view, sel)
            } as @convention(block) (UIView) -> Void
        }
        typealias Fire = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        Look.replace(NSClassFromString("AnimationKit.InProcessAnimationManager"), "displayLinkFire:", Fire.self) { [ticks] original, sel in
            { manager, link in
                let time = simless_clock_held()
                original(manager, sel, link)
                ticks.came(for: time)
            } as @convention(block) (AnyObject, AnyObject) -> Void
        }
        typealias Add = @convention(c) (CALayer, Selector, CAAnimation, NSString?) -> Void
        Look.replace(CALayer.self, "addAnimation:forKey:", Add.self) { original, sel in
            { layer, animation, key in
                let kept = Thread.isMainThread && MainActor.assumeIsolated {
                    guard keep(animation, layer), !isStandIn(layer) else { return false }
                    add(animation, layer, key as String?)
                    return true
                }
                if !kept { original(layer, sel, animation, key) }
            } as @convention(block) (CALayer, CAAnimation, NSString?) -> Void
        }
        typealias Get = @convention(c) (CALayer, Selector, NSString) -> CAAnimation?
        Look.replace(CALayer.self, "animationForKey:", Get.self) { original, sel in
            { layer, key in
                let kept = Thread.isMainThread ? MainActor.assumeIsolated { on ? entries.last { $0.layer === layer && $0.key == key as String }?.animation : nil } : nil
                return kept ?? original(layer, sel, key)
            } as @convention(block) (CALayer, NSString) -> CAAnimation?
        }
        typealias Keys = @convention(c) (CALayer, Selector) -> NSArray?
        Look.replace(CALayer.self, "animationKeys", Keys.self) { original, sel in
            { layer in
                let own = original(layer, sel)
                guard Thread.isMainThread else { return own }
                let kept = MainActor.assumeIsolated { on ? entries.filter { $0.layer === layer }.map(\.key) : [] }
                return kept.isEmpty ? own : ((own as? [String] ?? []) + kept) as NSArray
            } as @convention(block) (CALayer) -> NSArray?
        }
        typealias Remove = @convention(c) (CALayer, Selector, NSString) -> Void
        Look.replace(CALayer.self, "removeAnimationForKey:", Remove.self) { original, sel in
            { layer, key in
                if Thread.isMainThread { MainActor.assumeIsolated { if on { remove(layer, key as String) } } }
                original(layer, sel, key)
            } as @convention(block) (CALayer, NSString) -> Void
        }
        typealias RemoveAll = @convention(c) (CALayer, Selector) -> Void
        Look.replace(CALayer.self, "removeAllAnimations", RemoveAll.self) { original, sel in
            { layer in
                if Thread.isMainThread { MainActor.assumeIsolated { if on { remove(layer) } } }
                original(layer, sel)
            } as @convention(block) (CALayer) -> Void
        }
    }

    /// Making an `Entry` puts its copy in a stand-in, which must reach Core Animation.
    private static func isStandIn(_ layer: CALayer) -> Bool { layer.delegate == nil && layer.superlayer == nil && layer.name == "film" }
}
