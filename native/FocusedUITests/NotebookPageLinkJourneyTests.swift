import XCTest

@MainActor final class NotebookPageLinkJourneyTests: XCTestCase {
    func testPlacedLinkOpensTargetPageAndBackReturnsToExactSourcePage() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        let destination = "Project notes"
        assertPage("Page 1 of 2", in: app)
        tapButton("Next page", in: app)
        assertPage("Page 2 of 2", in: app)

        tapButton("editor-more", in: app)
        tapButton("editor-page-links", in: app)
        let targetNotebook = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "link-notebook-", destination
        )).firstMatch
        waitForHittable(targetNotebook, in: app)
        targetNotebook.tap()
        let targetPage = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "link-page-", "Page 3"
        )).firstMatch
        waitForHittable(targetPage, in: app)
        targetPage.tap()

        let placement = app.descendants(matching: .any)["page-link-placement"]
        waitForHittable(placement, in: app)
        placement.tap()
        let marker = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "page-link-", "Open " + destination + " · p. 3"
        )).firstMatch
        waitForHittable(marker, in: app)
        let markerID = marker.identifier
        marker.tap()

        let back = app.buttons["linked-page-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        showTools(in: app)
        assertPage("Page 3 of 3", in: app)
        XCTAssertFalse(app.buttons[markerID].exists)
        tapButton("linked-page-back", in: app)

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
