import XCTest

final class PlayerZoomUITests: XCTestCase {
    // The card is pulled from anywhere but its bars, whichever way the finger sets off, and goes
    // straight down, as Music's. Inspect the recording as well: the end state alone can't tell
    // whether the card tilted or the cover came away from it.
    @MainActor func testCardIsPulledFromAnywhere() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        func pull(_ from: XCUICoordinate, _ to: XCUICoordinate, _ speed: CGFloat, hold: TimeInterval = 0) {
            from.press(forDuration: 0.03, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: speed), thenHoldForDuration: hold)
        }
        func open() {
            title.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 6))
        }

        open()
        pull(at(0.22, 0.25), at(0.86, 0.36), 380, hold: 0.4)
        XCTAssertTrue(close.isHittable, "A short sideways pull goes back up")
        pull(at(0.22, 0.25), at(0.87, 0.87), 470, hold: 0.2)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6), "A diagonal pull closes it")

        // From a button, which must not also be pressed.
        open()
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.isHittable)
        let button = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pull(button, button.withOffset(CGVector(dx: 0, dy: 60)), 200, hold: 0.4)
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "The pull pressed the button under it")
        pull(button, at(0.5, 0.97), 1200)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))

        // As soon as it is tapped. Before the opening has settled that does nothing, as in Music;
        // the next pull closes it. Which of the two this one is depends on how fast the test runs.
        title.tap()
        pull(at(0.5, 0.3), at(0.5, 0.8), 1500)
        if !close.waitForNonExistence(timeout: 2) {
            XCTAssertTrue(close.isHittable, "A swipe during the opening left the player halfway")
            pull(at(0.5, 0.3), at(0.5, 0.8), 1500)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)

        // The queue: from its header, and from the list's top.
        open()
        app.buttons["Queue"].firstMatch.tap()
        pull(at(0.5, 0.45), at(0.5, 0.9), 900)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6), "The list's top pulls the card")
        XCTAssertTrue(title.isHittable)

        // It opens again where it was closed.
        open()
        XCTAssertTrue(app.buttons["Queue"].firstMatch.isSelected, "The player forgot it was on the queue")
        app.buttons["Queue"].firstMatch.tap()
        XCTAssertFalse(app.buttons["Queue"].firstMatch.isSelected)
        // From the bottom row, where there is hardly any screen left to pull it over.
        pull(at(0.35, 0.91), at(0.35, 0.99), 900)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6), "A swipe from the bottom row closes it")
        XCTAssertTrue(title.isHittable)
        // From a button in it, which must not also be pressed, and still works when tapped.
        open()
        let queue = app.buttons["Queue"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pull(queue, queue.withOffset(CGVector(dx: 0, dy: 25)), 60, hold: 0.4)
        XCTAssertTrue(close.isHittable, "A short pull goes back up")
        XCTAssertFalse(app.buttons["Queue"].firstMatch.isSelected, "The pull pressed the button under it")
        queue.tap()
        XCTAssertTrue(app.buttons["Queue"].firstMatch.isSelected)
        queue.tap()
        pull(queue, at(0.8, 0.99), 900)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6), "A swipe from a bottom button closes it")

        // The progress bar keeps its finger.
        open()
        let bar = app.otherElements["Position"].firstMatch
        if bar.exists {
            let spot = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            pull(spot, spot.withOffset(CGVector(dx: 10, dy: 250)), 900)
            XCTAssertTrue(close.isHittable, "The bar's drag moved the card")
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.isHittable)
    }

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
