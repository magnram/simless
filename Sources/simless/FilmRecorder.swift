// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `simless film`: what the last step of an `act` sets in motion, 60 frames for each second of it
/// (Runtime/Film.swift moves the app's clock one frame at a time), as pictures, one sheet, a film and text.
struct FilmRecorder {
    let dir: String?, fps: Double, length: Double, fixed: Bool

    static let usage = """
        simless film <fixture> <step>... --out <dir> [--for <ms>] [--fps <n>]
          the steps of `simless act`; the last one is filmed: numbered frames with their time, sheet.png, film.mp4,
          motion.json, and in text what moved, when, and its largest step between two frames
          --text: only the text (no --out needed)
        """

    init(_ args: Args) throws {
        guard args.values["--out"] != nil || args.flags.contains("--text") else {
            throw SimlessError("where does the film go? add --out <dir>, or --text for the text alone\n\(Self.usage)")
        }
        func number(_ flag: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let text = args.values[flag] else { return nil }
            guard let value = Double(text), range.contains(value) else {
                throw SimlessError("\(flag) takes a number from \(Int(range.lowerBound)) to \(Int(range.upperBound))")
            }
            return value
        }
        dir = args.flags.contains("--text") ? nil : args.values["--out"]
        fps = try number("--fps", 10...240) ?? 60
        let asked = try number("--for", 50...10_000)
        (length, fixed) = (asked ?? 3000, asked != nil)
    }

    func hold(_ client: LineClient) throws { _ = try call(client, ["cmd": "frames.hold"]) }
    func release(_ client: LineClient) { _ = try? client.call(["cmd": "frames.release"]) }

    func finish(_ client: LineClient, json: Bool) throws {
        // A frame of a long list can take half a second.
        client.setTimeout(max(120, length / 1000 * fps * 2))
        let answer = try call(client, ["cmd": "frames.film", "fps": fps, "length": length, "fixed": fixed, "pictures": dir != nil])
        let times = answer["times"] as? [Double] ?? [], tracks = answer["tracks"] as? [[String: Any]] ?? []
        let report = MotionReport(times: times, tracks: tracks, same: answer["same"] as? [Int] ?? [])
        let list: [String: Any] = ["fps": fps, "times": times, "elements": report.json, "tracks": tracks]
        if let dir {
            try mkdirp(dir)
            for old in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where Self.isOurs(old) { try? FileManager.default.removeItem(atPath: "\(dir)/\(old)") }
            var pictures: [(ms: Int, image: CGImage)] = []
            let film = try FilmFile("\(dir)/film.mp4")
            for i in 0..<(answer["pictures"] as? Int ?? 0) {
                guard let png = Data(base64Encoded: try call(client, ["cmd": "frames.shot", "index": i])["png"] as? String ?? ""),
                      let image = CGImageSourceCreateWithData(png as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) else { continue }
                let ms = Int(times[i].rounded())
                try png.write(to: URL(fileURLWithPath: "\(dir)/" + String(format: "frame-%03d-%04dms.png", i, ms)))
                try film.add(image, at: times[i] / 1000)
                pictures.append((ms, image))
            }
            try film.close(at: ((times.last ?? 0) + 500) / 1000)
            if let sheet = Self.sheet(pictures) { try sheet.write(to: URL(fileURLWithPath: "\(dir)/sheet.png")) }
            try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]).write(to: URL(fileURLWithPath: "\(dir)/motion.json"))
        }
        if json { return print(String(decoding: try JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]), as: UTF8.self)) }
        print("  \(times.count) frames, \(Int(times.last ?? 0)) ms at \(Int(fps)) a second" + (dir.map { ", in \($0): sheet.png, film.mp4, motion.json" } ?? ""))
        if answer["stillMoving"] as? Bool == true, !fixed { print("  not at rest after \(Int(length)) ms (\(answer["busy"] as? String ?? "")): an endless animation, or a longer one (--for <ms>)") }
        print(report.text())
    }

    static func isOurs(_ name: String) -> Bool { name.range(of: #"^(frame-\d+-\d+ms\.png|sheet\.png|film\.mp4|motion\.json)$"#, options: .regularExpression) != nil }

    /// At most 24 frames, evenly picked, in rows of eight, each with its time.
    private static func sheet(_ frames: [(ms: Int, image: CGImage)]) -> Data? {
        let count = min(frames.count, 24), columns = min(count, 8), width = 200, gap = 8, label = 22
        guard count > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let height = frames[0].image.height * width / frames[0].image.width, rows = (count + columns - 1) / columns
        guard let c = CGContext(data: nil, width: columns * (width + gap) + gap, height: rows * (height + label + gap) + gap, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.setFillColor(CGColor(gray: 0.35, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        let font = CTFontCreateUIFontForLanguage(.system, 14, nil)!
        for n in 0..<count {
            let frame = frames[count == 1 ? 0 : n * (frames.count - 1) / (count - 1)]
            let x = gap + n % columns * (width + gap), y = c.height - (n / columns + 1) * (height + label + gap)
            c.draw(frame.image, in: CGRect(x: x, y: y, width: width, height: height))
            let text = NSAttributedString(string: "\(frame.ms) ms", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)])
            c.textPosition = CGPoint(x: x + 2, y: y + height + 6)
            CTLineDraw(CTLineCreateWithAttributedString(text), c)
        }
        let out = NSMutableData()
        guard let image = c.makeImage(), let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }

    private func call(_ client: LineClient, _ request: [String: Any]) throws -> [String: Any] {
        let r = try client.call(request)
        guard r["ok"] as? Bool != false else { throw SimlessError(r["error"] as? String ?? "the host made no film") }
        return r
    }
}

/// An H.264 film of pictures, each at its own time, at two thirds of an iPhone's pixels.
final class FilmFile {
    private let path: String
    private var writer: AVAssetWriter?, input: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?

    init(_ path: String) throws { self.path = path }

    func add(_ image: CGImage, at seconds: Double) throws {
        if writer == nil {
            let w = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mp4)
            // H.264 takes even sizes only.
            let width = image.width * 2 / 3 / 2 * 2, height = image.height * 2 / 3 / 2 * 2
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
            w.add(i)
            (writer, input) = (w, i)
            guard w.startWriting() else { throw failure }
            w.startSession(atSourceTime: .zero)
        }
        guard let writer, let input, let adaptor, let pool = adaptor.pixelBufferPool else { throw failure }
        // A writer that failed is never ready again.
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw failure }
            Thread.sleep(forTimeInterval: 0.002)
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw failure }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.interpolationQuality = .high
        c?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard adaptor.append(buffer, withPresentationTime: CMTime(seconds: seconds, preferredTimescale: 6000)) else { throw failure }
    }

    /// The last picture stays until `seconds`.
    func close(at seconds: Double) throws {
        guard let writer, let input else { return }
        guard writer.status == .writing else { throw failure }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 6000))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw failure }
    }

    private var failure: SimlessError { SimlessError("couldn't write \(path)" + (writer?.error.map { ": \($0.localizedDescription)" } ?? "")) }
}
