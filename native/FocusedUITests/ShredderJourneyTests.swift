import XCTest

@MainActor final class ShredderJourneyTests: XCTestCase {
    func testMarkAWholeNotebookAndUnmarkWithoutChangingItsPages() {
        let app = launchLibrary()
        let notebook = app.buttons["Open Index"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 12))
        notebook.press(forDuration: 0.8)
        choose("shred-mark-notebook", "Mark notebook for shredding", in: app)
        let second = app.buttons["Open Project notes"]
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        second.press(forDuration: 0.8)
        choose("shred-mark-notebook", "Mark notebook for shredding", in: app)
        tapButton("library-shredder", in: app)
        let stack = element("shredder-stack", in: app)
        XCTAssertTrue(stack.waitForExistence(timeout: 12))
        XCTAssertTrue(stack.label.contains("Index"), stack.label)
        XCTAssertEqual(stack.value as? String, "2 marked, 100% of top page remaining")
        capture("Two marked notebook groups with Index on top")
        tapButton("Next marked item", in: app)
        XCTAssertTrue(stack.label.contains("Project notes"), stack.label)
        XCTAssertEqual(stack.value as? String, "3 marked, 100% of top page remaining")
        capture("Fanned notebook pages with Project notes on top")
        tapButton("shredder-slot", in: app)
        XCTAssertTrue(element("shredder-paper", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Index"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(element("shredder-status", in: app).value as? String, "0%")
        capture("Project notebook at the slot revealing Index on the table")
        tapButton("shredder-bin", in: app)
        XCTAssertEqual(element("shredder-bin-count", in: app).value as? String, "0")
        tapButton("shredder-bin-close", in: app)
        tapButton("shredder-close", in: app)
        notebook.press(forDuration: 0.8)
        choose("shred-mark-notebook", "Unmark notebook for shredding", in: app)
        second.press(forDuration: 0.8)
        choose("shred-mark-notebook", "Unmark notebook for shredding", in: app)
        tapButton("library-shredder", in: app)
        XCTAssertTrue(app.staticTexts["No marked paper"].waitForExistence(timeout: 8))
        XCTAssertFalse(stack.exists)
    }

    func testFileOnePageStopPullAndReopenItsRemnantAndScraps() throws {
        let app = launchLibrary()
        tapButton("Open Index", in: app)
        showTools(in: app)
        openPageMenu(in: app)
        choose("shred-mark-page", "Mark page for shredding", in: app)
        openPageMenu(in: app)
        choose("editor-open-shredder", "Open shredder", in: app)
        let stack = element("shredder-stack", in: app)
        let slot = element("shredder-slot", in: app)
        let motor = element("shredder-motor", in: app)
        let paper = element("shredder-paper", in: app)
        let status = element("shredder-status", in: app)
        XCTAssertTrue(stack.waitForExistence(timeout: 12))
        XCTAssertEqual(stack.value as? String, "1 marked, 100% of top page remaining")
        XCTAssertEqual(motor.value as? String, "Off")
        capture("Clear case and marked page stack")

        let origin = app.coordinate(withNormalizedOffset: .zero)
        func center(_ item: XCUIElement) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: item.frame.midX - app.frame.minX, dy: item.frame.midY - app.frame.minY))
        }
        let mouth = center(slot)
        center(stack).press(forDuration: 0.12, thenDragTo: mouth, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(paper.waitForExistence(timeout: 8))
        XCTAssertEqual(status.value as? String, "0%")
        capture("Paper in shredder slot")
        let power = center(motor)
        power.tap()
        Thread.sleep(forTimeInterval: 0.75)
        power.tap()
        XCTAssertEqual(motor.value as? String, "Off")
        XCTAssertEqual(status.label, "Paused")
        let percent = try XCTUnwrap(Int((status.value as? String ?? "").replacingOccurrences(of: "%", with: "")))
        XCTAssertGreaterThan(percent, 0)
        XCTAssertLessThan(percent, 100)
        capture("Partially shredded page with motor stopped")
        let grip = center(paper)
        grip.press(forDuration: 0.12, thenDragTo: grip.withOffset(CGVector(dx: -50, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(stack.waitForExistence(timeout: 8))
        XCTAssertFalse(paper.exists)
        let remainder = try XCTUnwrap(stack.value as? String)
        XCTAssertTrue(remainder.hasPrefix("1 marked, "))
        XCTAssertNotEqual(remainder, "1 marked, 100% of top page remaining")
        tapButton("shredder-bin", in: app)
        let count = element("shredder-bin-count", in: app)
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertEqual(count.value as? String, "1")
        capture("Open shredder drawer with paper strips")
        tapButton("shredder-bin-close", in: app)
        tapButton("shredder-close", in: app)
        openPageMenu(in: app)
        choose("editor-open-shredder", "Open shredder", in: app)
        XCTAssertTrue(stack.waitForExistence(timeout: 8))
        XCTAssertEqual(stack.value as? String, remainder)
        XCTAssertEqual(motor.value as? String, "Off")
        tapButton("shredder-bin", in: app)
        XCTAssertEqual(count.value as? String, "1")
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launchLibrary() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--focused-shredder-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launch()
        return app
    }

    private func openPageMenu(in app: XCUIApplication) {
        tapButton("editor-more", in: app)
        choose("editor-shredder-menu", "Shredder", in: app)
    }

    private func choose(_ id: String, _ label: String, in app: XCUIApplication) {
        let labeled = app.buttons[label].firstMatch
        let item = labeled.waitForExistence(timeout: 2) ? labeled : app.buttons[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
    }
}
