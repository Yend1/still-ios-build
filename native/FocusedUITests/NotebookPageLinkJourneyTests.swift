import XCTest

@MainActor final class NotebookPageLinkJourneyTests: XCTestCase {
    func testNativeFountainLinesAcrossPage() throws {
        let app = launchNotebookApp(extraArguments: ["--focused-edge-ink"])
        assertPage("Page 1 of 2", in: app)
        let width = app.frame.width
        let positions: [CGFloat] = [5, 18, width / 4, width / 2, width * 0.75, width - 18, width - 5]
        for x in positions {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: x / width, dy: 0.36))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: x / width, dy: 0.58))
            top.press(forDuration: 0.12, thenDragTo: end)
        }
        let shot = app.screenshot()
        let proof = XCTAttachment(screenshot: shot)
        proof.name = "Fountain edge alignment"
        proof.lifetime = .keepAlways
        add(proof)
        let image = try XCTUnwrap(shot.image.cgImage)
        let w = image.width, h = image.height
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let scale = CGFloat(w) / width
        for x in positions {
            var sum: CGFloat = 0, count = 0
            for row in (h * 43 / 100)..<(h * 51 / 100) {
                for col in max(0, Int((x - 6) * scale))..<min(w, Int((x + 6) * scale)) {
                    let i = (row * w + col) * 4
                    if Int(data[i + 2]) > Int(data[i]) + 55 {
                        sum += (CGFloat(col) + 0.5) / scale
                        count += 1
                    }
                }
            }
            XCTAssertGreaterThan(count, 0, "No line near \(x)")
            let actual = sum / CGFloat(max(1, count))
            print("Fountain target \(x), ink \(actual)")
            XCTAssertEqual(actual, x, accuracy: 1.0)
        }
    }

    func testWriteAfterConsecutiveFingerCurlsWithoutArrows() {
        continueAfterFailure = false
        let app = launchNotebookApp(extraArguments: ["--focused-curl-ink"])
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.58))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.58))
        let result = app.descendants(matching: .any)["curl-ink-result"].firstMatch
        func write(_ page: Int, _ total: Int, _ expected: String) {
            assertPage("Page \(page) of \(total)", in: app)
            let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.55))
            point.tap()
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: result)
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 6), .completed,
                           "Page \(page) received \(String(describing: result.value)), expected \(expected)")
        }
        write(1, 2, "1,0")
        right.press(forDuration: 0.10, thenDragTo: left)
        write(2, 2, "1,1")
        right.press(forDuration: 0.10, thenDragTo: left)
        write(3, 3, "1,1,1")
        right.press(forDuration: 0.10, thenDragTo: left)
        write(4, 4, "1,1,1,1")
        left.press(forDuration: 0.10, thenDragTo: right)
        write(3, 4, "1,1,2,1")
    }

    func testEdgeCurlTurnsAnExistingPageAndAddsANewSheet() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        assertPage("Page 1 of 2", in: app)
        // Still reserves the outer 28 points for page turning.
        let first = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.58))
        let last = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.58))
        first.press(forDuration: 0.10, thenDragTo: last)
        assertPage("Page 2 of 2", in: app)
        first.press(forDuration: 0.10, thenDragTo: last)
        assertPage("Page 3 of 3", in: app)
        last.press(forDuration: 0.10, thenDragTo: first)
        assertPage("Page 2 of 3", in: app)
    }

    func testPlacedLinkOpensTargetPageAndBackReturnsToExactSourcePage() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        let destination = "Project notes"
        assertPage("Page 1 of 2", in: app)
        tapButton("Next page", in: app)
        assertPage("Page 2 of 2", in: app)

        tapButton("editor-more", in: app)
        tapButton("Page links", in: app)
        tapButton(destination, in: app)
        tapButton("Page 3", in: app)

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
