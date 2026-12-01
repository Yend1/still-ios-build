import XCTest

@MainActor final class NotebookLaunchJourneyTests: XCTestCase {
    func testClosedColdLaunchOpensHandwritingDirectlyAndCanReturnToLibrary() {
        let app = launch(posture: "closed")
        let root = app.descendants(matching: .any)["launch-closed-cover"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 15), app.debugDescription)
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        XCTAssertEqual(card.value as? String, "Groceries")
        XCTAssertFalse(app.buttons["New notebook"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Cold launch directly into closed sticky note"
        attachment.lifetime = .keepAlways
        add(attachment)
        if !app.buttons["Back to notebooks"].isHittable { tapButton("Show tools", in: app) }
        tapButton("Back to notebooks", in: app)
        let newNotebook = app.buttons["New notebook"]
        waitForHittable(newNotebook, in: app)
        newNotebook.tap()
        XCTAssertTrue(app.navigationBars["New notebook"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card.exists, "Returning to the library while closed triggered the same fold again")
    }

    func testOpenColdLaunchShowsLibrary() { assertLibrary(posture: "flat") }
    func testUnavailableHingeDoesNotBlockLibrary() { assertLibrary(posture: "unavailable") }

    private func assertLibrary(posture: String) {
        let app = launch(posture: posture)
        waitForHittable(app.buttons["New notebook"], in: app)
        XCTAssertFalse(app.descendants(matching: .any)["launch-closed-cover"].firstMatch.exists)
    }

    private func launch(posture: String) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--focused-notebook-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launchEnvironment["STILL_FOCUSED_LAUNCH_POSTURE"] = posture
        app.launch()
        return app
    }
}
