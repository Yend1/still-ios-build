import XCTest

@MainActor final class NotebookRainUITests: XCTestCase {
    func testRainStaysOnAfterDismissingSettingsAndTurningAPage() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        showRain(in: app)
        let toggle = app.switches["notebook-rain-now"]
        waitForHittable(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        tapButton("Done", in: app)

        showTools(in: app)
        tapButton("Next page", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "label == %@ AND value == %@", "Page overview", "Page 2 of 2"
        )).firstMatch.waitForExistence(timeout: 5))

        showRain(in: app)
        waitForHittable(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        tapButton("Done", in: app)
    }

    private func showRain(in app: XCUIApplication) {
        tapButton("editor-more", in: app)
        tapButton("Rain", in: app)
    }
}
