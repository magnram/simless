// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import XCTest
@testable import simless

final class FrameRecorderTests: XCTestCase {
    private func moving(_ s: String) -> ClosedRange<Int> { FrameRecorder.moving(s.map { Data([$0.asciiValue!]) }) }

    /// One picture before the movement and one after it; a pause in the middle stays.
    func testTheSeriesIsWhatMoved() {
        XCTAssertEqual(moving("aaabcdddeffff"), 2...9)
        XCTAssertEqual(moving("abc"), 0...2)
        XCTAssertEqual(moving("aab"), 1...2)
        // Something that comes back to where it was did move.
        XCTAssertEqual(moving("aabaa"), 1...3)
    }

    func testAStillScreenIsOnePicture() {
        XCTAssertEqual(moving("aaaa").count, 1)
        XCTAssertEqual(moving("a"), 0...0)
    }

    /// A new series replaces an old one in the folder, and nothing else there.
    func testOnlyItsOwnFilesAreReplaced() {
        for name in ["frame-00-0000ms.png", "frame-112-10000ms.png", "frames.json", "strip.png"] { XCTAssertTrue(FrameRecorder.isFrame(name), name) }
        for name in ["frame.png", "my-frame-00-0000ms.png", "Overview.png", "frames.json.bak"] { XCTAssertFalse(FrameRecorder.isFrame(name), name) }
    }

    func testTheOptions() throws {
        XCTAssertThrowsError(try FrameRecorder(Args(["frames", "root"])))
        let r = try FrameRecorder(Args(["frames", "root", "--png", "out", "--for", "400"]))
        XCTAssertEqual([r.length, r.every], [400, 33])
        XCTAssertThrowsError(try FrameRecorder(Args(["frames", "root", "--png", "out", "--every", "soon"])))
        XCTAssertThrowsError(try FrameRecorder(Args(["frames", "root", "--png", "out", "--for", "60000"])))
    }
}
