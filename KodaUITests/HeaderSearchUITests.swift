import XCTest

final class HeaderSearchUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["KODA_UI_SMOKE"] = "1"
        app.launchEnvironment["KODA_PROFILE_DIAGNOSTICS"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["home.profile"].waitForExistence(timeout: 20))
        return app
    }

    @MainActor private func select(_ title: String, in app: XCUIApplication) {
        let button = app.tabBars.buttons[title]
        if !button.isHittable {
            let selected = app.tabBars.buttons.matching(NSPredicate(format: "isSelected == true")).firstMatch
            if selected.exists { selected.tap() }
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isHittable)
        button.tap()
    }

    @MainActor private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func capturePartialScroll(_ name: String, in app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        screenshot(name)
        app.swipeDown(velocity: .slow)
    }

    @MainActor func testTopControlsActuallyOpenTheirDestinations() throws {
        let app = launch()
        let mode = app.buttons["home.mode"]
        XCTAssertTrue(mode.isHittable)
        screenshot("home-headers")
        mode.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Video"].firstMatch.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)).tap()
        let profile = app.buttons["home.profile"]
        profile.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["Add Profile…"].waitForExistence(timeout: 5))
        screenshot("profile-hold-preview")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)).tap()
        profile.tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        screenshot("settings-opened")
        app.navigationBars["Settings"].buttons["Done"].tap()
        app.navigationBars["Profile"].buttons["Done"].tap()
        select("Library", in: app)
        let edit = app.buttons["header.action.Edit"]
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        let done = app.buttons["header.action.Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        screenshot("library-header")
        let liked = app.buttons["Liked Songs"].firstMatch
        XCTAssertTrue(liked.waitForExistence(timeout: 5))
        liked.tap()
        XCTAssertTrue(app.staticTexts["Liked Songs"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["header.action.Edit"].exists)
        screenshot("library-liked-destination")
        app.navigationBars.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(edit.isHittable)
        screenshot("library-after-back")
    }

    @MainActor func testHeadingsAlignAndScrollAway() throws {
        let app = launch()
        let homeY = app.buttons["home.mode"].frame.midY
        select("Radio", in: app)
        let radio = app.descendants(matching: .any)["root.title.Radio"].firstMatch
        XCTAssertTrue(radio.waitForExistence(timeout: 5))
        XCTAssertEqual(radio.frame.midY, homeY, accuracy: 2)
        screenshot("radio-header-alignment")
        select("Library", in: app)
        let library = app.descendants(matching: .any)["root.title.Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertEqual(library.frame.midY, homeY, accuracy: 2)
        capturePartialScroll("library-partial-scroll-blur", in: app)
        app.swipeUp(velocity: .slow)
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: library)
        wait(for: [hidden], timeout: 5)
        screenshot("library-scrolled-header")
        app.swipeDown(velocity: .slow)
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        select("Search", in: app)
        let search = app.descendants(matching: .any)["root.title.Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.frame.midY, homeY, accuracy: 2)
        screenshot("search-header-alignment")
        capturePartialScroll("search-partial-scroll-blur", in: app)
        app.swipeUp(velocity: .slow)
        let searchHidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: search)
        wait(for: [searchHidden], timeout: 5)
        screenshot("search-categories-scrolled")
        app.swipeDown(velocity: .slow)
        XCTAssertTrue(search.waitForExistence(timeout: 5))
    }

    @MainActor func testSearchCancelDoesNotRetainTheQuery() throws {
        let app = launch()
        select("Search", in: app)
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("zedd clarity\n")
        let cancel = app.buttons["header.action.Cancel Search"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        screenshot("search-before-cancel")
        cancel.tap()
        XCTAssertTrue(app.descendants(matching: .any)["root.title.Search"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse((field.value as? String ?? "").localizedCaseInsensitiveContains("zedd clarity"))
        screenshot("search-after-cancel")
        field.tap()
        XCTAssertFalse((field.value as? String ?? "").localizedCaseInsensitiveContains("zedd clarity"))
    }
}
