// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Abacus.AI, Inc.
// Added in a modified version of abacusai/simless, with some code from the original, see NOTICE.

import XCTest

/// Where XCUITest fails a test or a tap does nothing. A host that let these
/// through would pass tests that fail on an iPhone.
final class StrictnessUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ lab: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-SimlessDemoLab", lab]
        app.launch()
        return app
    }

    /// Two buttons of one name: a query for the only one fails, the first match is fine.
    @MainActor
    func testANameThatMatchesTwiceFails() throws {
        let app = launch("strict")
        XCTAssertTrue(app.buttons["Twin"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Twin"].exists, "exists doesn't mind several matches")
        XCTExpectFailure("several matches") { app.buttons["Twin"].tap() }
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 0")
        app.buttons["Twin"].firstMatch.tap()
        app.buttons.matching(identifier: "Twin").element(boundBy: 1).tap()
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 2")
    }

    /// An element that isn't there exists as false, and has no label to compare.
    @MainActor
    func testReadingAMissingElementFails() throws {
        let app = launch("strict")
        XCTAssertTrue(app.staticTexts["lab.taps"].waitForExistence(timeout: 10))
        let missing = app.buttons["Not here"]
        XCTAssertFalse(missing.exists)
        XCTAssertFalse(missing.isHittable)
        XCTExpectFailure("no match") { _ = missing.label }
        XCTExpectFailure("no match") { _ = missing.isEnabled }
    }

    /// Typing needs keyboard focus: typeText doesn't tap the field first.
    @MainActor
    func testTypingWithoutFocusFails() throws {
        let app = launch("strict")
        let field = app.textFields["lab.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTExpectFailure("no focus") { field.typeText("Ada") }
        field.tap()
        field.typeText("Ada")
        XCTAssertEqual(field.value as? String, "Ada")
    }

    /// Behind an alert nothing is hittable, and a tap at a coordinate there stays with the alert.
    @MainActor
    func testAnAlertTakesTheScreen() throws {
        let app = launch("strict")
        let bottom = app.buttons["lab.bottom"]
        XCTAssertTrue(bottom.waitForExistence(timeout: 10))
        let point = bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue(bottom.isHittable)
        app.buttons["Show alert"].tap()
        XCTAssertTrue(app.alerts["Sure?"].waitForExistence(timeout: 5))
        XCTAssertFalse(bottom.exists && bottom.isHittable)
        if bottom.exists { point.tap() }
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.alerts["Sure?"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 0")
        bottom.tap()
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 100")
    }

    /// A button the keyboard covers can't be tapped.
    @MainActor
    func testTheKeyboardCoversWhatIsBehindIt() throws {
        let app = launch("strict")
        let field = app.textFields["lab.name"], bottom = app.buttons["lab.bottom"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(bottom.isHittable)
        XCTExpectFailure("covered by the keyboard") { bottom.tap() }
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 0")
    }

    /// A row whose middle is out of sight is touched where it shows.
    @MainActor
    func testARowHalfOutOfSightIsHittable() throws {
        let app = launch("strict")
        let row = app.buttons["Tall 1"]   // 50 of its 200 points show
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.isHittable)
        row.tap()
        XCTAssertEqual(app.staticTexts["lab.taps"].label, "taps 10")
    }

    /// A tap on a control that is turned off does nothing, and doesn't fail.
    @MainActor
    func testDisabledControlsDoNothing() throws {
        let app = launch("disabled")
        let log = app.staticTexts["lab.log"], values = app.staticTexts["lab.values"]
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Off button"].isEnabled)
        app.buttons["Off button"].tap()
        app.steppers.firstMatch.buttons.element(boundBy: 1).tap()
        app.buttons["Off menu"].tap()
        XCTAssertFalse(app.buttons["Inside"].exists, "A disabled menu opened")
        XCTAssertEqual(log.label, "nothing")
        XCTAssertEqual(values.label, "count 3 level 50")
    }

    /// Nor does a menu item that is turned off, or an alert's button.
    @MainActor
    func testDisabledMenuItemsAndAlertButtonsDoNothing() throws {
        let app = launch("disabled")
        let log = app.staticTexts["lab.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        app.buttons["Menu"].tap()
        XCTAssertTrue(app.buttons["Off item"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Off item"].isEnabled)
        app.buttons["Off item"].tap()
        XCTAssertEqual(log.label, "nothing")
        app.buttons["On item"].tap()
        XCTAssertEqual(log.label, "on")
        app.buttons["Ask"].tap()
        let save = app.alerts.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.alerts.firstMatch.exists, "A disabled button closed the alert")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertEqual(log.label, "on")
    }

    /// A low sheet moves up above the keyboard, and its buttons with it.
    @MainActor
    func testALowSheetStaysAboveTheKeyboard() throws {
        let app = launch("lowsheet")
        app.buttons["Open"].tap()
        let save = app.buttons["Save"], keyboard = app.keyboards.firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isHittable)
        XCTAssertLessThan(save.frame.maxY, keyboard.frame.minY)
        app.textFields["lab.amount"].typeText("12")
        save.tap()
        XCTAssertEqual(app.staticTexts["lab.log"].label, "12")
    }

    /// A row behind the tab bar is scrolled clear of it before the tap, and the tab stays.
    @MainActor
    func testARowBehindTheTabBarIsScrolledClear() throws {
        let app = launch("behindbar")
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        let middle = bar.frame.midY
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Row '")).allElementsBoundByIndex
        let covered = try XCTUnwrap(rows.first { $0.frame.minY <= middle && $0.frame.maxY > middle }, "No row behind the tab bar")
        let name = covered.label
        XCTAssertFalse(covered.isHittable)
        app.buttons[name].tap()
        XCTAssertEqual(app.staticTexts["lab.log"].label, name.lowercased())
        XCTAssertFalse(app.staticTexts["Other screen"].exists)
        XCTAssertLessThanOrEqual(app.buttons[name].frame.maxY, bar.frame.minY)
    }
}
