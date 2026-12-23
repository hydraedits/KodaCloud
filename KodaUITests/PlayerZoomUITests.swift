import XCTest

final class PlayerZoomUITests: XCTestCase {
    @MainActor func testPausedArtworkReturnsAfterDragAndReversal() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        capture("mini")
        title.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        capture("expanded")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 55)),
                    withVelocity: XCUIGestureVelocity(rawValue: 160), thenHoldForDuration: 0.5)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        capture("cancelled")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
        capture("after-close")
        title.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)),
                    withVelocity: XCUIGestureVelocity(rawValue: 310), thenHoldForDuration: 0.2)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
        capture("after-drag")

        // No pause at the bottom. Fast releases may precede the first
        // presentation-layer sample of the system's zoom viewport.
        title.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 315)),
                    withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
        capture("after-flick")

        // A high-velocity release near the home indicator can have almost
        // no native transition time left. Check the recorded motion here,
        // not just the end state, which also passes for a disappearing cover.
        title.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        top.press(forDuration: 0.05, thenDragTo: bottom,
                  withVelocity: XCUIGestureVelocity(rawValue: 1800), thenHoldForDuration: 0)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
        capture("after-bottom-flick")

        app.tabBars.buttons["Library"].firstMatch.tap()
        app.swipeUp()
        capture("inline")
        XCTAssertFalse(app.buttons["Next"].firstMatch.isHittable)
        title.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
        capture("inline-return")
    }
}
