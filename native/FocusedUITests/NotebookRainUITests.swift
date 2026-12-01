import XCTest

@MainActor final class NotebookRainUITests: XCTestCase {
    func testRainStaysOnAfterDismissingSettingsAndTurningAPage() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        showRain(in: app)
        let toggle = app.switches["notebook-rain-now"]
        waitForHittable(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
        setSwitch(toggle, to: "1", in: app)
        tapButton("Done", in: app)

        showTools(in: app)
        tapButton("Next page", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "label == %@ AND value == %@", "Page overview", "Page 2 of 2"
        )).firstMatch.waitForExistence(timeout: 5))

        showRain(in: app)
        waitForHittable(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        setSwitch(toggle, to: "0", in: app)
        tapButton("Done", in: app)
    }

    private func showRain(in app: XCUIApplication) {
        tapButton("editor-more", in: app)
        tapButton("Rain", in: app)
    }

    private func setSwitch(_ toggle: XCUIElement, to target: String, in app: XCUIApplication) {
        // SwiftUI exposes the whole labeled form row as one switch. Touch the
        // visible switch thumb, including when the accessible frame spans the row.
        let compactSwitch = toggle.frame.width < 80
        toggle.coordinate(withNormalizedOffset: CGVector(dx: compactSwitch ? 0.5 : 0.91, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", target), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, app.debugDescription)
    }
}
