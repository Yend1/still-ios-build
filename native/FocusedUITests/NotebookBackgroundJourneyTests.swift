import UIKit
import XCTest

@MainActor final class NotebookBackgroundJourneyTests: XCTestCase {
    func testRemoveImageBackgroundKeepsHandwritingAfterReopening() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--focused-notebook-tests", "--focused-image-background",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launch()
        showTools(in: app)
        let original = try visibleMark(onBlue: true, in: app, named: "Handwriting on image background")
        tapButton("editor-more", in: app)
        try removeBackground(in: app)
        let removed = try visibleMark(onBlue: false, in: app, named: "Handwriting after removing background")
        compare(original, with: removed)

        // Reopening the isolated persisted notebook also catches a visually cleared
        // background that was left in the saved page, or a missing saved ink layer.
        app.terminate()
        app.launch()
        showTools(in: app)
        let reopened = try visibleMark(onBlue: false, in: app, named: "Reopened notebook handwriting")
        compare(original, with: reopened)
    }

    private func removeBackground(in app: XCUIApplication) throws {
        let remove = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                      "remove-image-background", "Remove background")).firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<5 {
            if remove.exists && remove.isHittable { break }
            let anchor = ["Rain", "Paper templates", "Notebook details", "Layers", "Image background"]
                .map { app.buttons[$0].firstMatch }.first { $0.exists && $0.isHittable }
            let x = (anchor?.frame.midX ?? app.frame.midX) - app.frame.minX
            let start = origin.withOffset(CGVector(dx: x, dy: app.frame.height * 0.72))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -app.frame.height * 0.45)))
        }
        waitForHittable(remove, in: app)
        remove.tap()
    }

    private struct Mark {
        let pixels: Set<Int>
        let blueCount: Int
    }

    private func visibleMark(onBlue: Bool, in app: XCUIApplication, named label: String) throws -> Mark {
        var found: Mark?
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let mark = self.sample(app.screenshot().image), mark.pixels.count > 80,
                  onBlue ? mark.blueCount > 2500 : mark.blueCount < 20 else { return false }
            found = mark
            return true
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 10)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(result, .completed, "\(label)\n\(app.debugDescription)")
        return try XCTUnwrap(found)
    }

    private func sample(_ image: UIImage) -> Mark? {
        guard let source = image.cgImage else { return nil }
        let w = 180, h = 240
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        guard rendered else { return nil }
        var ink = Set<Int>(), blue = 0
        for row in 45..<195 {
            for col in 12..<168 {
                let pixel = row * w + col, i = pixel * 4
                let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
                if r - g > 65 && r - b > 65 { ink.insert(pixel) }
                if b - r > 65 && b - g > 65 { blue += 1 }
            }
        }
        return Mark(pixels: ink, blueCount: blue)
    }

    private func compare(_ original: Mark, with current: Mark) {
        let overlap = original.pixels.intersection(current.pixels).count
        let larger = max(original.pixels.count, current.pixels.count)
        XCTAssertGreaterThan(Double(overlap) / Double(larger), 0.80, "The original ink changed shape or position")
    }
}
