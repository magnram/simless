// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import Foundation

/// What moved in a film, in numbers: for each element when it starts and ends, how far it goes, and its largest
/// step between two frames. An animation that is missing shows as one step that goes the whole way.
struct MotionReport {
    /// One way an element changes: its place, its size or its opacity.
    struct Change: Equatable {
        enum Kind: String { case move, size, fade }
        var kind: Kind
        /// First to last value: points to the right and down, points wider and taller, or opacity (in `x`).
        var from: [Double], to: [Double]
        /// In ms: the last frame at the first value, and the first one from which it stays at the last value.
        var start: Double, end: Double
        /// When it is half way.
        var half: Double
        /// The largest change between two frames, the part of the way it is, and the time of the frame after it.
        var step: Double, share: Double, stepAt: Double
        /// How far past the end it goes, as a part of the way (a spring).
        var overshoot: Double
        /// It ends where it began, and the furthest it got.
        var returns = false, way = 0.0
        /// It goes at least half the way between two frames.
        var jumps: Bool
    }

    struct Element {
        var name: String, kind: String
        var changes: [Change]
        /// In ms, for one that comes or goes during the film; `atOnce` without a fade or a move.
        var appears: Double?, disappears: Double?
        var atOnce = false
        var screenFrom: [Double], screenTo: [Double]
        var jumps: Bool { atOnce || changes.contains(where: \.jumps) }
    }

    let elements: [Element]

    /// `times` in ms; `tracks` as Runtime/Motion.swift reports them. The first frame of a track is the screen before the step.
    /// `same`: the frames whose picture is the one before it, where nothing can come or go for the eye.
    init(times: [Double], tracks: [[String: Any]], same: [Int] = []) {
        let clock = [min(0, times.first ?? 0)] + times
        let frames = Dictionary(tracks.compactMap { t in (t["id"] as? Int).map { ($0, Self.frames(t)) } }) { a, _ in a }
        var found: [Element] = []
        // What has something in it that moves or fades little by little.
        var gradual: Set<Int> = []
        // When something moves or fades little by little: what is in it comes and goes with it.
        var moving: [Int: [ClosedRange<Double>]] = [:], gone: [Int: Int] = [:], fading: Set<Int> = []
        let unseen = Set(same.map { $0 + 1 })
        for t in tracks {
            let states = Self.frames(t), run = states.filter { !$0.isEmpty }
            guard !run.isEmpty, clock.count >= states.count else { continue }
            let clock = states.indices.filter { !states[$0].isEmpty }.map { clock[$0] }
            let steps = [Self.change(.move, Self.path(run), clock, least: 1),
                         Self.change(.fade, run.map { [$0[8]] }, clock, least: 0.02)].compactMap { $0 }
            if steps.contains(where: { !$0.jumps }) { gradual.formUnion(t["around"] as? [Int] ?? []) }
            if let id = t["id"] as? Int, steps.contains(where: { $0.kind == .fade && !$0.jumps }) { fading.insert(id) }
            if let id = t["id"] as? Int { moving[id] = steps.filter { !$0.jumps }.map { min($0.start, clock[0])...$0.end } }
            if let id = t["id"] as? Int, let last = states.lastIndex(where: { !$0.isEmpty }) { gone[id] = last + 1 }
        }
        func within(_ t: [String: Any]) -> [Int] { ((t["around"] as? [Int] ?? []) + (t["through"] as? [Int] ?? [])).filter { moving[$0]?.isEmpty == false } }
        func isShape(_ t: [String: Any]) -> Bool { ["CASDFLayer", "SDFView"].contains { (t["kind"] as? String ?? "").hasSuffix($0) } }
        let children = Dictionary(grouping: tracks) { $0["parent"] as? Int ?? -1 }
        // An iPhone does these two in one frame as well, and nobody sees a jump. A page's title goes for the next page's,
        // which comes in with the page. The shape of a glass is there at once, and the glass over it fades in.
        func swapped(_ t: [String: Any], at frame: Int) -> Bool {
            (children[t["parent"] as? Int ?? -1] ?? []).contains { other in
                guard other["kind"] as? String == t["kind"] as? String, frames[other["id"] as? Int ?? -1]?.firstIndex(where: { !$0.isEmpty }) == frame else { return false }
                return within(other).contains { moving[$0]!.contains { $0.contains(clock[frame]) } }
            }
        }
        // The large title of the page below goes as the next page starts to slide over it, also when that one has none.
        let slides = tracks.filter { ($0["kind"] as? String ?? "").hasSuffix("ParallaxTransitionCardView") }.compactMap { ($0["id"] as? Int).flatMap { moving[$0] } }.joined()
        let largeTitles = Set(tracks.filter { ($0["kind"] as? String ?? "").hasSuffix("NavigationBarLargeTitleView") }.compactMap { $0["id"] as? Int })
        func isTitleBelow(_ t: [String: Any], at frame: Int) -> Bool {
            !largeTitles.isDisjoint(with: t["around"] as? [Int] ?? []) && slides.contains { $0.contains(clock[frame]) }
        }
        func glassFades(over t: [String: Any], _ states: [[Double]]) -> Bool {
            isShape(t) && (children[t["parent"] as? Int ?? -1] ?? []).contains { other in
                guard let id = other["id"] as? Int, fading.contains(id), let its = frames[id], its.count == states.count else { return false }
                return states.indices.allSatisfy { states[$0].prefix(4).elementsEqual(its[$0].prefix(4)) }
            }
        }
        // The Mac draws the glass of a screen again, at once, when a sheet comes up over it.
        let sheets = tracks.filter { ($0["kind"] as? String ?? "") == "UITransitionView" }.compactMap { $0["id"] as? Int }.filter { frames[$0]?.first?.isEmpty == true }
        func isTabMark(_ t: [String: Any]) -> Bool { ["LiquidLens", "TabBarItemPlatter"].contains { (t["kind"] as? String ?? "").contains($0) } }
        func isGlassBelow(_ t: [String: Any]) -> Bool {
            !sheets.isEmpty && (isShape(t) || isTabMark(t) || t["kind"] as? String == "_UITouchPassthroughView") && Set(sheets).isDisjoint(with: t["around"] as? [Int] ?? [])
        }
        // A lens and a glass's shape are made of many layers with a curve each: the outer one tells it all.
        let glass = Set(tracks.filter { t in ["LiquidLensView", "CASDFLayer", "SDFView"].contains { (t["kind"] as? String ?? "").hasSuffix($0) } }.compactMap { $0["id"] as? Int })
        for t in tracks where glass.isDisjoint(with: t["around"] as? [Int] ?? []) {
            let states = Self.frames(t), shown = states.indices.filter { !states[$0].isEmpty }
            guard let first = shown.first, let last = shown.last, clock.count >= states.count else { continue }
            // A part of a view that fills it, and does what it does.
            if let p = t["parent"] as? Int, let around = frames[p], around.count == states.count,
               states.indices.allSatisfy({ i in states[i].isEmpty == around[i].isEmpty && states[i].prefix(4).elementsEqual(around[i].prefix(4)) }),
               Set(shown.map { states[$0][8] }).count == 1 { continue }
            let run = Array(states[first...last]).filter { !$0.isEmpty }, at = shown.map { clock[$0] }
            func values(_ make: ([Double]) -> [Double]) -> [[Double]] { run.map(make) }
            // SwiftUI draws a text again as something moves, a few points tighter: no motion.
            let redrawn = (t["kind"] as? String ?? "").contains("DrawingLayer")
            var changes = [
                Self.change(.move, Self.path(run), at, least: 1),
                Self.change(.size, values { [$0[6], $0[7]] }, at, least: 1),
                Self.change(.fade, values { [$0[8]] }, at, least: 0.02),
            ].compactMap { $0 }
            if let fade = changes.first(where: { $0.kind == .fade && $0.jumps && !$0.returns }), let frame = clock.lastIndex(of: fade.stepAt) {
                if fade.to[0] < 0.02, changes.count == 1, swapped(t, at: frame) || isTitleBelow(t, at: frame) { continue }
                if fade.from[0] < 0.02, glassFades(over: t, states) { changes.removeAll { $0.kind == .fade } }
            }
            // It only changed places with what is around it, and stood still on the screen.
            let seen = values { [$0[0] + $0[2] / 2, $0[1] + $0[3] / 2] }
            if seen.allSatisfy({ abs($0[0] - seen[0][0]) < 0.5 && abs($0[1] - seen[0][1]) < 0.5 }) { changes.removeAll { $0.kind == .move } }
            if redrawn { changes.removeAll { $0.kind != .fade && ($0.returns || $0.jumps) && $0.way < 5 } }
            // Too little to need an animation: a bar that is 2 points higher on the next page.
            changes.removeAll { $0.kind != .fade && $0.jumps && $0.way < 3 }
            // A layer that is remade larger from its middle moves by what it grows, and that is the size's to tell.
            if changes.count > 1, changes[0].kind == .move, changes[1].kind == .size, changes[0].step < 1 { changes.removeFirst() }
            var e = Element(name: t["name"] as? String ?? "", kind: t["kind"] as? String ?? "", changes: changes, appears: nil, disappears: nil,
                            screenFrom: Array(run[0].prefix(4)), screenTo: Array(run[run.count - 1].prefix(4)))
            if first > 0 { e.appears = clock[first] }
            if last < states.count - 1 { e.disappears = clock[last + 1] }
            let within = within(t)
            func alone(_ frame: Int) -> Bool {
                !unseen.contains(frame) && !within.contains { gone[$0] == frame || moving[$0]!.contains { $0.contains(clock[frame]) } }
            }
            let bySteps = !changes.contains { !$0.jumps }
            // UIKit also makes the mark on the chosen tab again when it has come to rest.
            if bySteps, isGlassBelow(t) || isTabMark(t) && changes.isEmpty { continue }
            let comes = e.appears != nil && run[0][9] > 0.5 && bySteps, goes = e.disappears != nil && run[run.count - 1][9] > 0.5 && bySteps
            // The large title's empty bar goes when the next page is there.
            if goes, let id = t["id"] as? Int, largeTitles.contains(id), slides.contains(where: { $0.upperBound <= clock[last + 1] }) { continue }
            e.atOnce = comes && alone(first) || goes && alone(last + 1)
            // It came or went with what is around it, or was swapped for one that looks the same.
            if comes || goes, !e.atOnce, changes.isEmpty { continue }
            // A container: what is in it tells how it comes, and one that shows nothing isn't seen at all.
            if t["draws"] as? Bool == false { continue }
            if e.atOnce, let id = t["id"] as? Int, gradual.contains(id) { continue }
            if e.changes.isEmpty, e.appears == nil, e.disappears == nil { continue }
            found.append(e)
        }
        elements = found
    }

    private static func frames(_ track: [String: Any]) -> [[Double]] {
        (track["frames"] as? [[Any]] ?? []).map { $0.compactMap { ($0 as? NSNumber)?.doubleValue } }
    }

    /// The middle of it in the layer around it. A layer that is put into another one, and stays where it is on the
    /// screen, has not moved: a sheet on an iPad when it is there.
    private static func path(_ run: [[Double]]) -> [[Double]] {
        var x = 0.0, y = 0.0, last: [Double]?
        return run.map { s in
            let seen = [s[0] + s[2] / 2, s[1] + s[3] / 2], own = [s[4] + s[6] / 2, s[5] + s[7] / 2]
            if let l = last {
                let dx = own[0] - l[2], dy = own[1] - l[3]
                if abs(seen[0] - l[0]) < 2, abs(seen[1] - l[1]) < 2, max(abs(dx), abs(dy)) > 10 { (x, y) = (x + dx, y + dy) }
            }
            last = seen + own
            return [own[0] - x, own[1] - y]
        }
    }

    static func change(_ kind: Change.Kind, _ v: [[Double]], _ times: [Double], least: Double) -> Change? {
        guard v.count > 1, let a = v.first, let b = v.last else { return nil }
        func apart(_ p: [Double], _ q: [Double]) -> Double { zip(p, q).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot() }
        // The way there; for one that comes back (a bounce, a shake) the furthest it gets.
        let far = v.max { apart(a, $0) < apart(a, $1) }!
        let returns = apart(a, b) < apart(a, far) / 2, way = apart(a, returns ? far : b)
        guard way >= least else { return nil }
        let near = min(max(way * 0.01, least / 2), way / 2)
        let begin = (v.firstIndex { apart(a, $0) > near / 5 } ?? 1) - 1
        let finish = (v.lastIndex { apart(b, $0) > near } ?? -1) + 1
        let steps = zip(v, v.dropFirst()).map { apart($0, $1) }
        let top = steps.indices.max { steps[$0] < steps[$1] }!
        // How far along the way each frame is, 0 to 1.
        let along = v.map { p in zip(zip(a, b), p).map { ($0.1 - $0.0) * ($1 - $0.0) }.reduce(0, +) / max(way * way, 1e-9) }
        var half = times[v.firstIndex { apart(a, $0) >= way / 2 } ?? 0]
        if !returns, let i = along.firstIndex(where: { $0 >= 0.5 }), i > 0, along[i] > along[i - 1] {
            half = times[i - 1] + (times[i] - times[i - 1]) * (0.5 - along[i - 1]) / (along[i] - along[i - 1])
        }
        return Change(kind: kind, from: a, to: b, start: times[max(0, begin)], end: times[min(max(finish, begin + 1), times.count - 1)], half: half,
                      step: steps[top], share: steps[top] / way, stepAt: times[top + 1],
                      overshoot: returns ? 0 : max(0, (along.max() ?? 1) - 1), returns: returns, way: way, jumps: steps[top] >= way / 2)
    }

    // MARK: - Text

    /// Elements that do the same share a line, so a row of ten reads as one. Jumps first.
    func text(limit: Int = 20) -> String {
        guard !elements.isEmpty else { return "  nothing moved" }
        // Two that are called the same and do something else are told apart by their class.
        let called = Dictionary(grouping: elements, by: \.name).filter { Set($0.value.map(Self.lines)).count > 1 }
        var groups: [(lines: [String], names: [String], jumps: Bool)] = []
        for e in elements {
            let lines = Self.lines(e)
            let name = e.name.isEmpty ? "(\(Self.short(e.kind)))" : "\"\(e.name)\"" + (called[e.name] == nil ? "" : " (\(Self.short(e.kind)))")
            if let i = groups.firstIndex(where: { $0.lines == lines }) {
                if !groups[i].names.contains(name) { groups[i].names.append(name) }
            } else { groups.append((lines, [name], e.jumps)) }
        }
        // The ones with a name tell more than a layer that only has a class.
        for i in groups.indices where groups[i].names.contains(where: { $0.hasPrefix("\"") }) { groups[i].names.removeAll { $0.hasPrefix("(") } }
        let sorted = groups.filter(\.jumps) + groups.filter { !$0.jumps }
        var out = sorted.prefix(limit).map { g in
            let names = g.names.prefix(3).joined(separator: ", ") + (g.names.count > 3 ? " and \(g.names.count - 3) more" : "")
            return "  \(names)\n" + g.lines.map { "      \($0)" }.joined(separator: "\n")
        }
        if sorted.count > limit { out.append("  and \(sorted.count - limit) more, in motion.json") }
        return out.joined(separator: "\n")
    }

    private static func lines(_ e: Element) -> [String] {
        func n(_ v: Double) -> String { abs(v - v.rounded()) < 0.05 ? "\(Int(v.rounded()))" : String(format: "%.1f", v) }
        func ms(_ v: Double) -> String { "\(Int(v.rounded()))" }
        var out: [String] = []
        if let t = e.appears { out.append("appears at \(ms(t)) ms" + (e.atOnce && e.disappears == nil ? ", AT ONCE: no fade and no move" : "")) }
        for c in e.changes {
            let far = c.kind == .fade ? String(format: "%.2f", c.way) : "\(n(c.way)) pt"
            let what = switch c.kind {
            case .move where c.returns: "moves by \(far) and back"
            case .size where c.returns: "changes its size by \(far) and back"
            case .fade where c.returns: "fades by \(far) and back"
            case .move: "moves \(n(c.to[0] - c.from[0])), \(n(c.to[1] - c.from[1])) pt"
            case .size: "grows \(n(c.from[0]))x\(n(c.from[1])) to \(n(c.to[0]))x\(n(c.to[1])) pt"
            case .fade: String(format: "fades %.2f to %.2f", c.from[0], c.to[0])
            }
            let step = c.kind == .fade ? String(format: "%.2f", c.step) : "\(n(c.step)) pt"
            let share = "\(Int((c.share * 100).rounded())) % of the way"
            if c.jumps {
                out.append("\(what): JUMPS \(step), \(share), in one frame at \(ms(c.stepAt)) ms")
            } else {
                out.append("\(what), \(ms(c.start)) to \(ms(c.end)) ms (\(ms(c.end - c.start)) ms), half way at \(ms(c.half)), largest step \(step) (\(share)) at \(ms(c.stepAt)) ms"
                           + (c.overshoot > 0.005 ? String(format: ", %.1f %% past the end", c.overshoot * 100) : ""))
            }
        }
        if let t = e.disappears { out.append("disappears at \(ms(t)) ms" + (e.atOnce ? ", AT ONCE: no fade and no move" : "")) }
        return out
    }

    /// A Swift class's own name, without its module and what it is generic over.
    static func short(_ kind: String) -> String {
        if kind.hasPrefix("_Tt") {
            // The names come one after the other with their lengths, the class's own last: 5UIKit11_UITabButton.
            var rest = kind.drop { !$0.isNumber }, name = kind
            while let n = Int(rest.prefix { $0.isNumber }), n > 0 {
                rest = rest.drop { $0.isNumber }
                name = String(rest.prefix(n))
                rest = rest.dropFirst(n)
                // A private one has its file's code before its name.
                if rest.hasPrefix("P33_") { rest = rest.dropFirst(36) }
                // A class in an extension of UIKit's.
                if rest.hasPrefix("CSo") { rest = rest.dropFirst(3) }
            }
            return name
        }
        return kind.split(separator: "<").first.map { $0.split(separator: ".").last.map(String.init) ?? String($0) } ?? kind
    }

    var json: [[String: Any]] {
        elements.map { e in
            var o: [String: Any] = ["name": e.name, "kind": e.kind, "jumps": e.jumps, "from": e.screenFrom, "to": e.screenTo]
            if let t = e.appears { o["appears"] = t }
            if let t = e.disappears { o["disappears"] = t }
            o["changes"] = e.changes.map { c in
                ["kind": c.kind.rawValue, "from": c.from, "to": c.to, "start": c.start, "end": c.end, "half": c.half, "step": c.step,
                 "share": c.share, "stepAt": c.stepAt, "overshoot": c.overshoot, "jumps": c.jumps, "returns": c.returns, "way": c.way] as [String: Any]
            }
            return o
        }
    }
}
