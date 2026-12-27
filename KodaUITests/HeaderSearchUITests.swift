import XCTest
import UIKit

final class HeaderSearchUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func launch(snow: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        if !snow { app.launchArguments += ["-koda.festive.snow", "<false/>"] }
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

    /// Contrast at letter edges in the bottom third must survive a small scroll.
    /// A uniform blur over the entire heading passes existence tests but fails this check.
    @MainActor private func lowerTitleSharpness(_ title: XCUIElement) -> Double {
        let frame = title.frame
        let screenshot = XCUIScreen.main.screenshot().image
        guard let image = screenshot.cgImage else { XCTFail("Missing screenshot pixels"); return 0 }
        let scale = CGFloat(image.width) / screenshot.size.width
        let rect = CGRect(x: frame.minX, y: frame.minY + frame.height * 0.67,
                          width: frame.width, height: frame.height * 0.33)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let crop = image.cropping(to: rect),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                                      bitsPerComponent: 8, bytesPerRow: crop.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = context.data else { XCTFail("Cannot measure title screenshot"); return 0 }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var energy = 0.0
        for y in 0..<crop.height {
            for x in 1..<crop.width {
                let index = y * crop.width + x
                energy += abs(Double(pixels[index]) - Double(pixels[index - 1]))
            }
        }
        return energy / Double(crop.width * crop.height)
    }

    /// Accessibility can still find a label that glass paints over. Inspect the visible ink too.
    @MainActor private func assertSelectedFilterLabelVisible(_ button: XCUIElement, in app: XCUIApplication) {
        let screenshot = XCUIScreen.main.screenshot().image
        guard let image = screenshot.cgImage else { XCTFail("Missing filter pixels"); return }
        let scale = CGFloat(image.width) / app.frame.width
        let rect = button.frame.insetBy(dx: 10, dy: 7)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let crop = image.cropping(to: rect),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                                      bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { XCTFail("Cannot inspect selected filter"); return }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var whitePixels = 0
        for pixel in 0..<(crop.width * crop.height) {
            let offset = pixel * 4
            if pixels[offset] > 230 && pixels[offset + 1] > 230 && pixels[offset + 2] > 230 { whitePixels += 1 }
        }
        XCTAssertGreaterThan(Double(whitePixels), Double(crop.width * crop.height) * 0.005,
                             "Selected filter text must remain visible above its glass")
    }

    @MainActor private func capturePartialScroll(_ name: String, title: XCUIElement, in app: XCUIApplication) {
        let sharpness = lowerTitleSharpness(title)
        XCTAssertGreaterThan(sharpness, 1, "The initial heading must be visibly rendered")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47))
        // A 250 pt/s “slow” flick can coast past the header after release. This is
        // a partial-position image check, so move slowly enough to stop in that position.
        start.press(forDuration: 0.05, thenDragTo: end,
                    withVelocity: XCUIGestureVelocity(rawValue: 45), thenHoldForDuration: 0.6)
        screenshot(name)
        let scrolled = lowerTitleSharpness(title)
        XCTAssertGreaterThan(scrolled, sharpness * 0.6,
                             "The heading below the status-bar edge must stay sharp, not blur as a whole")
        app.swipeDown(velocity: .slow)
    }

    @MainActor private func returnToTop(_ title: XCUIElement, expectedY: CGFloat, in app: XCUIApplication) {
        // A full swipe is not its own inverse on a different viewport/inertial state.
        // Verify the actual resting heading, not a fixed gesture count.
        for _ in 0..<4 {
            if title.exists && abs(title.frame.midY - expectedY) < 2 { return }
            app.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.frame.midY, expectedY, accuracy: 2)
    }

    @MainActor func testTopControlsActuallyOpenTheirDestinations() throws {
        let app = launch()
        let mode = app.buttons["home.mode"]
        XCTAssertTrue(mode.isHittable)
        screenshot("home-headers")
        mode.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Video"].firstMatch.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3)).tap()
        let menuClosed = expectation(for: NSPredicate(format: "exists == false"),
                                     evaluatedWith: app.descendants(matching: .any)["Video"].firstMatch)
        // One look at the screen has taken 9 s on GitHub's Mac.
        wait(for: [menuClosed], timeout: 30)
        // Native menu dismissal/glass settling can outlast the idle signal on CI.
        Thread.sleep(forTimeInterval: 0.8)
        let profile = app.buttons["home.profile"]
        XCTAssertTrue(profile.isHittable)
        profile.press(forDuration: 2.0)
        XCTAssertTrue(app.buttons["Add Profile…"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Profile"].exists, "A hold must open the menu, not run the primary tap")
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
        capturePartialScroll("library-partial-scroll-blur", title: library, in: app)
        app.swipeUp(velocity: .slow)
        // Native toolbar accessibility can retain an offscreen label after its drawing
        // has scrolled away (CI166). Existence alone is not screen visibility.
        screenshot("library-after-scroll-gesture")
        let hidden = expectation(for: NSPredicate(format: "exists == false OR hittable == false"), evaluatedWith: library)
        wait(for: [hidden], timeout: 5)
        screenshot("library-scrolled-header")
        returnToTop(library, expectedY: homeY, in: app)
        select("Search", in: app)
        let search = app.descendants(matching: .any)["root.title.Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.frame.midY, homeY, accuracy: 2)
        screenshot("search-header-alignment")
        let category = app.buttons["Category 1"]
        XCTAssertTrue(category.exists)
        XCTAssertEqual(category.frame.width / category.frame.height, 16.0 / 9.0, accuracy: 0.02,
                       "Category cards should retain the measured Music reference proportions")
        capturePartialScroll("search-partial-scroll-blur", title: search, in: app)
        app.swipeUp(velocity: .slow)
        screenshot("search-after-scroll-gesture")
        let searchHidden = expectation(for: NSPredicate(format: "exists == false OR hittable == false"), evaluatedWith: search)
        wait(for: [searchHidden], timeout: 5)
        screenshot("search-categories-scrolled")
        returnToTop(search, expectedY: homeY, in: app)
    }

    @MainActor func testSearchCancelDoesNotRetainTheQuery() async throws {
        let app = launch()
        let homeControl = app.buttons["home.profile"].frame
        select("Search", in: app)
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let fieldBar = app.descendants(matching: .any)["search.field-bar"].firstMatch
        // The field already exists while its activation animation is moving it.
        XCTAssertTrue(fieldBar.waitForExistence(timeout: 5))
        let deadline = ContinuousClock.now + .seconds(5)
        while abs(fieldBar.frame.minY - homeControl.minY) > 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(fieldBar.frame.minY, homeControl.minY, accuracy: 2,
                       "Active Search should align with the root header control row")
        let sources = app.descendants(matching: .any)["search.source-scopes"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        for title in ["YouTube", "SoundCloud", "Library", "All"] {
            let source = sources.buttons[title]
            source.tap()
            XCTAssertTrue(source.isSelected, "Source selection did not update: " + title)
        }
        screenshot("search-editing-source-scopes")
        let sourceRowFrame = sources.frame
        field.typeText("zedd clarity\n")
        let cancel = app.buttons["header.action.Cancel Search"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertEqual(cancel.frame.minY, homeControl.minY, accuracy: 2)
        XCTAssertEqual(cancel.frame.width, homeControl.width, accuracy: 1)
        XCTAssertEqual(cancel.frame.minX - fieldBar.frame.maxX, 11, accuracy: 1)
        let filters = app.descendants(matching: .any)["search.result-filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 10))
        XCTAssertEqual(filters.frame.minY - fieldBar.frame.maxY, 10, accuracy: 2)
        XCTAssertEqual(filters.frame.minY, sourceRowFrame.minY, accuracy: 0.5,
                       "Result and source filters must stay on the same row")
        XCTAssertEqual(filters.frame.height, sourceRowFrame.height, accuracy: 0.5)
        XCTAssertEqual(filters.buttons["All"].frame.minX, fieldBar.frame.minX, accuracy: 0.5)
        XCTAssertEqual(filters.buttons["Playlists"].frame.maxX, cancel.frame.maxX, accuracy: 0.5,
                       "Both outer margins must match the source bar")
        let filterTitles = ["All", "Songs", "Albums", "Artists", "Playlists"]
        let initialFrames = Dictionary(uniqueKeysWithValues: filterTitles.map { ($0, filters.buttons[$0].frame) })
        for title in ["Songs", "Albums", "Artists", "Playlists", "All"] {
            let filter = filters.buttons[title]
            if !filter.isHittable { filters.swipeLeft(velocity: .slow) }
            if !filter.isHittable { filters.swipeRight(velocity: .slow) }
            filter.tap()
            XCTAssertTrue(filter.isSelected, "Result selection did not update: " + title)
            for name in filterTitles {
                let frame = filters.buttons[name].frame
                XCTAssertEqual(frame.minX, initialFrames[name]!.minX, accuracy: 0.5,
                               "Selecting a filter must not move neighboring labels")
                XCTAssertEqual(frame.width, initialFrames[name]!.width, accuracy: 0.5)
                XCTAssertEqual(frame.height, 36, accuracy: 0.5,
                               "Result pills must match Music's 36 pt height")
            }
            assertSelectedFilterLabelVisible(filter, in: app)
            // Native glass keeps morphing after XCTest considers the app idle.
            // Compare its settled state, as with the Apple Music reference captures.
            try await Task.sleep(for: .milliseconds(800))
            screenshot("search-filter-" + title.lowercased())
            assertSelectedFilterLabelVisible(filter, in: app)
        }
        screenshot("search-before-cancel")
        let resultFieldFrame = fieldBar.frame
        let resultFilterFrame = filters.frame
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -120)),
                    withVelocity: XCUIGestureVelocity(rawValue: 45), thenHoldForDuration: 0.6)
        XCTAssertEqual(fieldBar.frame.minY, resultFieldFrame.minY, accuracy: 0.5)
        XCTAssertEqual(filters.frame.minY, resultFilterFrame.minY, accuracy: 0.5)
        assertSelectedFilterLabelVisible(filters.buttons["All"], in: app)
        screenshot("search-filter-backdrop-scrolled")
        cancel.tap()
        XCTAssertTrue(app.descendants(matching: .any)["root.title.Search"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse((field.value as? String ?? "").localizedCaseInsensitiveContains("zedd clarity"))
        screenshot("search-after-cancel")
        field.tap()
        XCTAssertFalse((field.value as? String ?? "").localizedCaseInsensitiveContains("zedd clarity"))
        let editingSources = app.descendants(matching: .any)["search.source-scopes"].firstMatch
        XCTAssertTrue(editingSources.waitForExistence(timeout: 5))
        editingSources.buttons["YouTube"].tap()
        field.typeText("zedd clarity\n")
        XCTAssertTrue(app.staticTexts["Top result"].firstMatch.waitForExistence(timeout: 15))
        let filterY = filters.frame.minY
        screenshot("youtube-results-before-top-pull")
        let pull = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        pull.press(forDuration: 0.05, thenDragTo: pull.withOffset(CGVector(dx: 0, dy: 90)),
                   withVelocity: XCUIGestureVelocity(rawValue: 45), thenHoldForDuration: 1)
        XCTAssertEqual(filters.frame.minY, filterY, accuracy: 0.5)
        XCTAssertEqual(fieldBar.frame.minY, homeControl.minY, accuracy: 0.5)
        screenshot("youtube-results-after-top-pull")
        // The retained recording includes the held overscroll, for separator/edge review.
    }
    @MainActor func testSearchCardsOpenOnlyOneDestination() throws {
        let app = launch()
        select("Search", in: app)
        let field = app.textFields["Search"]
        field.tap()
        let sources = app.descendants(matching: .any)["search.source-scopes"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        sources.buttons["YouTube"].tap()
        field.typeText("ui navigation\n")
        let filters = app.descendants(matching: .any)["search.result-filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 5))
        for (category, prefix, title) in [("Albums", "search.collection.a:ui-album-", "Test Album "),
                                          ("Artists", "search.artist.", "Test Artist ")] {
            filters.buttons[category].tap()
            let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            XCTAssertTrue(cards.element(boundBy: 1).waitForExistence(timeout: 5))
            screenshot("search-" + category.lowercased() + "-before-opening")
            for index in 0...1 {
                cards.element(boundBy: index).tap()
                let back = app.navigationBars.buttons["Back"].firstMatch
                XCTAssertTrue(back.waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts[title + String(index + 1)].firstMatch.waitForExistence(timeout: 5),
                              "Only the selected result should open")
                if category == "Albums" {
                    // Fixture albums have no playable tracks. Reserve the same space as a loaded album.
                    let download = app.navigationBars.buttons["Download"].firstMatch
                    XCTAssertTrue(download.waitForExistence(timeout: 3))
                    XCTAssertFalse(download.isEnabled)
                }
                screenshot("search-" + category.lowercased() + "-opened-" + String(index))
                if category == "Artists" {
                    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                    let end = app.coordinate(withNormalizedOffset: CGVector(dx: index == 0 ? 0.22 : 0.85, dy: 0.5))
                    edge.press(forDuration: 0.05, thenDragTo: end,
                               withVelocity: XCUIGestureVelocity(rawValue: index == 0 ? 120 : 1600), thenHoldForDuration: index == 0 ? 0.5 : 0)
                    if index == 0 {
                        XCTAssertTrue(back.waitForExistence(timeout: 5), "A cancelled swipe must keep the artist page")
                        XCTAssertTrue(back.isHittable, "A cancelled zoom must restore the outgoing toolbar")
                        XCTAssertTrue(app.navigationBars.buttons["More"].firstMatch.isHittable)
                        screenshot("artist-after-cancelled-back")
                        back.tap()
                    }
                } else if index == 0 { back.tap() }
                else {
                    let cover = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                    cover.press(forDuration: 0.01,
                                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88)),
                                withVelocity: XCUIGestureVelocity(rawValue: 1600), thenHoldForDuration: 0)
                    // The page is still closing as the finger lifts, for longer on a busy Mac.
                    XCTAssertTrue(back.waitForNonExistence(timeout: 5), "A downward swipe must zoom-dismiss the album")
                }
                XCTAssertTrue(filters.waitForExistence(timeout: 5),
                              "One Back must return to Search, without stacked sibling results")
                XCTAssertTrue(filters.buttons[category].isSelected)
                XCTAssertTrue(cards.element(boundBy: index).isHittable)
                // The first gesture after return must scroll, without another tap to
                // clear a menu button’s retained tracking/highlight state.
                let anchor = cards.element(boundBy: 2)
                let restingY = anchor.frame.midY
                let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                drag.press(forDuration: 0.01, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: -80)),
                           withVelocity: XCUIGestureVelocity(rawValue: 500), thenHoldForDuration: 0.1)
                XCTAssertTrue(anchor.exists)
                XCTAssertLessThan(anchor.frame.midY, restingY - 20, "The first return gesture must scroll")
                screenshot("search-first-scroll-after-" + category.lowercased() + String(index))
                returnToTop(anchor, expectedY: restingY, in: app)
            }
        }
        filters.buttons["All"].tap()
        for item in ["a:ui-album-2", "r:ui-artist-2", "p:ui-playlist-2"] {
            let card = app.buttons["search.collection." + item]
            for _ in 0..<4 {
                if card.exists && card.isHittable { break }
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(card.isHittable)
            card.press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["Share"].firstMatch.waitForExistence(timeout: 5))
            let preview = app.descendants(matching: .any)["search.collection.preview." + item].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 5), "Show the held card’s native preview")
            XCTAssertLessThan(preview.frame.width, app.frame.width * 0.9, "A shelf must not become the preview")
            screenshot("search-individual-menu-" + item.replacingOccurrences(of: ":", with: "-"))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.18)).tap()
            if item.hasPrefix("r:") {
                card.tap()
                XCTAssertTrue(app.staticTexts["Test Artist 2"].firstMatch.waitForExistence(timeout: 5))
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                edge.press(forDuration: 0.01,
                            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                            withVelocity: XCUIGestureVelocity(rawValue: 1600), thenHoldForDuration: 0)
                XCTAssertTrue(filters.waitForExistence(timeout: 5))
                XCTAssertTrue(filters.buttons["All"].isSelected)
                screenshot("search-all-artist-after-interactive-back")
            }
        }
    }

    /// Retain held interactive-return frames, not only a settled Back screenshot.
    /// The incoming large root heading must travel with its controls throughout the pop.
    @MainActor func testRootTitleReturnsDuringInteractivePop() throws {
        let app = launch()
        select("Library", in: app)
        let title = app.descendants(matching: .any)["root.title.Library"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        screenshot("root-return-library-before-push")
        for (index, section) in ["Liked Songs", "Artists"].enumerated() {
            app.buttons[section].firstMatch.tap()
            let back = app.navigationBars.buttons["Back"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            screenshot("root-return-" + section + "-detail")
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            edge.press(forDuration: 0.05,
                       thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: index == 0 ? 0.8 : 0.22, dy: 0.5)),
                       withVelocity: XCUIGestureVelocity(rawValue: 100), thenHoldForDuration: 1)
            if index == 1 {
                XCTAssertTrue(back.exists, "Cancelled return keeps the detail page")
                screenshot("root-return-cancelled")
                back.tap()
            }
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["header.action.Edit"].isHittable)
            screenshot("root-return-library-restored-" + String(index))
        }
    }

    /// A toolbar row is still on screen after it leaves the navigation bar.
    /// Sample its ink under the status bar, beyond the old one-row removal threshold.
    @MainActor func testHeadersContinueDrawingThroughStatusBar() throws {
        // A snowflake in the strip outshone the heading.
        let app = launch(snow: false)
        for (tab, titleID, anchorName) in [("Library", "root.title.Library", "Liked Songs"),
                                           ("Search", "root.title.Search", "Category 1")] {
            select(tab, in: app)
            let title = app.descendants(matching: .any)[titleID].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            let frame = title.frame
            let anchor = app.buttons[anchorName].firstMatch
            XCTAssertTrue(anchor.exists)
            let initialY = anchor.frame.minY
            // This left-hand strip excludes the clock, island and network indicators.
            let strip = CGRect(x: frame.minX, y: 20, width: 20, height: frame.minY - 24)
            let before = meanLuminance(XCUIScreen.main.screenshot(), in: strip)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = start.withOffset(CGVector(dx: 0, dy: -76))
            // Keep this a positional drag, not a 250 pt/s flick that can coast
            // beyond the sampled title region on a loaded CI simulator.
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: XCUIGestureVelocity(rawValue: 45), thenHoldForDuration: 0.8)
            let displacement = initialY - anchor.frame.minY
            XCTAssertGreaterThan(displacement, 54, "Gesture must cross the previous removal boundary")
            XCTAssertLessThan(displacement, 80, "Heading must still be physically on screen")
            let shot = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = tab.lowercased() + "-crossing-status-bar"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertGreaterThan(meanLuminance(shot, in: strip), before + 2,
                                 "Outgoing heading vanished while still inside the screen")
        }
    }

    @MainActor private func meanLuminance(_ screenshot: XCUIScreenshot, in rect: CGRect) -> Double {
        let source = screenshot.image
        guard let image = source.cgImage else { XCTFail("Missing pixels"); return 0 }
        let scale = CGFloat(image.width) / source.size.width
        guard let crop = image.cropping(to: rect.applying(CGAffineTransform(scaleX: scale, y: scale)).integral),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                                      bitsPerComponent: 8, bytesPerRow: crop.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = context.data else { XCTFail("Missing title crop"); return 0 }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        return (0..<(crop.width * crop.height)).reduce(0.0) { $0 + Double(pixels[$1]) } / Double(crop.width * crop.height)
    }

}
