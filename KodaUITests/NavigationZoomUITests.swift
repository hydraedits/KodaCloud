import XCTest

/// Functional return/gesture ownership checks. XCTest normally waits for idle between
/// commands; the owner must also verify fast interruption during the opening animation.
final class NavigationZoomUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor func testPlaylistZoomReturnReleasesTheDepartedPage() throws {
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["home.profile"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Library"].tap()
        let playlist = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "UI Fixture 20")).firstMatch
        XCTAssertTrue(playlist.waitForExistence(timeout: 5))
        playlist.tap()
        let back = app.navigationBars.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        capture("playlist-zoom-open")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        start.press(forDuration: 0.02,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)),
                    withVelocity: XCUIGestureVelocity(rawValue: 1200), thenHoldForDuration: 0)
        capture("playlist-after-return-gesture")
        XCTAssertTrue(app.buttons["header.action.Edit"].waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists, "Completed zoom must remove the detail navigation item")
        XCTAssertFalse(app.buttons["Find Music"].isHittable, "Departed playlist controls must not accept taps")
        capture("playlist-zoom-returned")
        let y = playlist.frame.minY
        let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        drag.press(forDuration: 0.02,
                   thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
                   withVelocity: XCUIGestureVelocity(rawValue: 350), thenHoldForDuration: 0.2)
        XCTAssertLessThan(playlist.frame.minY, y - 60, "The first returning-page drag must scroll")
        capture("playlist-zoom-first-scroll")
    }

    @MainActor func testSearchPlaylistReopensAndReturnsToScrollableResults() throws {
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["home.profile"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Search"].tap()
        let field = app.textFields["Search"]
        field.tap()
        let sources = app.descendants(matching: .any)["search.source-scopes"].firstMatch
        sources.buttons["YouTube"].tap()
        field.typeText("ui navigation\n")
        let filters = app.descendants(matching: .any)["search.result-filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 5))
        filters.buttons["Playlists"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Test Playlist 2")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let y = row.frame.midY
        for attempt in 1...2 {
            row.tap()
            let back = app.navigationBars.buttons["Back"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Test Playlist 2"].firstMatch.waitForExistence(timeout: 5))
            capture("search-playlist-open-\(attempt)")
            if attempt == 1 {
                back.tap()
            } else {
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.35))
                edge.press(forDuration: 0.02,
                           thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.35)),
                           withVelocity: XCUIGestureVelocity(rawValue: 1200), thenHoldForDuration: 0)
            }
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.isHittable)
            XCTAssertTrue(filters.buttons["Playlists"].isSelected)
            XCTAssertFalse(back.exists)
            XCTAssertEqual(row.frame.midY, y, accuracy: 2)
        }
        let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        // A list only follows the finger once it has taken the touch for a scroll. GitHub's Mac sees
        // few of a short drag's steps, and 65 points at 300 moved it by 12. A touch the page before
        // held on to would still move it by none.
        drag.press(forDuration: 0.02, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: -120)),
                   withVelocity: XCUIGestureVelocity(rawValue: 200), thenHoldForDuration: 0.3)
        XCTAssertLessThan(row.frame.midY, y - 25)
        capture("search-playlist-first-scroll")
    }

    @MainActor private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
