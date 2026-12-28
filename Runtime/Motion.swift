// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import QuartzCore
import UIKit

/// Where every layer is on the screen, frame by frame, as the animations have it (the presentation layers),
/// not where it ends. SwiftUI and UIKit both put what they show in layers and keep a layer through an
/// animation, so a layer's places over time are an element's motion.
@MainActor
final class Motion {
    struct State {
        /// On the screen, and in the layer around it.
        let rect: CGRect, local: CGRect
        /// The layer's own opacity, and that of everything around it too.
        let opacity: Double, seen: Double
    }

    final class Track {
        /// Held on to, all of them: a new layer at the address of one that is gone would be taken for it.
        private(set) var layers: [CALayer]
        var layer: CALayer { layers[layers.count - 1] }
        private(set) var remadeAt = -1
        func isNow(_ layer: CALayer, _ n: Int) { layers.append(layer); remadeAt = n }
        let parent: Int, kind: String
        let first: Int
        var states: [State?]
        /// It put something on the screen in some frame.
        var drew = false
        /// The portals it is shown through: a page's title sits in the bar, and moves with a portal of the page.
        var portals: Set<Int> = []
        /// What it was moved into later: a page goes into a card for as long as a push takes.
        var homes: Set<Int> = []
        @MainActor init(_ layer: CALayer, parent: Int, first: Int) {
            (layers, self.parent, self.first, states, kind) = ([layer], parent, first, Array(repeating: nil, count: first), Motion.kind(layer))
        }
    }

    private(set) var tracks: [Track] = []
    /// What moved last, for a film that doesn't come to rest.
    private(set) var stirred = ""
    private(set) var times: [Double] = []
    private var index: [ObjectIdentifier: Int] = [:]
    private var sources: [(portal: Int, source: ObjectIdentifier)] = []

    /// Notes where everything is; returns whether anything is somewhere else than in the frame before.
    @discardableResult
    func sample(_ windows: [UIWindow], at time: Double) -> Bool {
        let n = times.count
        times.append(time)
        var moved = false
        for window in windows {
            let root = window.layer.presentation() ?? window.layer
            visit(root, parent: -1, seen: 1, root: root, n, &moved)
        }
        for t in tracks where t.states.count == n {
            t.states.append(nil)
            if n > 0, t.states[n - 1] != nil { moved = true; stirred = "\(t.kind) went" }
        }
        for (portal, source) in sources { if let i = index[source] { tracks[i].portals.insert(portal) } }
        sources = []
        return moved
    }

    private func visit(_ layer: CALayer, parent: Int, seen: Double, root: CALayer, _ n: Int, _ moved: inout Bool) {
        let own = layer.model()
        guard !layer.isHidden else { return }
        let opacity = Double(layer.opacity), all = seen * opacity
        let frame = layer.frame, origin = layer.superlayer?.bounds.origin ?? .zero
        let state = State(rect: layer.convert(layer.bounds, to: root), local: frame.offsetBy(dx: -origin.x, dy: -origin.y), opacity: opacity, seen: all)
        let id = ObjectIdentifier(own)
        let i: Int
        if let known = index[id] { i = known } else if let again = remade(own, state, parent: parent, n) {
            i = again
            tracks[i].isNow(own, n)
            index[id] = i
        } else {
            i = tracks.count
            index[id] = i
            tracks.append(Track(own, parent: parent, first: n))
            if n > 0 { moved = true; stirred = "\(Self.kind(own)) came" }
        }
        let t = tracks[i]
        if parent != t.parent, parent >= 0 { t.homes.insert(parent) }
        if !t.drew, all > 0.01, Self.draws(layer) { t.drew = true }
        if NSStringFromClass(type(of: own)) == "CAPortalLayer", let source = own.value(forKey: "sourceLayer") as? CALayer { sources.append((i, ObjectIdentifier(source))) }
        if t.states.count == n {
            if let last = t.states.last ?? nil, Self.differ(last, state) { moved = true; stirred = "\(Self.kind(own)) moved" }
            t.states.append(state)
        }
        layer.sublayers?.forEach { visit($0, parent: i, seen: all, root: root, n, &moved) }
    }

    /// UIKit makes the layers of a glass or a lens again whenever it likes, each frame too: still the same glass,
    /// with the same things in it. A tab's icon and title are made again with the lens over them. Anything else is the
    /// same thing only where it was: a search field's text is made again in each layout.
    private func remade(_ layer: CALayer, _ state: State, parent: Int, _ n: Int) -> Int? {
        guard n > 0, parent >= 0 else { return nil }
        let kind = Self.kind(layer)
        let anywhere = tracks[parent].remadeAt == n || ["Glass", "Lens", "Portal", "SDF", "Backdrop", "Material"].contains(where: kind.contains)
            || ([parent] + around(parent)).contains(where: { tracks[$0].kind.contains("UITabButton") })
        func apart(_ i: Int) -> CGFloat {
            guard let r = tracks[i].states[n - 1]?.local else { return .infinity }
            return abs(r.minX - state.local.minX) + abs(r.minY - state.local.minY) + abs(r.width - state.local.width) + abs(r.height - state.local.height)
        }
        return tracks.indices.filter { i in
            let t = tracks[i]
            return t.parent == parent && t.kind == kind && t.states.count == n && t.states[n - 1] != nil && t.layer.superlayer !== layer.superlayer
                && (anywhere || apart(i) < 0.5 && t.states[n - 1]?.opacity == state.opacity)
        }.min { apart($0) < apart($1) }
    }

    /// The picture changed though no layer moved: a color, a text.
    func redrawn() { stirred = "the picture changes" }

    static func differ(_ a: State, _ b: State) -> Bool {
        abs(a.local.minX - b.local.minX) > 0.01 || abs(a.local.minY - b.local.minY) > 0.01 || abs(a.local.width - b.local.width) > 0.01
            || abs(a.local.height - b.local.height) > 0.01 || abs(a.opacity - b.opacity) > 0.001
    }

    /// The tracks of what moved, came or went by itself, not only along with what is around it. `names` are
    /// the elements on screen before and after, with their places.
    func report(before: [(String, CGRect)], after: [(String, CGRect)]) -> [[String: Any]] {
        let screen = CGRect(x: 0, y: 0, width: 10_000, height: 10_000)
        let drawing = Set(tracks.indices.filter { tracks[$0].drew }.flatMap { [$0] + around($0) })
        return tracks.enumerated().compactMap { i, t in
            let shown = t.states.compactMap { $0 }
            guard shown.contains(where: { $0.seen > 0.01 && $0.rect.intersects(screen) && $0.rect.width > 0.5 && $0.rect.height > 0.5 }) else { return nil }
            let whole = t.states.allSatisfy { $0 != nil }
            var changes = false
            if whole { for (a, b) in zip(shown, shown.dropFirst()) where Self.differ(a, b) { changes = true; break } }
            guard changes || !whole else { return nil }
            // Something that comes or goes together with what is around it is part of that.
            if !whole, !changes, t.parent >= 0, tracks[t.parent].states.map({ $0 == nil }) == t.states.map({ $0 == nil }),
               !zip(shown, shown.dropFirst()).contains(where: { Self.differ($0, $1) }) { return nil }
            return ["id": i, "parent": t.parent, "around": around(i), "through": through(i), "draws": drawing.contains(i), "kind": t.kind, "name": name(t, before, after) as Any,
                    "frames": t.states.map { s -> [Double] in
                        guard let s else { return [] }
                        return [s.rect.minX, s.rect.minY, s.rect.width, s.rect.height, s.local.minX, s.local.minY, s.local.width, s.local.height,
                                s.opacity, s.seen].map { ($0 * 1000).rounded() / 1000 }
                    }]
        }
    }

    /// Every layer it is in, the nearest first.
    private func around(_ i: Int) -> [Int] {
        var out: [Int] = [], next = [tracks[i].parent] + tracks[i].homes.sorted()
        while !next.isEmpty {
            let p = next.removeFirst()
            guard p >= 0, p != i, !out.contains(p) else { continue }
            out.append(p)
            next += [tracks[p].parent] + tracks[p].homes.sorted()
        }
        return out
    }

    /// What it, or something it is in, is shown through, and what that is in.
    private func through(_ i: Int) -> [Int] {
        Set(([i] + around(i)).flatMap { tracks[$0].portals }).sorted().flatMap { [$0] + around($0) }
    }

    /// Whether a layer puts something on the screen itself: a sheet comes in containers that show nothing.
    private static func draws(_ l: CALayer) -> Bool {
        if l.contents != nil || l.borderWidth > 0 || (l.backgroundColor?.alpha ?? 0) > 0.01 { return true }
        if ["CAPortalLayer", "CABackdropLayer", "CASDFElementLayer"].contains(NSStringFromClass(type(of: l))) { return true }
        // A layer class of its own (a shape, text, SwiftUI's drawings) draws by itself.
        return (l.sublayers ?? []).isEmpty && type(of: l) != CALayer.self && !(l.delegate is UIView)
    }

    private static func kind(_ layer: CALayer) -> String {
        guard let d = layer.delegate as? UIView else { return NSStringFromClass(type(of: layer)) }
        return NSStringFromClass(type(of: d))
    }

    /// What the element is called: what the view says itself, else the element on screen in the same place, else one inside it.
    private func name(_ t: Track, _ before: [(String, CGRect)], _ after: [(String, CGRect)]) -> String? {
        if let v = t.layer.delegate as? UIView {
            if let id = v.accessibilityIdentifier, !id.isEmpty { return "#\(id)" }
            if let label = (v as? UILabel)?.text ?? (v.isAccessibilityElement ? v.accessibilityLabel : nil), !label.isEmpty { return label }
        }
        func match(_ s: State?, _ names: [(String, CGRect)]) -> (String, CGFloat)? {
            guard let r = s?.rect, r.width > 0, r.height > 0 else { return nil }
            return names.map { n -> (String, CGFloat) in
                let both = n.1.intersection(r)
                guard !both.isNull else { return (n.0, 0) }
                let common = both.width * both.height
                return (n.0, common / max(1, n.1.width * n.1.height + r.width * r.height - common))
            }.max { $0.1 < $1.1 }
        }
        // A page's card is gone when the push is over: it is called what it was last around.
        let shown = t.states.compactMap { $0 }, last = shown.last, first = t.states.first ?? nil
        let best = [match(last, after), match(first, before)].compactMap { $0 }.max { $0.1 < $1.1 }
        if let best, best.1 > 0.6 { return best.0 }
        func inside(_ s: State?, _ names: [(String, CGRect)]) -> String? {
            guard let r = s?.rect else { return nil }
            let found = names.filter { r.insetBy(dx: -1, dy: -1).contains($0.1) }
            return found.isEmpty ? nil : "around \(found[0].0)" + (found.count > 1 ? " and \(found.count - 1) more" : "")
        }
        return inside(last, after) ?? inside(first, before) ?? best.flatMap { $0.1 > 0.1 ? "at \($0.0)" : nil }
    }
}
