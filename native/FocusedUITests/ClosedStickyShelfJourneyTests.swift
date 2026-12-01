import UIKit
import XCTest

@MainActor final class ClosedStickyShelfJourneyTests: XCTestCase {
    func testSwipeArchivesTheWritingNoteAndTappingItsThumbnailReopensIt() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        let noteID = UUID()
        app.launchArguments = ["--focused-closed-sticky-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = noteID.uuidString
        app.launch()

        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let archived = app.buttons["closed-recent-\(noteID.uuidString)"]
        let thumbnails = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-"))
        XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(shelf.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(thumbnails.firstMatch.waitForExistence(timeout: 5))
        capture(XCUIScreen.main.screenshot(), named: "Closed sticky notes - initial portrait simulator", frame: app.frame)
        XCTAssertFalse(archived.exists)
        XCTAssertEqual(card.value as? String, "Groceries")
        assertPortrait(app, in: app.frame)

        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.53))
        let end = card.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.53))
        start.press(forDuration: 0.06, thenDragTo: end)
        waitForHittable(archived, in: app)
        XCTAssertNotEqual(card.value as? String, "Groceries")
        archived.tap()
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            card.exists && card.value as? String == "Groceries" && !archived.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 10), .completed, app.debugDescription)
        assertPortrait(app, in: app.frame)
        let fullPortrait = XCUIScreen.main.screenshot()
        let portraitRatio = fullPortrait.image.size.width / fullPortrait.image.size.height
        capture(fullPortrait, named: "Closed sticky notes", frame: app.frame)
        if abs(portraitRatio - 900.0 / 1280.0) > 0.008 {
            let viewport = launchCoverFormat("portrait", in: app)
            assertPortrait(app, in: viewport.frame)
            capture(viewport.screenshot(), named: "Closed sticky notes - portrait cover 900x1280 aspect", frame: viewport.frame)
        }

        // Measure the Duo simulator's response to a device rotation independently of the cover fixtures.
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "STILL_FOCUSED_COVER_FORMAT")
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height && card.exists && shelf.exists && card.frame.midX < shelf.frame.minX
        }, object: nil)
        let nativeLandscape = XCTWaiter.wait(for: [rotated], timeout: 8) == .completed
        let fullAfterRotation = XCUIScreen.main.screenshot()
        capture(fullAfterRotation, named: nativeLandscape ? "Closed sticky notes - landscape simulator" : "Duo simulator after landscape request", frame: app.frame)
        if nativeLandscape { assertLandscape(app, in: app.frame) }
        let landscapeRatio = fullAfterRotation.image.size.width / fullAfterRotation.image.size.height
        if !nativeLandscape || abs(landscapeRatio - 1280.0 / 900.0) > 0.008 {
            let viewport = launchCoverFormat("landscape", in: app)
            assertLandscape(app, in: viewport.frame)
            capture(viewport.screenshot(), named: "Closed sticky notes - landscape cover 1280x900 aspect", frame: viewport.frame)
        }

        let other = thumbnails.firstMatch
        waitForHittable(other, in: app)
        let expectedTitle = other.label
        other.tap()
        let reopened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in card.value as? String == expectedTitle }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reopened], timeout: 10), .completed, app.debugDescription)
    }

    private func launchCoverFormat(_ format: String, in app: XCUIApplication) -> XCUIElement {
        app.terminate()
        app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = format
        app.launch()
        let viewport = app.descendants(matching: .any)["focused-closed-viewport"].firstMatch
        XCTAssertTrue(viewport.waitForExistence(timeout: 12), app.debugDescription)
        let expected: CGFloat = format == "portrait" ? 900.0 / 1280.0 : 1280.0 / 900.0
        XCTAssertEqual(viewport.frame.width / viewport.frame.height, expected, accuracy: 0.008)
        return viewport
    }

    private func assertPortrait(_ app: XCUIApplication, in bounds: CGRect) {
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-"))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let recentBounds = shelf.frame.insetBy(dx: -2, dy: -2)
            return card.exists && shelf.exists && visible.count >= 3 && bounds.insetBy(dx: -2, dy: -2).contains(card.frame) &&
                bounds.insetBy(dx: -2, dy: -2).contains(shelf.frame) && card.frame.height > 2 * shelf.frame.height &&
                card.frame.maxY <= shelf.frame.minY + 2 && (0..<3).allSatisfy { index in
                    let item = visible.element(boundBy: index)
                    return item.isHittable && recentBounds.contains(item.frame)
                }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, app.debugDescription)
    }

    private func assertLandscape(_ app: XCUIApplication, in bounds: CGRect) {
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let thumbnail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-")).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let edges = bounds.insetBy(dx: -2, dy: -2)
            return bounds.width > bounds.height && card.exists && shelf.exists && thumbnail.isHittable &&
                edges.contains(card.frame) && edges.contains(shelf.frame) && edges.contains(thumbnail.frame) &&
                card.frame.maxX <= shelf.frame.minX + 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, app.debugDescription)
    }

    private func capture(_ screenshot: XCUIScreenshot, named name: String, frame: CGRect) {
        let image = screenshot.image
        let pixels = "\(Int((image.size.width * image.scale).rounded()))x\(Int((image.size.height * image.scale).rounded()))"
        print("\(name): \(pixels) pixels, frame in points \(frame)")
        let info = XCTAttachment(string: "\(name)\n\(pixels) pixels\nFrame in points \(frame)\n")
        info.name = "\(name) - \(pixels) pixels"
        info.lifetime = .keepAlways
        add(info)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
