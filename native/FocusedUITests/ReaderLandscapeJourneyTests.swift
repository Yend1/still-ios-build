import UIKit
import XCTest

@MainActor
final class ReaderLandscapeJourneyTests: XCTestCase {
    func testNightEPUBReflowsAcrossRotationAndPageTurn() async throws {
        try await exerciseReading(pageFit: "Fit whole page")
    }

    func testNightEPUBFillModeReflowsAcrossRotationAndPageTurn() async throws {
        try await exerciseReading(pageFit: "Fill screen and pan")
    }

    private func exerciseReading(pageFit: String) async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let resource = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Landscape", withExtension: "epub"))
        let app = XCUIApplication()
        app.launchArguments = ["--focused-reader-tests", "-still.books.theme", "Night",
                               "-still.books.pageFit", pageFit, "-still.books.fontSize", "21",
                               "-still.books.margin", "26", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launchEnvironment["STILL_FOCUSED_EPUB"] = try Data(contentsOf: resource).base64EncodedString()
        app.launch()

        // Opening the imported book starts a new WebKit process on cold simulators.
        let firstParagraph = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
                                                                  "By the harbor we counted the red boats.")).firstMatch
        XCTAssertTrue(firstParagraph.waitForExistence(timeout: 120), "Chapter text did not load. \(app.debugDescription)")
        try await assertPage(in: app, landscape: false, name: "Portrait on opening")
        XCUIDevice.shared.orientation = .landscapeLeft
        try await assertPage(in: app, landscape: true, name: "Landscape after rotation")

        let initialProgress = showToolbar(in: app).label
        try await hideToolbar(in: app)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.56))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.56))
        start.press(forDuration: 0.1, thenDragTo: end)
        let afterSwipe = showToolbar(in: app)
        try await waitForProgress(afterSwipe, toChangeFrom: initialProgress)
        try await hideToolbar(in: app)
        try await assertPage(in: app, landscape: true, name: "Landscape after turning")

        XCUIDevice.shared.orientation = .portrait
        try await assertPage(in: app, landscape: false, name: "Portrait after returning mid-chapter")

        // The previous chapter's final column can have less text, but its margins
        // must remain intact when the reader scrolls all the way to that column.
        let progress = showToolbar(in: app)
        let midChapter = progress.label
        app.buttons["Bookmarks and chapters"].tap()
        let garden = app.buttons["Garden"]
        XCTAssertTrue(garden.waitForExistence(timeout: 15), app.debugDescription)
        garden.tap()
        try await waitForProgress(progress, toChangeFrom: midChapter)
        let chapterTwo = progress.label
        app.buttons["Previous page"].tap()
        try await waitForProgress(progress, toChangeFrom: chapterTwo)
        try await hideToolbar(in: app)
        try await assertPage(in: app, landscape: false, name: "Portrait final column", chapterEnd: true)
    }

    private func showToolbar(in app: XCUIApplication) -> XCUIElement {
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let progress = app.staticTexts["reader-progress"]
        for _ in 0..<4 where !progress.exists {
            center.tap()
            if progress.waitForExistence(timeout: 4) { break }
        }
        XCTAssertTrue(progress.exists, app.debugDescription)
        return progress
    }

    private func waitForProgress(_ progress: XCUIElement, toChangeFrom label: String) async throws {
        let changed = try await eventually(timeout: 25) {
            progress.exists && !progress.label.isEmpty && progress.label != label
        }
        XCTAssertTrue(changed, "The page turn did not advance from \(label).")
    }

    private func hideToolbar(in app: XCUIApplication) async throws {
        let progress = app.staticTexts["reader-progress"]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let hidden = try await eventually(timeout: 12) { !progress.exists }
        XCTAssertTrue(hidden, "The progress toolbar remained visible.")
    }

    private func eventually(timeout: TimeInterval, _ condition: () -> Bool) async throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 400_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func assertPage(in app: XCUIApplication, landscape: Bool, name: String, chapterEnd: Bool = false,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        var details = ""
        var lastScreenshot: XCUIScreenshot?
        let ready = try await eventually(timeout: 35) {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot
            let image = screenshot.image
            details = "Screenshot \(image.size)"
            guard (image.size.width > image.size.height) == landscape,
                  let page = PagePixels(image: image) else { return false }
            // The reported pale strip began at 81% of the landscape display.
            let bodyBand = chapterEnd ? 0.03..<0.40 : 0.20..<0.82
            let rightText = page.band(x: 0.83..<0.90, y: bodyBand)
            let rightEdge = page.band(x: 0.985..<0.998, y: bodyBand)
            let lowerText = page.band(x: 0.16..<0.80, y: 0.65..<0.87)
            details = "Right body: \(rightText), right margin: \(rightEdge), lower body: \(lowerText)"
            return rightText.dark > 0.65 && rightText.ink > 0.007
                && rightEdge.dark > 0.98 && rightEdge.ink < 0.002
                && (chapterEnd || (lowerText.dark > 0.65 && lowerText.ink > 0.007))
        }
        let attachment = XCTAttachment(screenshot: try XCTUnwrap(lastScreenshot))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(ready, "\(name): \(details), app \(app.frame)\n\(app.debugDescription)", file: file, line: line)
    }
}

private struct PagePixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(image: UIImage) {
        let width = 512
        let height = Int((CGFloat(width) * image.size.height / image.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let source = normalized.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                              | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(source, in: CGRect(origin: .zero, size: size))
            return true
        }
        guard drew else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    func band(x: Range<Double>, y: Range<Double>) -> (dark: Double, ink: Double) {
        var dark = 0
        var ink = 0
        var count = 0
        for row in Int(Double(height) * y.lowerBound)..<Int(Double(height) * y.upperBound) {
            for column in Int(Double(width) * x.lowerBound)..<Int(Double(width) * x.upperBound) {
                let offset = (row * width + column) * 4
                let red = bytes[offset], green = bytes[offset + 1], blue = bytes[offset + 2]
                if max(red, green, blue) < 80 { dark += 1 }
                if min(red, green, blue) > 140 { ink += 1 }
                count += 1
            }
        }
        return (Double(dark) / Double(count), Double(ink) / Double(count))
    }
}
