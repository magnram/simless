// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import CoreGraphics
import XCTest
@testable import simless

/// What a film says about how things moved, from the places Runtime/Motion.swift notes.
final class FilmRecorderTests: XCTestCase {
    private static let times = (0..<61).map { Double($0) * 1000 / 60 }

    /// A track whose layer is at `x(ms)` with `opacity(ms)`; nil where it isn't there. Frame 0 is before the step.
    private func track(_ name: String, id: Int = 0, parent: Int = -1, x: (Double) -> Double? = { _ in 0 }, opacity: (Double) -> Double = { _ in 1 }) -> [String: Any] {
        let frames = ([0.0] + Self.times).map { t -> [Double] in
            guard let x = x(t) else { return [] }
            return [x, 100, 60, 40, x, 100, 60, 40, opacity(t), opacity(t)]
        }
        return ["id": id, "parent": parent, "name": name, "kind": "Box", "frames": frames]
    }

    private func report(_ tracks: [String: Any]...) -> MotionReport { MotionReport(times: Self.times, tracks: tracks) }

    func testAnEvenMoveHasItsStartEndAndLargestStep() throws {
        let r = report(track("Card", x: { t in 200 * min(max((t - 100) / 500, 0), 1) }))
        let c = try XCTUnwrap(r.elements.first?.changes.first)
        XCTAssertEqual(c.kind, .move)
        XCTAssertEqual(c.start, 100, accuracy: 1)
        XCTAssertEqual(c.end, 600, accuracy: 17)
        XCTAssertEqual(c.half, 350, accuracy: 1)
        XCTAssertEqual(c.step, 200 / 30, accuracy: 0.01)
        XCTAssertFalse(r.elements[0].jumps)
        XCTAssertTrue(r.text().contains("moves 200, 0 pt, 100 to"), r.text())
    }

    func testAMissingAnimationIsAJump() {
        let r = report(track("Card", x: { $0 < 10 ? 0 : 200 }), track("Other", id: 1, x: { t in 200 * min(t / 500, 1) }))
        XCTAssertEqual(r.elements.map(\.jumps), [true, false])
        XCTAssertTrue(r.text().hasPrefix("  \"Card\"\n      moves 200, 0 pt: JUMPS 200 pt, 100 % of the way, in one frame at 17 ms"), r.text())
    }

    func testAnAnimationThatIsCutShortIsAJump() {
        // Eased for 100 ms, then at its end.
        XCTAssertTrue(report(track("Card", x: { $0 < 100 ? $0 / 5 : 200 })).elements[0].jumps)
    }

    func testASpringGoesPastItsEnd() throws {
        let r = report(track("Card", x: { t in 100 * (1 - exp(-t / 100) * cos(t / 80)) }))
        let c = try XCTUnwrap(r.elements.first?.changes.first)
        XCTAssertGreaterThan(c.overshoot, 0.02)
        XCTAssertFalse(c.jumps)
    }

    func testWhatComesWithoutAFadeIsSaid() {
        let r = report(track("Hard", x: { $0 < 50 ? nil : 0 }), track("Soft", id: 1, x: { $0 < 50 ? nil : 0 }, opacity: { min(max(($0 - 50) / 300, 0), 1) }),
                       track("Gone", id: 2, x: { $0 < 50 ? 0 : nil }))
        XCTAssertEqual(r.elements.map(\.atOnce), [true, false, true])
        XCTAssertTrue(r.text().contains("appears at 50 ms, AT ONCE"), r.text())
        XCTAssertTrue(r.text().contains("disappears at 50 ms, AT ONCE"), r.text())
    }

    func testElementsThatDoTheSameShareALine() {
        let move: (Double) -> Double? = { 200 * min($0 / 500, 1) }
        let r = report(track("One", x: move), track("Two", id: 1, x: move), track("Still", id: 2))
        XCTAssertEqual(r.elements.count, 2)
        XCTAssertTrue(r.text().hasPrefix("  \"One\", \"Two\"\n"), r.text())
        XCTAssertEqual(report(track("Still")).text(), "  nothing moved")
    }

    private func with(_ t: [String: Any], _ more: [String: Any]) -> [String: Any] { t.merging(more) { $1 } }

    func testWhatComesInAMovingPageIsPartOfIt() {
        let slide: (Double) -> Double? = { 400 - 400 * min($0 / 300, 1) }
        let page = track("Page", x: slide)
        let title = track("Title", id: 1, x: { $0 < 100 ? nil : 0 })
        // In the page, and shown through a portal that is in it.
        XCTAssertEqual(report(page, with(title, ["around": [0]])).elements.map(\.name), ["Page"])
        XCTAssertEqual(report(page, with(title, ["through": [7, 0]])).elements.map(\.name), ["Page"])
        XCTAssertEqual(report(page, title).elements.map(\.atOnce), [false, true])
        // The page is at its place by then, or came at once itself.
        let late = track("Late", id: 1, x: { $0 < 500 ? nil : 0 })
        XCTAssertEqual(report(page, with(late, ["around": [0]])).elements.map(\.atOnce), [false, true])
        XCTAssertEqual(report(track("Page", x: { $0 < 100 ? nil : 0 }), with(title, ["around": [0]])).elements.last?.atOnce, true)
    }

    func testAContainerOfWhatMovesIsNotToldAtOnce() {
        let container = track("Around", x: { $0 < 50 ? nil : 0 })
        let moving = track("Card", id: 1, x: { 200 * min($0 / 500, 1) }), jumping = track("Card", id: 1, x: { $0 < 100 ? 0 : 200 })
        XCTAssertEqual(report(container, with(moving, ["around": [0]])).elements.map(\.name), ["Card"])
        XCTAssertEqual(report(container, with(jumping, ["around": [0]])).elements.map(\.jumps), [true, true])
    }

    func testWhatNobodySeesIsLeftOut() {
        let comes = track("Swap", x: { $0 < 50 ? nil : 0 })
        XCTAssertEqual(report(comes).elements.count, 1)
        XCTAssertEqual(report(with(comes, ["draws": false])).elements.count, 0)
        // Frame 3 (50 ms) has the picture of the one before; frame 4 says nothing about it.
        XCTAssertEqual(MotionReport(times: Self.times, tracks: [comes], same: [3]).elements.count, 0)
        XCTAssertEqual(MotionReport(times: Self.times, tracks: [comes], same: [4]).elements.count, 1)
        // Its place in what is around it jumps, and on the screen it stands still.
        let frames = (0..<62).map { [0.0, 100, 60, 40, $0 < 9 ? 107 : 0, 0, 60, 40, 1, 1] }
        XCTAssertEqual(report(with(track("Bar"), ["frames": frames])).elements.count, 0)
    }

    func testALensIsToldOnceAndAShakeByHowFarItGets() throws {
        let lens = with(track("Lens", x: { 86 * min($0 / 300, 1) }), ["kind": "_UILiquidLensView"])
        let inside = with(track("Glass", id: 1, x: { $0 < 50 ? 0 : 10 }), ["around": [0]])
        XCTAssertEqual(report(lens, inside).elements.map(\.name), ["Lens"])
        let shake = report(track("Shake", x: { $0 < 500 ? 8 * sin($0 / 500 * .pi) : 0 }))
        XCTAssertTrue(shake.text().contains("moves by 8 pt and back"), shake.text())
        // It ends where it began, so motion.json has to say that it moved.
        let change = try XCTUnwrap((shake.json.first?["changes"] as? [[String: Any]])?.first)
        XCTAssertEqual(change["returns"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(change["way"] as? Double), 8, accuracy: 0.05)
    }

    func testATitleSwappedInAMovingPageIsNoJump() {
        let page = track("Page", id: 5, x: { 400 - 400 * min($0 / 300, 1) }), still = track("Page", id: 5)
        let old = track("First", id: 1, parent: 9, opacity: { $0 < 50 ? 1 : 0 })
        let new = with(track("Second", id: 2, parent: 9, x: { $0 < 50 ? nil : 0 }), ["through": [5]])
        XCTAssertEqual(report(page, old, new).elements.map(\.name), ["Page"])
        // The page doesn't move, nothing takes the title's place, or something of another kind does.
        XCTAssertEqual(report(still, old, new).elements.map(\.jumps), [true, true])
        XCTAssertEqual(report(page, old).elements.map(\.jumps), [false, true])
        XCTAssertEqual(report(page, old, with(new, ["kind": "Other"])).elements.map(\.jumps), [false, true])
    }

    func testALargeTitleGoesAsTheNextPageSlidesOverIt() {
        let card = with(track("Card", id: 5, x: { 400 - 400 * min($0 / 300, 1) }), ["kind": "_UIParallaxTransitionCardView"])
        let bar = with(track("Bar", id: 6, x: { $0 < 500 ? 0 : nil }), ["kind": "UIKit.NavigationBarLargeTitleView"])
        let title = with(track("Settings", id: 7, parent: 6, x: { $0 < 500 ? 0 : nil }, opacity: { $0 < 10 ? 1 : 0 }), ["around": [6]])
        XCTAssertEqual(report(card, bar, title).elements.map(\.name), ["Card"])
        XCTAssertEqual(report(bar, title).elements.map(\.jumps), [true, true])
    }

    func testAFewPointsAreNoMissingAnimation() {
        XCTAssertEqual(report(track("Bar", x: { $0 < 10 ? 0 : 2 })).elements.count, 0)
        XCTAssertEqual(report(track("Bar", x: { $0 < 10 ? 0 : 4 })).elements.map(\.jumps), [true])
        XCTAssertEqual(report(track("Bar", x: { 2 * min($0 / 300, 1) })).elements.map(\.jumps), [false])
    }

    func testAGlassThatFadesInOverItsShapeIsNoJump() {
        let shape = with(track("Shape", id: 1, parent: 9, opacity: { $0 < 50 ? 0 : 1 }), ["kind": "CASDFLayer"])
        let glass = track("Glass", id: 2, parent: 9, opacity: { min($0 / 300, 1) }), hard = track("Glass", id: 2, parent: 9, opacity: { $0 < 50 ? 0 : 1 })
        XCTAssertEqual(report(shape, glass).elements.map(\.name), ["Glass"])
        XCTAssertEqual(report(shape, hard).elements.map(\.jumps), [true, true])
        // Only a glass's shape: anything else beside something that fades still jumps.
        XCTAssertEqual(report(with(shape, ["kind": "Box"]), glass).elements.map(\.jumps), [true, false])
    }

    func testALayerPutIntoAnotherOneHasNotMoved() {
        // It stands in a card that slides up, and at 500 ms in the screen itself.
        func frames(_ still: Double) -> [[Double]] {
            ([0.0] + Self.times).map { t in
                let y = 900 - 640 * min(t / 400, 1)
                return t < 500 ? [120, y, 580, 660, 0, 0, 580, 660, 1, 1] : [120, y + still, 580, 660, 120, y + still, 580, 660, 1, 1]
            }
        }
        XCTAssertEqual(report(with(track("Sheet"), ["frames": frames(0)])).elements.count, 0)
        XCTAssertEqual(report(with(track("Sheet"), ["frames": frames(50)])).elements.map(\.jumps), [true])
    }

    func testTheGlassOfAScreenUnderASheetThatComesUpIsLeftOut() {
        let glass = with(track("Tab Bar", id: 1, opacity: { $0 > 0 ? 0 : 1 }), ["kind": "UIKit.UISDFView", "around": [0]])
        let sheet = with(track("Toolbar", id: 2, x: { $0 > 0 ? 0 : nil }), ["kind": "UITransitionView", "around": [0], "draws": false])
        let own = with(track("Card", id: 3, x: { $0 > 0 ? 0 : nil }), ["kind": "UIDropShadowView", "around": [2, 0]])
        XCTAssertEqual(report(glass).elements.map(\.jumps), [true], "no sheet: it went at once")
        XCTAssertTrue(report(glass, sheet).elements.isEmpty)
        XCTAssertTrue(report(with(track("Kiwi", x: { $0 > 0 ? nil : 0 }), ["kind": "UIKit._UITabBarItemPlatterView"])).elements.isEmpty, "the mark on a tab, made again")
        XCTAssertEqual(report(glass, sheet, own).elements.map(\.name), ["Card"], "a sheet without its animation still shows")
    }

    private func picture() throws -> CGImage {
        let c = try XCTUnwrap(CGContext(data: nil, width: 90, height: 180, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 90, height: 180))
        return try XCTUnwrap(c.makeImage())
    }

    func testAFilmIsWrittenAndOneThatCannotBeSaysSo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ path: String) throws {
            let film = try FilmFile(path), image = try picture()
            for i in 0..<60 { try film.add(image, at: Double(i) / 60) }
            try film.close(at: 1.5)
        }
        let good = dir.appendingPathComponent("film.mp4").path
        try write(good)
        XCTAssertGreaterThan(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: good)[.size] as? Int), 0)
        // No such folder, and a file that is there already: an error, not a wait without end.
        XCTAssertThrowsError(try write(dir.appendingPathComponent("gone/film.mp4").path))
        XCTAssertThrowsError(try write(good))
    }

    func testClassesHaveTheirOwnName() {
        for (kind, short) in ["_TtCC5UIKit12_UITabButtonP33_4EA307C86E0356016F55ED2F1518661D5Label": "Label", "SwiftUI._UIInheritedView": "_UIInheritedView",
                              "_TtC5UIKitP33_23AF3A73A27963965B0057B8F7DCBABB26ViewControllerMatchingView": "ViewControllerMatchingView",
                              "_TtGC5UIKit25UIKitCorePlatformViewHostGVS_32PlatformViewRepresentableAdaptor_": "UIKitCorePlatformViewHost", "_UIPortalView": "_UIPortalView",
                              "_TtCE5UIKitCSo17_UILiquidLensViewP33_4C400BD973F5E4E0B779D1A21A7AEB2714ClearGlassView": "ClearGlassView"] {
            XCTAssertEqual(MotionReport.short(kind), short)
        }
    }

    func testFlagsAndFiles() throws {
        XCTAssertThrowsError(try FilmRecorder(Args(["film", "root", "tap", "Go"])))
        XCTAssertNil(try FilmRecorder(Args(["film", "root", "tap", "Go", "--text"])).dir)
        let r = try FilmRecorder(Args(["film", "root", "tap", "Go", "--out", "out", "--for", "400", "--fps", "120"]))
        XCTAssertEqual([r.length, r.fps], [400, 120])
        XCTAssertTrue(r.fixed)
        XCTAssertThrowsError(try FilmRecorder(Args(["film", "root", "--out", "out", "--fps", "1000"])))
        for name in ["frame-000-0000ms.png", "sheet.png", "film.mp4", "motion.json"] { XCTAssertTrue(FilmRecorder.isOurs(name), name) }
        for name in ["frame.png", "my-film.mp4", "Overview.png"] { XCTAssertFalse(FilmRecorder.isOurs(name), name) }
    }
}
