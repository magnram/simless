// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest
@testable import simless

/// A small Mac Catalyst app with SimlessRuntime injected as in a native host.
/// Slow to build: its tests run only with SIMLESS_SLOW_TESTS=1.
enum ProbeApp {
    /// Builds main.swift in `dir`, runs it and returns what it printed.
    static func run(dir: String, source: String, env extra: [String: String] = [:]) throws -> String {
        let runtime = try RuntimeBuild.nativeDylib()
        try FileManager.default.createDirectory(atPath: "\(dir)/Probe.app/Contents/MacOS", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: "\(dir)/home", withIntermediateDirectories: true)
        try source.write(toFile: "\(dir)/main.swift", atomically: true, encoding: .utf8)
        try """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.example.simless-probe</string>
            <key>CFBundleExecutable</key><string>probe</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
            <key>UIDeviceFamily</key><array><integer>2</integer><integer>6</integer></array>
            </dict></plist>
            """.write(toFile: "\(dir)/Probe.app/Contents/Info.plist", atomically: true, encoding: .utf8)
        let sdk = try Shell.check(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = "\(dir)/Probe.app/Contents/MacOS/probe"
        try Shell.check(["xcrun", "swiftc", "-target", "arm64-apple-ios17.0-macabi", "-sdk", sdk,
                         "-Fsystem", "\(sdk)/System/iOSSupport/System/Library/Frameworks",
                         "-I", "\(sdk)/System/iOSSupport/usr/include", "-L", "\(sdk)/System/iOSSupport/usr/lib",
                         "\(dir)/main.swift", "-o", probe], what: "build the probe")
        try Native.signAdHoc(["\(dir)/Probe.app"])
        // A native host, which reports itself as an iOS app on the Mac, with its home here.
        let home = "\(dir)/home"
        let env = ProcessInfo.processInfo.environment.merging([
            "DYLD_INSERT_LIBRARIES": runtime, "SIMLESS_HEADLESS": "1", "SIMLESS_NATIVE": "1",
            "SIMLESS_UI": "", "SIMLESS_INSTALL_REPORT": "", "CFFIXED_USER_HOME": home, "HOME": home,
        ].merging(extra) { $1 }) { $1 }
        // A probe that never finishes launching is stopped after 60 s (exit code 15).
        let deadline = Date().addingTimeInterval(60)
        let r = try Shell.stream([probe], logPath: "\(dir)/probe.log", env: env, onLine: { _ in }, tick: { Date() < deadline })
        XCTAssertEqual(r.code, 0, r.out)
        return r.out
    }
}
