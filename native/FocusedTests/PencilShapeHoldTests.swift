import PencilKit
import UIKit
import XCTest
@testable import Still

@MainActor
final class PencilShapeHoldTests: XCTestCase {
    func testWritingHoldSuppressesCanvasMenusAndKeepsDrawingAndLassoAvailable() throws {
        let canvas = NotebookCanvas(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        canvas.layoutIfNeeded()
        let point = CGPoint(x: 40, y: 50)
        let surface = try XCTUnwrap(canvas.hitTest(point, with: nil))
        let menu = UIEditMenuInteraction(delegate: nil)
        surface.addInteraction(menu)
        let context = UIEditMenuInteraction(delegate: nil)
        canvas.addInteraction(context)
        let press = UILongPressGestureRecognizer()
        surface.addGestureRecognizer(press)
        let hold = NativeHeldShapeContact(target: nil, action: nil)
        canvas.addGestureRecognizer(hold)

        canvas.tool = PKInkingTool(.pencil, color: .black, width: 3)
        _ = canvas.hitTest(point, with: nil)
        XCTAssertNil(menu.view)
        XCTAssertNil(context.view)
        XCTAssertTrue(hold.canPrevent(press))
        XCTAssertFalse(hold.canPrevent(canvas.drawingGestureRecognizer))
        XCTAssertFalse(hold.canPrevent(canvas.panGestureRecognizer))

        canvas.tool = PKLassoTool()
        _ = canvas.hitTest(point, with: nil)
        XCTAssertTrue(menu.view === surface)
        XCTAssertTrue(context.view === canvas)
    }

    func testHoldPreviewsTheLineAndLiftUsesTheLatestEndpointOnlyOnce() async throws {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let hold = PencilShapeHold(holdDuration: 0.04)
        let snapped = expectation(description: "The pause previews a straight line")
        var preview: [CGPoint] = []
        let start = CGPoint(x: 41, y: 52)
        hold.begin(at: start, in: page) { points in
            if preview.isEmpty { snapped.fulfill() }
            preview = points
        }
        traceLine(from: start, with: hold)
        await fulfillment(of: [snapped], timeout: 3)
        XCTAssertTrue(hold.isSnapped)
        XCTAssertEqual(preview.first, start)
        XCTAssertEqual(preview.count, 2)

        let adjusted = CGPoint(x: 110, y: 128)
        hold.move(to: CGPoint(x: 99, y: 111))
        let committed = try XCTUnwrap(hold.finish(at: adjusted))
        XCTAssertEqual(committed, [start, adjusted])
        XCTAssertFalse(hold.isSnapped)
        XCTAssertNil(hold.finish(at: adjusted))
    }

    func testQuickLiftAndCancelledStrokeCannotSnapIntoTheNextStroke() async {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let hold = PencilShapeHold(holdDuration: 0.04)
        let unexpected = expectation(description: "A lifted or cancelled stroke must leave no pending hold")
        unexpected.isInverted = true
        let start = CGPoint(x: 30, y: 80)
        hold.begin(at: start, in: page) { _ in unexpected.fulfill() }
        traceLine(from: start, with: hold)
        XCTAssertNil(hold.finish(at: CGPoint(x: 120, y: 80)))
        hold.begin(at: start, in: page) { _ in unexpected.fulfill() }
        traceLine(from: start, with: hold)
        hold.cancel()
        XCTAssertFalse(hold.isSnapped)
        XCTAssertNil(hold.finish(at: CGPoint(x: 119, y: 81)))
        await fulfillment(of: [unexpected], timeout: 0.16)
    }

    func testCancellationDiscardsAPreviewedShape() async {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let hold = PencilShapeHold(holdDuration: 0.04)
        let snapped = expectation(description: "A pending shape is visible")
        let start = CGPoint(x: 79, y: 34)
        hold.begin(at: start, in: page) { _ in snapped.fulfill() }
        traceLine(from: start, with: hold)
        await fulfillment(of: [snapped], timeout: 3)
        hold.cancel()
        XCTAssertFalse(hold.isSnapped)
        XCTAssertNil(hold.finish(at: CGPoint(x: 95, y: 22)))
    }

    func testNativeTakeoverCommitsOneEditableStrokeAndOneUndo() throws {
        let session = WritingSession()
        session.tool = .fountain
        let pageID = UUID(), hostID = UUID()
        session.activePageID = pageID
        session.activeHostID = hostID
        let canvas = NotebookCanvas()
        let originalPoints = [CGPoint(x: 6, y: 18), CGPoint(x: 34, y: 18)]
        let original = try XCTUnwrap(HeldPencilInk.stroke(originalPoints, ink: PKInk(.pen, color: .black), diameter: 2))
        canvas.drawing = PKDrawing(strokes: [original])
        let baseline = canvas.drawing
        var live = InkLayer()
        live.setDrawing(canvas.drawing)
        let initialLayer = live
        var publishes = 0
        let input = InkCanvas(pageID: pageID, hostID: hostID, layer: live, session: session,
            currentLayer: { live }, onChange: { drawing in
                publishes += 1
                var replacement = live
                replacement.setDrawing(drawing)
                _ = session.commitInk(pageID: pageID, before: live, after: replacement, gesture: session.pencilGesture) { old, new in
                    guard live == old else { return false }
                    live = new
                    return true
                }
                return live
            }, onEnd: {})
        let coordinator = input.makeCoordinator()
        coordinator.lastModelInk = live
        canvas.programmaticChange = { [weak canvas] drawing in
            if let canvas { coordinator.publish(drawing, on: canvas) }
        }

        coordinator.canvasViewDidBeginUsingTool(canvas)
        XCTAssertTrue(coordinator.beginHeldShape())
        coordinator.canvasViewDidEndUsingTool(canvas)
        coordinator.finishHeldShape(nil, on: canvas, baseline: baseline)
        XCTAssertEqual(publishes, 0)
        XCTAssertFalse(session.canUndo)

        let vertices = [CGPoint(x: 40, y: 50), CGPoint(x: 100, y: 110)]
        let snapped = try XCTUnwrap(HeldPencilInk.stroke(vertices, ink: PKInk(.fountainPen, color: .blue), diameter: 4))
        coordinator.canvasViewDidBeginUsingTool(canvas)
        XCTAssertTrue(coordinator.beginHeldShape())
        // PencilKit can report both callbacks when its provisional freehand gesture is cancelled.
        canvas.drawing = PKDrawing(strokes: [original, original])
        coordinator.canvasViewDidEndUsingTool(canvas)
        coordinator.canvasViewDrawingDidChange(canvas)
        XCTAssertEqual(publishes, 0)
        coordinator.finishHeldShape(snapped, on: canvas, baseline: baseline)
        coordinator.finishHeldShape(snapped, on: canvas, baseline: baseline)
        coordinator.canvasViewDidEndUsingTool(canvas)
        coordinator.canvasViewDrawingDidChange(canvas)
        XCTAssertEqual(publishes, 1)
        let saved = try live.decodedDrawing().strokes
        XCTAssertEqual(saved.count, 2)
        let stored = try XCTUnwrap(saved.last)
        XCTAssertEqual(stored.ink.inkType, .fountainPen)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(stored.ink.color.getRed(&r, green: &g, blue: &b, alpha: &alpha))
        XCTAssertEqual(r, 0, accuracy: 0.02)
        XCTAssertEqual(g, 0, accuracy: 0.02)
        XCTAssertEqual(b, 1, accuracy: 0.02)
        let first = try XCTUnwrap(stored.path.first), last = try XCTUnwrap(stored.path.last)
        XCTAssertEqual(first.location.x, vertices[0].x, accuracy: 0.25)
        XCTAssertEqual(first.location.y, vertices[0].y, accuracy: 0.25)
        XCTAssertEqual(last.location.x, vertices[1].x, accuracy: 0.25)
        XCTAssertEqual(last.location.y, vertices[1].y, accuracy: 0.25)
        XCTAssertEqual(first.size.width, 4, accuracy: 0.1)
        XCTAssertTrue(session.canUndo)
        session.undo()
        XCTAssertEqual(live, initialLayer)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.canRedo)
        session.redo()
        XCTAssertEqual(try live.decodedDrawing().strokes.count, 2)
    }

    private func traceLine(from start: CGPoint, with hold: PencilShapeHold) {
        for index in 1...15 {
            hold.move(to: CGPoint(x: start.x + CGFloat(index * 6), y: start.y + CGFloat(index % 2)))
        }
    }
}
