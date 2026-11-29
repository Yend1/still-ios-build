import XCTest

@MainActor extension XCTestCase {
    func launchNotebookApp() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    func createNotebook(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        tapButton("New notebook", in: app, file: file, line: line)
        let field = app.textFields["notebook-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), file: file, line: line)
        field.tap()
        field.typeText(title)
        tapButton("Create", in: app, file: file, line: line)
        showTools(in: app, file: file, line: line)
    }

    func showTools(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let toolbar = app.buttons["editor-more"], show = app.buttons["Show tools"]
        let editor = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            toolbar.exists || show.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [editor], timeout: 10), .completed, file: file, line: line)
        if !toolbar.exists { show.tap() }
        XCTAssertTrue(toolbar.waitForExistence(timeout: 5), file: file, line: line)
    }

    func tapButton(_ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Missing button \(identifier)", file: file, line: line)
        button.tap()
    }
}
