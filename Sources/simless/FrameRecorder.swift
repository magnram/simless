// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `simless frames`: a series of pictures of the last step of an `act`, each with the time it was taken
/// (Runtime/Frames.swift takes them), and one picture of the whole series side by side.
struct FrameRecorder {
    let dir: String, every: Double, length: Double

    static let usage = """
        simless frames <fixture> [<step>...] --png <dir> [--for <ms>] [--every <ms>]
          pictures of the screen from the last step on (steps as in `simless act`), or as it comes up
        """

    init(_ args: Args) throws {
        guard let dir = args.values["--png"] else { throw SimlessError("where do the frames go? add --png <dir>\n\(Self.usage)") }
        func ms(_ flag: String, _ standard: Double, _ range: ClosedRange<Double>) throws -> Double {
            guard let text = args.values[flag] else { return standard }
            guard let value = Double(text), range.contains(value) else {
                throw SimlessError("\(flag) takes milliseconds, \(Int(range.lowerBound)) to \(Int(range.upperBound))")
            }
            return value
        }
        self.dir = dir
        every = try ms("--every", 33, 8...5000)
        length = try ms("--for", 1000, 50...10_000)
    }

    func start(_ client: LineClient) throws { _ = try call(client, ["cmd": "frames.start", "every": every, "length": length]) }

    func finish(_ client: LineClient, json: Bool) throws {
        var answer = try call(client, ["cmd": "frames.read"])
        while answer["recording"] as? Bool == true {
            Thread.sleep(forTimeInterval: 0.05)
            answer = try call(client, ["cmd": "frames.read"])
        }
        let times = answer["times"] as? [Double] ?? []
        let pictures = try times.indices.map { i -> Data in
            Data(base64Encoded: try call(client, ["cmd": "frames.read", "index": i])["png"] as? String ?? "") ?? Data()
        }
        let kept = Self.moving(pictures)
        try mkdirp(dir)
        // An earlier series here would mix with this one.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where Self.isFrame(old) {
            try? FileManager.default.removeItem(atPath: "\(dir)/\(old)")
        }
        var files: [[String: Any]] = []
        for (n, i) in kept.enumerated() {
            // Counted from the last picture before anything moved.
            let ms = Int((times[i] - times[kept.lowerBound]).rounded())
            let name = String(format: "frame-%02d-%04dms.png", n, ms)
            try pictures[i].write(to: URL(fileURLWithPath: "\(dir)/\(name)"))
            files.append(["ms": ms, "file": name])
        }
        let list = try JSONSerialization.data(withJSONObject: files, options: [.prettyPrinted, .sortedKeys])
        try list.write(to: URL(fileURLWithPath: "\(dir)/frames.json"))
        if let strip = Self.strip(kept.map { pictures[$0] }) { try strip.write(to: URL(fileURLWithPath: "\(dir)/strip.png")) }
        if json { return print(String(decoding: list, as: UTF8.self)) }
        guard kept.count > 1 else {
            return print("  nothing moved in \(Int(length)) ms (\(times.count) pictures, all alike): \(dir)/\(files.first?["file"] ?? "")")
        }
        print("  \(kept.count) frames over \(files.last?["ms"] ?? 0) ms, in \(dir): " + files.map { "\($0["ms"]!)" }.joined(separator: ", ") + " ms")
        print("  side by side: \(dir)/strip.png")
    }

    /// The pictures from the last one before the screen moved to the first one of its rest at the end.
    static func moving(_ pictures: [Data]) -> ClosedRange<Int> {
        guard let first = pictures.first, let last = pictures.last else { return 0...0 }
        let start = (pictures.firstIndex { $0 != first } ?? 1) - 1
        let end = (pictures.lastIndex { $0 != last } ?? -1) + 1
        return start...max(start, end)
    }

    static func isFrame(_ name: String) -> Bool { name.range(of: #"^(frame-\d+-\d+ms\.png|frames\.json|strip\.png)$"#, options: .regularExpression) != nil }

    /// At most twelve of the frames, evenly picked, in one row.
    private static func strip(_ pictures: [Data]) -> Data? {
        let count = min(pictures.count, 12), width = 240, gap = 8
        let images = (0..<count).compactMap { n -> CGImage? in
            let data = pictures[count == 1 ? 0 : n * (pictures.count - 1) / (count - 1)]
            return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
        guard let one = images.first, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let height = one.height * width / one.width
        guard let c = CGContext(data: nil, width: images.count * (width + gap) - gap, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.setFillColor(CGColor(gray: 0.5, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: height))
        for (n, image) in images.enumerated() { c.draw(image, in: CGRect(x: n * (width + gap), y: 0, width: width, height: height)) }
        let out = NSMutableData()
        guard let image = c.makeImage(), let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }

    private func call(_ client: LineClient, _ request: [String: Any]) throws -> [String: Any] {
        let r = try client.call(request)
        guard r["ok"] as? Bool != false else { throw SimlessError(r["error"] as? String ?? "the host took no pictures") }
        return r
    }
}
