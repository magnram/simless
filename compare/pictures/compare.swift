// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

// Compares pictures of the same screens from the simulator and from simless, paired by file name (compare/README.md):
//   compare <simulator dir|png> <simless dir|png> <out dir> [--max <percent>] [--width <points>]
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

struct Picture {
    let w: Int, h: Int
    var px: [UInt8]   // RGBA

    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func size(_ path: String) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
        return (i.width, i.height)
    }

    init?(_ path: String, _ w: Int, _ h: Int) {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
        (self.w, self.h) = (w, h)
        px = [UInt8](repeating: 255, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !drawn { return nil }
    }

    func save(_ path: String) {
        var copy = px
        copy.withUnsafeMutableBytes { raw -> Void in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: Self.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let i = c.makeImage(),
                  let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { fail("can't write \(path)") }
            CGImageDestinationAddImage(d, i, nil)
            if !CGImageDestinationFinalize(d) { fail("can't write \(path)") }
        }
    }
}

struct Score {
    var mean = 0.0, off = 0.0, top = 0.0, body = 0.0, bottom = 0.0
    var drift: [(y: Double, dy: Double)] = []
    var worst: (y: Double, dy: Double)? { drift.max { abs($0.dy) < abs($1.dy) } }
}

func score(_ a: Picture, _ b: Picture, scale: Double) -> (Score, Picture) {
    let w = a.w, h = a.h
    var out = Score(), diff = a, sum = 0
    var bad = [Int](repeating: 0, count: h)
    a.px.withUnsafeBufferPointer { p in
        b.px.withUnsafeBufferPointer { q in
            func far(_ i: Int, _ j: Int) -> Int {
                max(abs(Int(p[i]) - Int(q[j])), abs(Int(p[i + 1]) - Int(q[j + 1])), abs(Int(p[i + 2]) - Int(q[j + 2])))
            }
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    sum += abs(Int(p[i]) - Int(q[i])) + abs(Int(p[i + 1]) - Int(q[i + 1])) + abs(Int(p[i + 2]) - Int(q[i + 2]))
                    var d = far(i, i)
                    if d > 32 {
                        for yy in max(0, y - 1)...min(h - 1, y + 1) {
                            for xx in max(0, x - 1)...min(w - 1, x + 1) { d = min(d, far(i, (yy * w + xx) * 4)) }
                        }
                    }
                    if d > 32 { bad[y] += 1 }
                    // Gray where they agree, red where they don't.
                    let gray = 200 + (Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])) * 55 / 765
                    let red = d > 32 ? min(255, 96 + d) : 0
                    diff.px[i] = UInt8(max(gray - red / 8, red > 0 ? 230 : 0))
                    diff.px[i + 1] = UInt8(max(0, gray - red))
                    diff.px[i + 2] = UInt8(max(0, gray - red))
                }
            }
            // Where each band of the simulator's picture is in simless's.
            let band = Int(28 * scale), reach = Int(26 * scale)
            func at(_ y: Int, _ dy: Int) -> Double {
                var total = 0, n = 0
                for r in stride(from: y, to: y + band, by: 2) {
                    for x in stride(from: 0, to: w, by: 3) { total += far((r * w + x) * 4, ((r + dy) * w + x) * 4); n += 1 }
                }
                return Double(total) / Double(n)
            }
            func content(_ y: Int) -> Double {
                var total = 0, n = 0
                for r in stride(from: y, to: y + band - 2, by: 2) {
                    for x in stride(from: 0, to: w, by: 3) {
                        let i = (r * w + x) * 4, j = ((r + 2) * w + x) * 4
                        total += max(abs(Int(p[i]) - Int(p[j])), abs(Int(p[i + 1]) - Int(p[j + 1])), abs(Int(p[i + 2]) - Int(p[j + 2])))
                        n += 1
                    }
                }
                return Double(total) / Double(n)
            }
            for y in stride(from: 0, to: h - band, by: band) where content(y) > 0.8 {
                var best = (cost: Double.infinity, dy: 0)
                for dy in -min(reach, y)...min(reach, h - band - y) {
                    let cost = at(y, dy) + Double(abs(dy)) * 0.002
                    if cost < best.cost { best = (cost, dy) }
                }
                if best.cost < content(y) * 1.2 + 0.5 { out.drift.append((Double(y) / scale, Double(best.dy) / scale)) }
            }
        }
    }
    func share(_ from: Int, _ to: Int) -> Double { 100 * Double(bad[from..<to].reduce(0, +)) / Double(max(1, (to - from) * w)) }
    let top = min(h, Int(62 * scale)), bottom = max(top, h - Int(94 * scale))
    out.mean = Double(sum) / Double(w * h * 3)
    (out.off, out.top, out.body, out.bottom) = (share(0, h), share(0, top), share(top, bottom), share(bottom, h))
    return (out, diff)
}

func sideBySide(_ all: [Picture]) -> Picture {
    let gap = 24, w = all.reduce(0) { $0 + $1.w } + gap * (all.count - 1), h = all[0].h
    var out = all[0], x0 = 0
    out = Picture(w: w, h: h, px: [UInt8](repeating: 90, count: w * h * 4))
    for i in stride(from: 3, to: out.px.count, by: 4) { out.px[i] = 255 }
    for p in all {
        for y in 0..<h { out.px.replaceSubrange((y * w + x0) * 4..<(y * w + x0 + p.w) * 4, with: p.px[y * p.w * 4..<(y + 1) * p.w * 4]) }
        x0 += p.w + gap
    }
    return out
}

extension Picture {
    init(w: Int, h: Int, px: [UInt8]) { (self.w, self.h, self.px) = (w, h, px) }
}

var args = Array(CommandLine.arguments.dropFirst())
func value(_ name: String) -> Double? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count, let v = Double(args[i + 1]) else { fail("\(name) needs a number") }
    args.removeSubrange(i...i + 1)
    return v
}
let limit = value("--max"), points = value("--width") ?? 402
guard args.count == 3 else { fail("usage: compare <simulator dir|png> <simless dir|png> <out dir> [--max <percent>] [--width <points>]") }
let (left, right, outDir) = (args[0], args[1], args[2])
var isDir: ObjCBool = false
guard FileManager.default.fileExists(atPath: left, isDirectory: &isDir) else { fail("no \(left)") }
let names = isDir.boolValue
    ? ((try? FileManager.default.contentsOfDirectory(atPath: left)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
    : [(left as NSString).lastPathComponent]
if names.isEmpty { fail("no pictures in \(left)") }
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
func one(_ v: Double) -> String { String(format: "%.1f", v) }
print("screen".padding(toLength: 28, withPad: " ", startingAt: 0) + ["mean", "off %", "top %", "body %", "bottom %"].map { pad($0, 9) }.joined() + "  drift")
var bad = false
for name in names {
    let a = isDir.boolValue ? "\(left)/\(name)" : left, b = isDir.boolValue ? "\(right)/\(name)" : right
    let title = (name as NSString).deletingPathExtension.padding(toLength: 28, withPad: " ", startingAt: 0)
    guard let (w, h) = Picture.size(a), let p = Picture(a, w, h), let q = Picture(b, w, h) else {
        print(title + "  missing or unreadable: \(b)")
        bad = true
        continue
    }
    let (s, diff) = score(p, q, scale: Double(w) / points)
    sideBySide([p, q, diff]).save("\(outDir)/\(name)")
    let drift = s.worst.map { "max \(one($0.dy)) pt at y \(Int($0.y)); " + s.drift.map { "\(Int($0.y)):\(one($0.dy))" }.joined(separator: " ") } ?? "nothing to follow"
    print(title + [s.mean, s.off, s.top, s.body, s.bottom].map { pad(one($0), 9) }.joined() + "  " + drift)
    if let limit, s.off > limit { bad = true }
}
exit(bad ? 1 : 0)
