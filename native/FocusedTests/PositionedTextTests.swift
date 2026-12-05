import PencilKit
import XCTest
@testable import Still

@MainActor final class PositionedTextTests: XCTestCase {
    func testWordStaysAtInkAndNeighborSurvivesReopenAndUndo() throws {
        var page = NotePage(paper: .blank)
        func mark(_ x: CGFloat) throws -> PKStroke {
            var line = BallpointStroke(width: 5, color: .black, startTime: 0)
            for i in 0...8 {
                line.append(at: CGPoint(x: x + CGFloat(i) * 6, y: 500 + CGFloat(i % 2) * 9),
                            time: Double(i) / 30, pressure: 0.5, azimuth: 0, altitude: 1)
            }
            return try XCTUnwrap(line.stroke())
        }
        page.layers[0].setDrawing(PKDrawing(strokes: [try mark(220), try mark(370)]))
        let original = page.layers[0]
        let polygon = [CGPoint(x:205,y:480), CGPoint(x:288,y:480), CGPoint(x:288,y:528), CGPoint(x:205,y:528)]
        let request = SelectionRecognitionRequest(pageID: page.id, source: page, polygon: polygon, layerID: original.id, indices: [0])
        let changed = try request.replacement(text: "stressed")
        let block = try XCTUnwrap(changed.textBlocks?.first)
        XCTAssertEqual(block.center.x, 244, accuracy: 8)
        XCTAssertEqual(block.center.y, 505, accuracy: 8)
        XCTAssertTrue(changed.strokeIndices(in: InkRegion.path(polygon)).isEmpty)
        XCTAssertTrue(changed.drawing.strokes.contains { $0.renderBounds.midX > 350 })
        let session = WritingSession()
        session.activePageID = page.id
        session.activeLayerWritable = true
        let id = page.id
        XCTAssertTrue(session.commitInk(pageID: id, before: original, after: changed) { before, after in
            guard before == page.layers[0] else { return false }
            page.layers[0] = after
            return true
        })
        let restored = try JSONDecoder().decode(NotePage.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(restored.positionedText, "stressed")
        XCTAssertEqual(restored.layers[0].textBlocks, [block])
        session.undo()
        XCTAssertEqual(page.layers[0], original)
    }

    func testEditingRotatedBlockKeepsItsStartingCorner() {
        var b = PageTextBlock(text: "stressed", fitting: CGRect(x: 120,y: 300,width: 130,height: 30))
        b.angle = 0.45; b.scale = 1.7
        func corner(_ b: PageTextBlock) -> CGPoint { CGPoint(x: b.localRect.minX, y: b.localRect.minY).applying(b.transform) }
        let p = corner(b)
        b.edit("I felt stressed today, but a walk helped.")
        XCTAssertEqual(corner(b).x, p.x, accuracy: 0.01)
        XCTAssertEqual(corner(b).y, p.y, accuracy: 0.01)
        XCTAssertGreaterThan(b.size.height, 30)
    }
}
