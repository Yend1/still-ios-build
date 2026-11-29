import XCTest

@MainActor final class NotebookPageLinkJourneyTests: XCTestCase {
    func testPlacedLinkOpensTargetPageAndBackReturnsToExactSourcePage() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        let token = String(UUID().uuidString.prefix(8))
        let destination = "Project notes " + token
        createNotebook(destination, in: app)
        for number in 2...3 {
            tapButton("editor-more", in: app)
            tapButton("Add page", in: app)
            assertPage("Page \(number) of \(number)", in: app)
        }
        tapButton("Previous page", in: app)
        assertPage("Page 2 of 3", in: app)
        tapButton("Back to notebooks", in: app)
        createNotebook("Index " + token, in: app)
        tapButton("Next page", in: app)
        assertPage("Page 2 of 2", in: app)

        app.buttons["editor-more"].tap()
        let pageLinks = app.buttons["editor-page-links"]
        XCTAssertTrue(pageLinks.waitForExistence(timeout: 5))
        pageLinks.tap()
        let targetNotebook = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "link-notebook-", destination
        )).firstMatch
        XCTAssertTrue(targetNotebook.waitForExistence(timeout: 5))
        targetNotebook.tap()
        let targetPage = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "link-page-", "Page 3"
        )).firstMatch
        XCTAssertTrue(targetPage.waitForExistence(timeout: 5))
        targetPage.tap()

        let placement = app.descendants(matching: .any)["page-link-placement"]
        XCTAssertTrue(placement.waitForExistence(timeout: 5))
        placement.tap()
        let marker = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "page-link-", "Open " + destination + " · p. 3"
        )).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        let markerID = marker.identifier
        marker.tap()

        let back = app.buttons["linked-page-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        showTools(in: app)
        assertPage("Page 3 of 3", in: app)
        XCTAssertFalse(app.buttons[markerID].exists)
        back.tap()

        XCTAssertTrue(app.buttons[markerID].waitForExistence(timeout: 5))
        showTools(in: app)
        assertPage("Page 2 of 2", in: app)
        XCTAssertFalse(back.exists)
    }

    private func assertPage(_ value: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let page = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", "Page overview", value)).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5), "Expected \(value)", file: file, line: line)
    }
}
