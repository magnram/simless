// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import Foundation
import QuartzCore
import UIKit

/// `simless frames`: pictures of the screen while something on it moves. The app's animations run by the clock, drawn or
/// not, and drawing takes time: so each picture has the time it was taken at, not an even spacing.
@MainActor
enum Frames {
    private final class Shot: @unchecked Sendable {
        let time: Double
        // Written by the encoder, read once `encoding` is empty.
        var png: Data?
        init(_ time: Double) { self.time = time }
    }

    private static var shots: [Shot] = []
    private static var timer: Timer?
    private static var started = 0.0
    private static let encoding = DispatchGroup()

    static func handle(_ cmd: String, _ req: [String: Any]) -> [String: Any] {
        switch cmd {
        case "frames.start":
            start(every: (req["every"] as? Double ?? 33) / 1000, length: (req["length"] as? Double ?? 1000) / 1000)
            return ["ok": true]
        case "frames.read":
            guard timer == nil else { return ["ok": true, "recording": true] }
            encoding.wait()
            guard let i = req["index"] as? Int else { return ["ok": true, "recording": false, "times": shots.map { $0.time * 1000 }] }
            guard shots.indices.contains(i), let png = shots[i].png else { return ["ok": false, "error": "no frame \(i)"] }
            return ["ok": true, "png": png.base64EncodedString()]
        default:
            return ["ok": false, "error": "unknown command \(cmd)"]
        }
    }

    private static func start(every: Double, length: Double) {
        timer?.invalidate()
        shots = []
        // The first picture of a window takes longer than the rest; it isn't one of the series.
        _ = picture()
        started = CACurrentMediaTime()
        take()
        // In the common modes: a step waits for the app to settle by running the loop, and the pictures go on in it.
        let t = Timer(timeInterval: every, repeats: true) { _ in
            MainActor.assumeIsolated {
                take()
                if CACurrentMediaTime() - started >= length { timer?.invalidate(); timer = nil }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static func picture() -> UIImage? {
        guard let w = UIAutomation.renderWindow else { return nil }
        return Picture.screen(UIAutomation.appWindows, bounds: w.bounds)
    }

    private static func take() {
        let shot = Shot(CACurrentMediaTime() - started)
        guard let image = picture() else { return }
        shots.append(shot)
        // Encoding takes longer than drawing; it must not hold up the next picture.
        DispatchQueue.global(qos: .userInitiated).async(group: encoding) { shot.png = image.pngData() }
    }
}

/// SimlessKit hands over each `frames.*` request like a `ui.*` one (see `simlessRuntimeUI`).
@_cdecl("simless_runtime_frames")
public func simlessRuntimeFrames(_ json: UnsafePointer<CChar>, _ window: UnsafeMutableRawPointer?, _ context: UnsafeMutableRawPointer?,
                                 _ reply: @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void) {
    MainActor.assumeIsolated {
        let req = (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [String: Any] ?? [:]
        UIAutomation.renderWindow = window.map { Unmanaged<UIWindow>.fromOpaque($0).takeUnretainedValue() }
        let cmd = req["cmd"] as? String ?? ""
        func send(_ answer: [String: Any]) {
            let data = (try? JSONSerialization.data(withJSONObject: Connection.finite(answer))) ?? Data(#"{"ok":false}"#.utf8)
            String(decoding: data, as: UTF8.self).withCString { reply($0, context) }
        }
        if ["frames.start", "frames.read"].contains(cmd) { return send(Frames.handle(cmd, req)) }
        // A film runs the run loop between its frames; the main queue drains then only outside a block of its own.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { send(Film.handle(cmd, req)) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
