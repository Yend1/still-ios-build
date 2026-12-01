import UIKit
import XCTest
@testable import Still

@MainActor final class ShredderBinTests: XCTestCase {
    private func coloredPage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 160, height: 260), format: format).image { r in
            UIColor.blue.setFill(); r.fill(CGRect(x: 0, y: 0, width: 160, height: 130))
            UIColor.red.setFill(); r.fill(CGRect(x: 0, y: 130, width: 160, height: 130))
        }
    }

    private func snapshot(_ bin: ShredderBin) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = false
        let rect = CGRect(x: 0, y: 0, width: 450, height: 200)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { r in
            bin.paint(in: r.cgContext, inside: rect, at: CACurrentMediaTime())
        }
    }

    func testPartialFeedShowsInkFromOnlyTheConsumedEndAndReplaysIdentically() throws {
        let bin = ShredderBin(), page = coloredPage()
        bin.beginPage(page, seed: 29)
        bin.feed(0.34); bin.settle()
        let count = bin.pieceCount, first = snapshot(bin)
        XCTAssertGreaterThan(count, 12)
        XCTAssertEqual(bin.feed(0.12), 0.34)
        bin.beginPage(page, seed: 29, startingAt: 0.34)
        bin.feed(0.34); bin.settle()
        XCTAssertEqual(bin.pieceCount, count)
        XCTAssertEqual(snapshot(bin).pngData(), first.pngData())
        let cg = try XCTUnwrap(first.cgImage)
        let rgba = try XCTUnwrap(CGContext(data: nil, width: cg.width, height: cg.height,
            bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        rgba.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let bytes = try XCTUnwrap(rgba.data).assumingMemoryBound(to: UInt8.self)
        var red = 0, blue = 0
        for i in stride(from: 0, to: cg.width * cg.height * 4, by: 4) where bytes[i+3] > 125 {
            let r = Int(bytes[i]), b = Int(bytes[i+2])
            if r > b + 45 { red += 1 }
            if b > r + 45 { blue += 1 }
        }
        XCTAssertGreaterThan(red, 300)
        XCTAssertEqual(blue, 0)
        bin.restore([.init(seed: 29, progress: 0.34, thumbnail: page)])
        XCTAssertEqual(snapshot(bin).pngData(), first.pngData())
        bin.beginPage(page, seed: 29, startingAt: 0.34)
        bin.feed(0.73); bin.settle()
        XCTAssertGreaterThan(bin.pieceCount, count)
        let extra = bin.pieceCount
        bin.beginPage(page, seed: 30); bin.feed(0.2); bin.settle()
        XCTAssertGreaterThan(bin.pieceCount, extra)
    }

    func testLargeArchiveOnlyLoadsVisibleThumbnailsAndDoesNotReshredBuriedPages() {
        let bin = ShredderBin(), page = coloredPage()
        let entries = (1...40).map { ShredderBin.Record(seed: UInt64($0), progress: 1) }
        var loaded: [UInt64] = []
        bin.restore(entries) { seed in loaded.append(seed); return page }
        XCTAssertEqual(loaded, Array(UInt64(33)...UInt64(40)))
        let count = bin.pieceCount
        bin.beginPage(page, seed: 2); bin.feed(1)
        XCTAssertEqual(bin.pieceCount, count)
    }
}
