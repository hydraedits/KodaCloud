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

        // The queue: from the song at its top. In the list under it a pull brings up History.
        open()
        app.buttons["Queue"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1)
        pull(at(0.45, 0.14), at(0.45, 0.7), 900)
        XCTAssertTrue(close.waitForNonExistence(timeout: 6), "The song in the queue pulls the card")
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

    // The lines at the end of a row move the song, and only the song: the swipe that closes the
    // player once came down with it, from the first row, where the list is at its top.
    @MainActor func testQueueRowIsMovedByItsLines() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        let third = app.staticTexts["Queued 3"].firstMatch
        // Until the opening has settled the button does nothing.
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(third.isHittable)
        Thread.sleep(forTimeInterval: 1)

        let step = third.frame.midY - first.frame.midY
        let lines = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width - 29, dy: first.frame.midY + 8))
        let top = queue.frame.minY
        let remove = app.buttons["Remove from Queue"].firstMatch
        // Resting on the lines first: the row's menu came up under the finger and took the row from it.
        lines.press(forDuration: 1.2, thenDragTo: lines.withOffset(CGVector(dx: 0, dy: 10)),
                    withVelocity: XCUIGestureVelocity(rawValue: 100), thenHoldForDuration: 0.2)
        XCTAssertFalse(remove.exists, "The menu came up under a finger on the lines")
        XCTAssertLessThan(first.frame.midY, third.frame.midY)
        lines.press(forDuration: 0.9, thenDragTo: lines.withOffset(CGVector(dx: 0, dy: step + 6)),
                    withVelocity: XCUIGestureVelocity(rawValue: 500), thenHoldForDuration: 0.4)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(queue.frame.minY, top, accuracy: 1, "The player came down with the row")
        XCTAssertGreaterThan(first.frame.midY, third.frame.midY, "The row did not move")

        third.press(forDuration: 1)
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Play Next"].firstMatch.exists)
    }

    /// The song playing is on already: its menu doesn't offer to put it next or last, or to pin it.
    @MainActor func testMenuOfTheSongPlayingDoesNotQueueIt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        let more = app.buttons.matching(identifier: "More").allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(more).tap()
        XCTAssertTrue(app.buttons["Start Radio"].firstMatch.waitForExistence(timeout: 5))
        for title in ["Play Next", "Play Last", "Add to Queue", "Pin"] {
            XCTAssertFalse(app.buttons[title].firstMatch.exists, title)
        }
    }

    /// The page goes back down to the song that was picked, and History is off the screen again.
    @MainActor func testPickingFromHistoryGoesToTheSong() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        Thread.sleep(forTimeInterval: 1)
        let next = app.staticTexts["Up Next"].firstMatch
        let rest = next.frame.midY
        let clear = app.buttons["Clear History"].firstMatch
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 300)),
                     withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        app.staticTexts["Played 11"].firstMatch.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 4), "History is still there")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(next.frame.midY, rest, accuracy: 2, "The page didn't go to the song")
    }

    /// The songs played before are above the one playing, out of sight until the page is pulled down.
    @MainActor func testQueueHistoryIsAboveTheSongPlaying() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        let rest = first.frame.midY
        let clear = app.buttons["Clear History"].firstMatch
        XCTAssertFalse(clear.exists, "History shows before it is asked for")

        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let below = middle.withOffset(CGVector(dx: 0, dy: 130))
        middle.press(forDuration: 0.05, thenDragTo: below, withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        let newest = app.staticTexts["Played 12"].firstMatch
        XCTAssertTrue(newest.isHittable)
        XCTAssertLessThan(newest.frame.midY, first.frame.midY)

        // A flick back stops at the song playing, not somewhere in the queue.
        below.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -60)),
                    withVelocity: 3000, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(first.frame.midY, rest, accuracy: 1)
        XCTAssertFalse(clear.exists)

        // Cleared, the page goes back to the song. It once stayed down where History had been, blank.
        for _ in 0..<2 {
            middle.press(forDuration: 0.05, thenDragTo: below, withVelocity: 600, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        app.alerts.buttons["Clear"].firstMatch.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(newest.exists)
        XCTAssertEqual(first.frame.midY, rest, accuracy: 1)
        XCTAssertTrue(first.isHittable)
    }

    /// A song removed takes no other with it, and the queue opens at the song playing.
    @MainActor func testQueueHistoryLosesOneSongAtATimeAndIsPutAway() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        let rest = first.frame.midY
        let clear = app.buttons["Clear History"].firstMatch
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 130)),
                     withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)

        // The red button took the song under it along, and then the one playing.
        let gone = app.staticTexts["Played 11"].firstMatch
        let row = gone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        row.withOffset(CGVector(dx: 150, dy: 0)).press(forDuration: 0.02, thenDragTo: row.withOffset(CGVector(dx: 30, dy: 0)),
                                                      withVelocity: 700, thenHoldForDuration: 0.1)
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(gone.waitForNonExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.staticTexts["Played 10"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Played 12"].firstMatch.isHittable)

        // From the cover back to the queue, the page is at the song again.
        queue.tap()
        Thread.sleep(forTimeInterval: 1)
        // Its rows are still there, below the screen.
        XCTAssertFalse(queue.isSelected)
        queue.tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(queue.isSelected)
        XCTAssertFalse(clear.exists, "History is still pulled down")
        XCTAssertEqual(first.frame.midY, rest, accuracy: 2)
        app.terminate()
    }

    /// A song picked further on in the queue came to be halfway down the page, with History over it.
    @MainActor func testQueueGoesToTheSongThatIsPicked() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        let rest = first.frame.midY

        // Moved up by its lines as far as they go, it is the first, not back where it was.
        let second = app.staticTexts["Queued 2"].firstMatch
        let lines = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width - 29, dy: second.frame.midY + 8))
        lines.press(forDuration: 0.3, thenDragTo: lines.withOffset(CGVector(dx: 0, dy: -150)),
                    withVelocity: 300, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(second.frame.midY, rest, accuracy: 1)
        XCTAssertGreaterThan(first.frame.midY, rest)

        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        low.press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)),
                  withVelocity: 1500, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(second.exists && second.isHittable, "The queue did not scroll")
        // How far the queue coasts differs, so one that is well in sight now is picked.
        let top = try XCTUnwrap((5...16).first { app.staticTexts["Queued \($0)"].firstMatch.isHittable })
        let picked = app.staticTexts["Queued \(top + 2)"].firstMatch
        XCTAssertTrue(picked.isHittable)
        picked.tap()
        // It is the song at the top now, and the next one is where the first one was.
        let next = app.staticTexts["Queued \(top + 3)"].firstMatch
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(next.exists)
        XCTAssertEqual(next.frame.midY, rest, accuracy: 1)
        XCTAssertFalse(app.buttons["Clear History"].firstMatch.exists, "History came down with it")
        app.terminate()
    }

    /// One song played before: it was under the heading, and the page went back as if there were none.
    @MainActor func testShortQueueHistory() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYER"] = "1"
        app.launchEnvironment["KODA_UI_QUEUE"] = "1"
        app.launchEnvironment["KODA_UI_PLAYED"] = "1"
        app.launch()
        let title = app.staticTexts["Zoom Fixture"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 6))
        let queue = app.buttons["Queue"].firstMatch
        let first = app.staticTexts["Queued 1"].firstMatch
        for _ in 0..<4 where !queue.isSelected {
            queue.tap()
            _ = first.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        let rest = first.frame.midY
        let clear = app.buttons["Clear History"].firstMatch
        let played = app.staticTexts["Played 12"].firstMatch
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 130)),
                     withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertGreaterThan(played.frame.minY, clear.frame.maxY, "The heading is over the only song")
        XCTAssertFalse(app.staticTexts["Played 11"].firstMatch.exists)

        played.press(forDuration: 1.2)
        app.buttons["Play Next"].firstMatch.tap()
        XCTAssertTrue(played.waitForExistence(timeout: 3))
        played.press(forDuration: 1.2)
        app.buttons["Remove from History"].firstMatch.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        // It is next now, where the first one was.
        XCTAssertEqual(played.frame.midY, rest, accuracy: 1)
        XCTAssertGreaterThan(first.frame.midY, rest)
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
