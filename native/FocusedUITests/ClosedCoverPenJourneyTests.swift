import XCTest

@MainActor final class ClosedCoverPenJourneyTests: XCTestCase {
    func testCoverWidthCanBeChangedInBothOrientationsAndSurvivesRelaunch() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--focused-closed-sticky-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = "portrait"
        app.launch()

        let width = app.buttons["cover-pen-thickness"]
        let reveal = app.buttons["Show tools"]
        func openTools() {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (reveal.exists && reveal.isHittable) || (width.exists && width.isHittable)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
            if reveal.exists && reveal.isHittable { reveal.tap() }
            XCTAssertTrue(width.waitForExistence(timeout: 6))
            XCTAssertTrue(width.isHittable)
        }
        func choose(_ title: String) {
            width.tap()
            let identified = app.buttons["cover-width-" + title.lowercased()]
            let choice = identified.waitForExistence(timeout: 2) ? identified : app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6))
            choice.tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                width.value as? String == title
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed, app.debugDescription)
        }

        openTools()
        XCTAssertEqual(width.value as? String, "Thick")
        choose("Thin")
        let rotate = app.buttons["focused-rotate-cover"]
        XCTAssertTrue(rotate.isHittable)
        rotate.tap()
        openTools()
        XCTAssertEqual(width.value as? String, "Thin")
        choose("Medium")
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = "landscape"
        app.launch()
        openTools()
        XCTAssertEqual(width.value as? String, "Medium")
    }
}
