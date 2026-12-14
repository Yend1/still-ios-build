import XCTest

@MainActor extension XCTestCase {
    func launchNotebookApp(extraArguments: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--focused-notebook-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments += extraArguments
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launch()
        addTeardownBlock { [weak self] in
            await MainActor.run {
                guard let self, (self.testRun?.failureCount ?? 0) > 0 else { return }
                print("Focused notebook UI hierarchy:\n\(app.debugDescription)")
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "Focused notebook failure"
                attachment.lifetime = .keepAlways
                self.add(attachment)
            }
        }
        showTools(in: app)
        return app
    }

    func showTools(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let toolbar = app.buttons["editor-more"], show = app.buttons["Show tools"]
        let editor = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            toolbar.isHittable || show.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [editor], timeout: 15), .completed,
                       "Editor controls are offscreen.\n\(app.debugDescription)", file: file, line: line)
        if !toolbar.isHittable { tapButton("Show tools", in: app, file: file, line: line) }
        waitForHittable(toolbar, in: app, file: file, line: line)
    }

    func tapButton(_ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier]
        waitForHittable(button, in: app, file: file, line: line)
        button.tap()
    }

    func waitForHittable(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isEnabled && element.isHittable && app.frame.intersects(element.frame)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed,
                       "Control is not hittable.\n\(app.debugDescription)", file: file, line: line)
    }
}
