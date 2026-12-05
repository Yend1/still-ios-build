import UIKit
import XCTest

@MainActor final class ClosedStickyShelfJourneyTests: XCTestCase {
    func testToolsCanBeDraggedOffThePaperAndOpenedOnTheShelf() throws {
        for format in ["portrait", "landscape"] {
            let app = XCUIApplication()
            app.launchArguments = ["--focused-closed-sticky-tests", "-AppleLanguages", "(en)"]
            app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
            app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = format
            app.launch()
            let tools = app.buttons["Show tools"]
            let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
            XCTAssertTrue(tools.waitForExistence(timeout: 15))
            XCTAssertTrue(shelf.waitForExistence(timeout: 10))
            let target = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46))
            tools.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.25, thenDragTo: target)
            let frame = tools.frame
            XCTAssertTrue(shelf.frame.contains(CGPoint(x: frame.midX, y: frame.midY)), "\(format): \(frame) vs \(shelf.frame)")
            tools.tap()
            XCTAssertTrue(app.buttons["editor-pens"].waitForExistence(timeout: 8))
            app.terminate()
        }
    }

    func testPullingDownFilesTheWritingNoteAndTappingItsThumbnailReopensIt() throws {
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

        selectFountainPen(app)
        dragWritingCard(app, card: card, motion: .tear)
        waitForHittable(archived, in: app)
        XCTAssertNotEqual(card.value as? String, "Groceries")
        verifyFountainPen(app)
        archived.tap()
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            card.exists && card.value as? String == "Groceries" && !archived.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 10), .completed, app.debugDescription)
        verifyFountainPen(app)
        assertPortrait(app, in: app.frame)
        let fullPortrait = XCUIScreen.main.screenshot()
        let portraitRatio = fullPortrait.image.size.width / fullPortrait.image.size.height
        capture(fullPortrait, named: "Closed sticky notes", frame: app.frame)
        var cover = app.frame
        if abs(portraitRatio - 900.0 / 1280.0) > 0.008 {
            cover = try launchCoverFormat("portrait", in: app)
            captureCover(format: "portrait", viewport: cover, screen: app.frame)
            assertPortrait(app, in: cover)
        }
    }

    func testRecordPortraitNoteChange() throws { try recordCover("portrait") }
    func testRecordLandscapeNoteChange() throws { try recordCover("landscape") }

    private func recordCover(_ format: String) throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchArguments = ["--focused-closed-sticky-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = id
        app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = format
        app.launch()
        let cover = try measureCoverFormat(format, in: app)
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        XCTAssertEqual(card.value as? String, "Groceries")
        // Keep the cover and motion evidence independent of pen palette and rotation tests.
        captureCover(format: format, viewport: cover, screen: app.frame)
        try recordNoteSwitch(app: app, card: card, archived: app.buttons["closed-recent-\(id)"], cover: cover)
    }

    private enum CoverMotion { case tear, shortPull, sideways }

    private func dragWritingCard(_ app: XCUIApplication, card: XCUIElement, motion: CoverMotion) {
        let canvas = card.descendants(matching: .any)["pencilkit-canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        // The paper peels with the finger. Use coordinates anchored to the stationary window,
        // not an XCUICoordinate that is re-resolved against the moving card each animation frame.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let area = canvas.frame.intersection(card.frame).intersection(app.frame)
        let x = area.minX + area.width * 0.57
        let y = area.minY + area.height * 0.57
        let from = origin.withOffset(CGVector(dx: x - app.frame.minX, dy: y - app.frame.minY))
        let distance: CGVector
        switch motion {
        case .tear: distance = CGVector(dx: 0, dy: min(area.height * 0.46, app.frame.maxY - y - 8))
        case .shortPull: distance = CGVector(dx: 0, dy: 12)
        case .sideways: distance = CGVector(dx: -area.width * 0.49, dy: 0)
        }
        let to = from.withOffset(distance)
        from.press(forDuration: 0.12, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.24)
        let trace = app.descendants(matching: .any)["focused-cover-input-trace"].firstMatch
        let input = trace.exists ? (trace.value as? String ?? "(empty)") : "(no input trace)"
        attachText("From \(from.screenPoint) to \(to.screenPoint)\nCanvas \(area)\n\(input)", name: "Cover \(motion) input")
    }

    private func recordNoteSwitch(app: XCUIApplication, card: XCUIElement, archived: XCUIElement, cover: CGRect) throws {
        let orientation = cover.width > cover.height ? "landscape" : "portrait"
        let screen = app.frame
        func normalized(_ rect: CGRect, in bounds: CGRect) -> [Double] {
            [(rect.minX - bounds.minX) / bounds.width, (rect.minY - bounds.minY) / bounds.height,
             rect.width / bounds.width, rect.height / bounds.height].map { Double($0) }
        }
        let crop = normalized(cover, in: screen)
        let pixels = try XCTUnwrap(ClosedNotePixels(image: XCUIScreen.main.screenshot().image, screen: screen))
        let paper = normalized(try XCTUnwrap(pixels.writingPaper(in: card.frame.intersection(cover))), in: cover)
        for motion in [CoverMotion.shortPull, .sideways] {
            dragWritingCard(app, card: card, motion: motion)
            // A completed file changes both the active note and the contents of Recent.
            Thread.sleep(forTimeInterval: 0.45)
            XCTAssertEqual(card.value as? String, "Groceries", "\(motion) changed the writing note")
            XCTAssertFalse(archived.exists, "\(motion) filed the note")
        }
        Thread.sleep(forTimeInterval: 0.65)
        let swipe = Date().timeIntervalSince1970
        dragWritingCard(app, card: card, motion: .tear)
        XCTAssertTrue(archived.waitForExistence(timeout: 8))
        XCTAssertNotEqual(card.value as? String, "Groceries")
        Thread.sleep(forTimeInterval: 0.75)
        let tap = Date().timeIntervalSince1970
        archived.tap()
        let reopened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in card.value as? String == "Groceries" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reopened], timeout: 8), .completed)
        XCTAssertFalse(archived.exists)
        Thread.sleep(forTimeInterval: 0.7)
        let data = try JSONEncoder().encode(["crop": crop, "paper": paper, "events": [swipe, tap, Date().timeIntervalSince1970]])
        let timing = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        timing.name = "Sticky motion timing \(orientation)"
        timing.lifetime = .keepAlways
        add(timing)
    }

    func testLandscapeCoverFitsAndARecentNoteCanReopen() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--focused-closed-sticky-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launch()
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let thumbnails = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-"))
        selectFountainPen(app)
        // Measure the Duo simulator's response to rotation independently of the cover fixture.
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height && card.exists && shelf.exists && card.frame.midX < shelf.frame.minX
        }, object: nil)
        let nativeLandscape = XCTWaiter.wait(for: [rotated], timeout: 8) == .completed
        let fullAfterRotation = XCUIScreen.main.screenshot()
        capture(fullAfterRotation, named: nativeLandscape ? "Closed sticky notes - landscape simulator" : "Duo simulator after landscape request", frame: app.frame)
        if nativeLandscape {
            assertLandscape(app, in: app.frame)
            verifyFountainPen(app)
            XCTAssertEqual(card.value as? String, "Groceries")
        }
        let landscapeRatio = fullAfterRotation.image.size.width / fullAfterRotation.image.size.height
        var cover = app.frame
        if !nativeLandscape || abs(landscapeRatio - 1280.0 / 900.0) > 0.008 {
            _ = try launchCoverFormat("portrait", in: app)
            selectFountainPen(app)
            let rotate = app.buttons["focused-rotate-cover"]
            waitForHittable(rotate, in: app)
            rotate.tap()
            cover = try measureCoverFormat("landscape", in: app)
            XCTAssertEqual(card.value as? String, "Groceries")
            captureCover(format: "landscape", viewport: cover, screen: app.frame)
            assertLandscape(app, in: cover)
            verifyFountainPen(app)
        }

        let other = thumbnails.firstMatch
        waitForHittable(other, in: app)
        let expectedTitle = other.label
        other.tap()
        let reopened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in card.value as? String == expectedTitle }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reopened], timeout: 10), .completed, app.debugDescription)
    }

    private func revealPen(_ app: XCUIApplication) -> XCUIElement {
        let show = app.buttons["Show tools"]
        if show.waitForExistence(timeout: 2), show.isHittable { show.tap() }
        let pen = app.buttons["editor-pens"].firstMatch
        XCTAssertTrue(pen.waitForExistence(timeout: 12))
        return pen
    }

    private func selectFountainPen(_ app: XCUIApplication) {
        let pen = revealPen(app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let point = origin.withOffset(CGVector(dx: pen.frame.midX - app.frame.minX, dy: pen.frame.midY - app.frame.minY))
        if !pen.isSelected { point.tap() }
        point.tap()
        tapButton("quick-pen-fountain", in: app)
        tapButton("pen-palette-done", in: app)
        XCTAssertEqual(pen.value as? String, "Fountain pen")
        tapButton("Hide tools", in: app)
    }

    private func verifyFountainPen(_ app: XCUIApplication) {
        let pen = revealPen(app)
        XCTAssertTrue(pen.isSelected)
        XCTAssertEqual(pen.value as? String, "Fountain pen")
        XCTAssertEqual(app.buttons["cover-pen-thickness"].value as? String, "Thick")
        tapButton("Hide tools", in: app)
    }

    private func launchCoverFormat(_ format: String, in app: XCUIApplication) throws -> CGRect {
        app.terminate()
        app.launchEnvironment["STILL_FOCUSED_COVER_FORMAT"] = format
        app.launch()
        return try measureCoverFormat(format, in: app)
    }

    private func measureCoverFormat(_ format: String, in app: XCUIApplication) throws -> CGRect {
        let viewport = app.descendants(matching: .any)["focused-closed-viewport"].firstMatch
        XCTAssertTrue(viewport.waitForExistence(timeout: 12), app.debugDescription)
        let expected: CGFloat = format == "portrait" ? 900.0 / 1280.0 : 1280.0 / 900.0
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = viewport.value as? String else { return false }
            let parts = value.split(separator: ",").compactMap { Double(String($0)) }
            return parts.count == 4 && parts[3] > 0 && abs(CGFloat(parts[2] / parts[3]) - expected) < 0.001
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed, app.debugDescription)
        let raw = try XCTUnwrap(viewport.value as? String)
        let numbers = raw.split(separator: ",").compactMap { Double(String($0)) }.map { CGFloat($0) }
        XCTAssertEqual(numbers.count, 4, raw)
        let bounds = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        attachText("Global SwiftUI bounds \(bounds)\nAX group bounds \(viewport.frame)\nFull simulator window \(app.frame)", name: "\(format) viewport measurements")
        XCTAssertEqual(bounds.width / bounds.height, expected, accuracy: 0.001)
        XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(bounds), "\(bounds) vs \(app.frame)")
        return bounds
    }

    private func captureCover(format: String, viewport: CGRect, screen: CGRect) {
        let target = format == "portrait" ? CGSize(width: 900, height: 1280) : CGSize(width: 1280, height: 900)
        let original = XCUIScreen.main.screenshot().image
        let options = UIGraphicsImageRendererFormat()
        options.scale = 1
        options.opaque = true
        let cover = UIGraphicsImageRenderer(size: target, format: options).image { context in
            let transform = context.cgContext
            transform.scaleBy(x: target.width / viewport.width, y: target.height / viewport.height)
            transform.translateBy(x: -viewport.minX, y: -viewport.minY)
            original.draw(in: screen)
        }
        let label = "Closed sticky notes - \(format) cover \(Int(target.width))x\(Int(target.height))"
        let attachment = XCTAttachment(image: cover, quality: .original)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachText(_ detail: String, name: String) {
        print("\(name)\n\(detail)")
        let attachment = XCTAttachment(string: detail)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertPortrait(_ app: XCUIApplication, in bounds: CGRect) {
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-"))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let edges = bounds.insetBy(dx: -1, dy: -1)
            return card.exists && shelf.exists && visible.count >= 3 && (0..<3).allSatisfy { index in
                    let item = visible.element(boundBy: index)
                    return item.isHittable && edges.contains(item.frame)
                }
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 20)
        let buttons = Array(visible.allElementsBoundByIndex.prefix(3))
        recordLayout(app: app, viewport: bounds, card: card, shelf: shelf, thumbnails: buttons, portrait: true)
        XCTAssertEqual(result, .completed, app.debugDescription)
    }

    private func assertLandscape(_ app: XCUIApplication, in bounds: CGRect) {
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        let shelf = app.descendants(matching: .any)["closed-sticky-recents"].firstMatch
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "closed-recent-"))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let edges = bounds.insetBy(dx: -1, dy: -1)
            return bounds.width > bounds.height && card.exists && shelf.exists && visible.count >= 3 &&
                (0..<3).allSatisfy { index in
                    let thumbnail = visible.element(boundBy: index)
                    return thumbnail.isHittable && edges.contains(thumbnail.frame)
                }
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 20)
        recordLayout(app: app, viewport: bounds, card: card, shelf: shelf,
                     thumbnails: Array(visible.allElementsBoundByIndex.prefix(3)), portrait: false)
        XCTAssertEqual(result, .completed, app.debugDescription)
    }

    private func recordLayout(app: XCUIApplication, viewport: CGRect, card: XCUIElement, shelf: XCUIElement,
                              thumbnails: [XCUIElement], portrait: Bool) {
        // Recent-note buttons become hittable before their asynchronously rendered ink arrives.
        // Assert against the same frame that actually contains the three fixture drawings.
        let screen = app.frame
        var screenshot = XCUIScreen.main.screenshot()
        let readyInk = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            screenshot = XCUIScreen.main.screenshot()
            guard let pixels = ClosedNotePixels(image: screenshot.image, screen: screen),
                  thumbnails.count == 3 else { return false }
            return thumbnails.allSatisfy { item in
                let rect = item.frame
                return pixels.inkPixels(in: rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08)) > 1
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [readyInk], timeout: 20), .completed)
        let orientation = portrait ? "Portrait" : "Landscape"
        let entries = thumbnails.filter { $0.exists }.map { ($0.label, $0.frame) }
        let left = card.frame.minX - viewport.minX, right = viewport.maxX - card.frame.maxX
        var report = "Screen \(app.frame)\nViewport \(viewport)\nWriting card \(card.frame)\nShelf \(shelf.frame)\nSide margins \(left), \(right)\n"
        let pixels = ClosedNotePixels(image: screenshot.image, screen: app.frame)
        if let paper = pixels?.writingPaper(in: card.frame.intersection(viewport)) {
            let leftPaperMargin = paper.minX - viewport.minX, rightPaperMargin = viewport.maxX - paper.maxX
            report += "Visible yellow paper \(paper), margins \(leftPaperMargin), \(rightPaperMargin) points\n"
            XCTAssertTrue(viewport.insetBy(dx: 1, dy: 1).contains(paper), report)
            if portrait {
                XCTAssertEqual(leftPaperMargin, rightPaperMargin, accuracy: max(4, viewport.width * 0.025), report)
                XCTAssertTrue(entries.allSatisfy { paper.maxY < $0.1.minY && paper.height > 2 * $0.1.height }, report)
            } else {
                XCTAssertTrue(entries.allSatisfy { paper.maxX < $0.1.minX }, report)
            }
        } else {
            XCTFail("No yellow writing paper found in the screenshot. \(report)")
        }
        var previews: [CGRect] = []
        for (title, rect) in entries {
            let ink = pixels?.inkPixels(in: rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08)) ?? 0
            report += "\(title): \(rect), dark ink samples \(ink)\n"
            XCTAssertGreaterThan(ink, 1, "Missing preview ink in \(title) at \(rect)")
            if let paper = pixels?.thumbnailPaper(title, in: rect) {
                previews.append(paper)
                report += "Preview paper \(paper)\n"
                XCTAssertTrue(viewport.insetBy(dx: 1, dy: 1).contains(paper), report)
            }
        }
        XCTAssertEqual(previews.count, 3, report)
        if let first = previews.first {
            for preview in previews.dropFirst() {
                // One button's AX frame can include only the visible portion of a clipped scroll item.
                XCTAssertEqual(preview.height, first.height, accuracy: 2, report)
                XCTAssertEqual(preview.width, first.width, accuracy: 2, report)
            }
        }
        attachText(report, name: "\(orientation) cover layout and visible ink")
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

private struct ClosedNotePixels {
    let screen: CGRect
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(image: UIImage, screen: CGRect) {
        self.screen = screen
        let width = Int((image.size.width * image.scale).rounded())
        let height = Int((image.size.height * image.scale).rounded())
        self.width = width
        self.height = height
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let source = normalized.cgImage else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4 * width * height)
        let success = buffer.withUnsafeMutableBytes { data -> Bool in
            guard let cg = CGContext(data: data.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            cg.draw(source, in: CGRect(origin: .zero, size: size))
            return true
        }
        guard success else { return nil }
        bytes = buffer
    }

    private func x(_ point: CGFloat) -> Int { min(width - 1, max(0, Int((point - screen.minX) / screen.width * CGFloat(width)))) }
    private func y(_ point: CGFloat) -> Int { min(height - 1, max(0, Int((point - screen.minY) / screen.height * CGFloat(height)))) }

    func writingPaper(in rect: CGRect) -> CGRect? {
        coloredBounds(in: rect) { r, g, b in r > 155 && r >= g && g > 135 && g - b > 42 }
    }

    func thumbnailPaper(_ title: String, in rect: CGRect) -> CGRect? {
        switch title {
        case "Trail sketch": return coloredBounds(in: rect) { r, g, b in g > r + 14 && g > b + 20 }
        case "Call at three": return coloredBounds(in: rect) { r, g, b in r > g + 35 && r > b + 20 }
        case "Paper plane": return coloredBounds(in: rect) { r, g, b in b > r + 20 && g > r + 15 }
        default: return nil
        }
    }

    private func coloredBounds(in rect: CGRect, matches: (Int, Int, Int) -> Bool) -> CGRect? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in stride(from: y(rect.minY), through: y(rect.maxY), by: 2) {
            for column in stride(from: x(rect.minX), through: x(rect.maxX), by: 2) {
                let i = (row * width + column) * 4
                let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
                if matches(r, g, b) {
                    minX = min(minX, column); maxX = max(maxX, column)
                    minY = min(minY, row); maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let sx = screen.width / CGFloat(width), sy = screen.height / CGFloat(height)
        return CGRect(x: screen.minX + CGFloat(minX) * sx, y: screen.minY + CGFloat(minY) * sy,
                      width: CGFloat(maxX - minX + 1) * sx, height: CGFloat(maxY - minY + 1) * sy)
    }

    func inkPixels(in rect: CGRect) -> Int {
        guard rect.width > 0, rect.height > 0 else { return 0 }
        var count = 0
        for row in y(rect.minY)...y(rect.maxY) {
            for column in x(rect.minX)...x(rect.maxX) {
                let i = (row * width + column) * 4
                if max(bytes[i], bytes[i + 1], bytes[i + 2]) < 135 { count += 1 }
            }
        }
        return count
    }
}
