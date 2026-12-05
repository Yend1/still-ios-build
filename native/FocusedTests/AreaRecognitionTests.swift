import UIKit
import XCTest
@testable import Still

final class AreaRecognitionTests: XCTestCase {
    func testPageAndLassoReadDifferentPartsOfScannedText() async throws {
        var page = NotePage(paper: .blank)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = page.canvas.size
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 34), .foregroundColor: UIColor.black]
            ("Bluebird" as NSString).draw(at: CGPoint(x: 40, y: 55), withAttributes: style)
            ("Sunflower" as NSString).draw(at: CGPoint(x: 260, y: 180), withAttributes: style)
        }
        page.imageBackground = "words.png"
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("words.png"))
        let reader = HandwritingRecognition()
        // Both words lie within the bounding rectangle. Only Bluebird lies inside the lasso.
        let polygon = [CGPoint.zero, CGPoint(x: 500, y: 0), CGPoint(x: 500, y: 130),
                       CGPoint(x: 200, y: 130), CGPoint(x: 200, y: 270), CGPoint(x: 0, y: 270)]
        let part = try await reader.text(page: page, assets: folder, scope: .area(polygon)).lowercased()
        XCTAssertTrue(part.contains("bluebird"), part)
        XCTAssertFalse(part.contains("sunflower"), part)
        let whole = try await reader.text(page: page, assets: folder, scope: .visiblePage).lowercased()
        XCTAssertTrue(whole.contains("bluebird") && whole.contains("sunflower"), whole)
    }
}
