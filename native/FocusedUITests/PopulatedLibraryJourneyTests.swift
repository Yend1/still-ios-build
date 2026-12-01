import XCTest

@MainActor final class PopulatedLibraryJourneyTests: XCTestCase {
    func testMarkOpenReturnAndReopenInALibraryOf128Notebooks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--focused-shredder-tests", "--populated-notebook-library", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-still.librarySort", "Last modified", "-still.libraryLayout", "Large grid"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launch()
        let book = app.buttons["Open Bench notebook 001"]
        let count = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "128")).firstMatch
        waitForHittable(book, in: app)
        XCTAssertTrue(count.exists)

        func record(_ title: String, _ action: () -> Void) {
            XCTContext.runActivity(named: title) { activity in
                let start = ProcessInfo.processInfo.systemUptime
                action()
                let duration = ProcessInfo.processInfo.systemUptime - start
                let timing = String(format: "128 notebooks, 768 pages | %@ | %.3f s", title, duration)
                print("LIBRARY_JOURNEY " + timing)
                let attachment = XCTAttachment(string: timing)
                attachment.name = title
                attachment.lifetime = .keepAlways
                activity.add(attachment)
            }
        }

        let mark = app.buttons["shred-mark-notebook"]
        record("Open notebook context menu") {
            book.press(forDuration: 0.8)
            XCTAssertTrue(mark.waitForExistence(timeout: 8))
            XCTAssertEqual(mark.label, "Mark notebook for shredding")
        }
        record("Mark notebook and return to library") {
            mark.tap()
            XCTAssertTrue(mark.waitForNonExistence(timeout: 8))
            waitForHittable(book, in: app)
        }
        for visit in ["Open notebook", "Reopen notebook"] {
            record(visit) {
                book.tap()
                let canvas = app.descendants(matching: .any)["fineliner-canvas"].firstMatch
                XCTAssertTrue(canvas.waitForExistence(timeout: 12))
                XCTAssertGreaterThan(canvas.frame.width, 100)
                XCTAssertEqual(canvas.value as? String, "1 fineliner strokes")
            }
            showTools(in: app)
            record("Back to notebooks after " + visit.lowercased()) {
                tapButton("Back to notebooks", in: app)
                waitForHittable(book, in: app)
                XCTAssertTrue(count.exists)
            }
        }
        book.press(forDuration: 0.8)
        XCTAssertTrue(mark.waitForExistence(timeout: 8))
        XCTAssertEqual(mark.label, "Unmark notebook for shredding")
    }
}
