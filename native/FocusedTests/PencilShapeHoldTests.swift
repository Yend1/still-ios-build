import PencilKit
import UIKit
import XCTest
@testable import Still

@MainActor
final class PencilShapeHoldTests: XCTestCase {
    func testPencilTargetsRejectNoiseAndKeepCenterAndHeightFixed() throws {
        let size = CGSize(width: 660, height: 852)
        let goals = (0..<6).map { PencilAlignment.target($0, in: size) }
        XCTAssertEqual(PencilAlignment.measure(goals, in: size)?.scale, 1)
        var raw = goals.map { CGPoint(x: $0.x < 330 ? $0.x - 6 : $0.x + 6, y: $0.y) }
        let measured = try XCTUnwrap(PencilAlignment.measure(raw, in: size))
        let transform = measured.transform(center: 330)
        for (tap, goal) in zip(raw, goals) {
            XCTAssertEqual(tap.applying(transform).x, goal.x, accuracy: 0.01)
            XCTAssertEqual(tap.applying(transform).y, goal.y)
        }
        XCTAssertEqual(CGPoint(x: 330, y: 12).applying(transform).x, 330, accuracy: 0.01)
        raw[0].x += 8
        XCTAssertEqual(PencilAlignment.measure(raw, in: size)?.scale, measured.scale)
        raw[2].x += 8
        XCTAssertNil(PencilAlignment.measure(raw, in: size))
        XCTAssertNil(PencilAlignment.measure(Array(goals.dropLast()), in: size))
    }

    func testCalibratedNativeStrokeAtZoomAndPanKeepsEarlierInkAndIgnoresDelayedCallbacks() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 660, height: 852))
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        let size = window.bounds.size
        let originalScale = PencilAlignment.current(size).scale
        defer { window.isHidden = true; PencilAlignment.save(originalScale, for: size) }
        PencilAlignment.save(0.98, for: size)
        let host = NotebookCanvasHost(frame: CGRect(x: -70, y: -40, width: 1000, height: 1300))
        parent.view.addSubview(host)
        host.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
        host.setNeedsLayout()
        host.layoutIfNeeded()
        let canvas = host.canvas
        canvas.contentSize = host.bounds.size
        canvas.tool = PKInkingTool(.fountainPen, color: .blue, width: 4)
        let session = WritingSession()
        session.tool = .fountain
        let pageID = UUID(), hostID = UUID()
        session.activePageID = pageID
        session.activeHostID = hostID
        var live = InkLayer()
        let input = InkCanvas(pageID: pageID, hostID: hostID, layer: live, session: session,
            currentLayer: { live }, onChange: { live.setDrawing($0); return live }, onEnd: {})
        let coordinator = input.makeCoordinator()
        let old = try XCTUnwrap(HeldPencilInk.stroke([CGPoint(x: 155, y: 95), CGPoint(x: 175, y: 125)],
            ink: PKInk(.pen, color: .black), diameter: 3))
        canvas.drawing = PKDrawing(strokes: [old])
        live.setDrawing(canvas.drawing)
        for (index, x) in [5, size.width / 2, size.width - 5].enumerated() {
            let touch = CGPoint(x: x, y: 230)
            let point = canvas.convert(touch, from: window)
            let sample = try XCTUnwrap(HeldPencilInk.stroke([point, CGPoint(x: point.x, y: point.y + 10)],
                ink: PKInk(.fountainPen, color: .blue), diameter: 4))
            coordinator.canvasViewDidBeginUsingTool(canvas)
            let raw = PKDrawing(strokes: canvas.drawing.strokes + [sample])
            if index == 1 { coordinator.canvasViewDidEndUsingTool(canvas) }
            canvas.drawing = raw
            if index == 1 { coordinator.canvasViewDrawingDidChange(canvas) }
            else { coordinator.canvasViewDidEndUsingTool(canvas) }
            coordinator.canvasViewDrawingDidChange(canvas)
            let saved = try live.decodedDrawing()
            XCTAssertEqual(saved.strokes.count, index + 2)
            XCTAssertEqual(saved.strokes.first?.transform, old.transform)
            let last = try XCTUnwrap(saved.strokes.last)
            let rendered = canvas.convert(try XCTUnwrap(last.path.first).location.applying(last.transform), to: window)
            XCTAssertEqual(rendered.x, x + (size.width / 2 - x) * 0.02, accuracy: 0.15)
            XCTAssertEqual(rendered.y, touch.y, accuracy: 0.15)
        }
    }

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
        let outline = try XCTUnwrap(stored.mask)
        XCTAssertEqual(outline.bounds.width, abs(vertices[1].x - vertices[0].x) + 4, accuracy: 0.1)
        XCTAssertTrue(session.canUndo)
        session.undo()
        XCTAssertEqual(live, initialLayer)
        XCTAssertFalse(session.canUndo)
        XCTAssertTrue(session.canRedo)
        session.redo()
        XCTAssertEqual(try live.decodedDrawing().strokes.count, 2)
    }

    func testFirstSnappedLineAndCircleSurviveLateEmptyDrawingAndRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let bookID = store.create(title: "Drawing")
        let page = try XCTUnwrap(store.notebook(bookID)?.pages.first)
        let layer = try XCTUnwrap(page.layers.first)
        let session = WritingSession()
        session.tool = .pencil
        let canvas = NotebookCanvas()
        let current = { store.notebook(bookID)?.pages.first?.layers.first }
        let hostID = UUID()
        session.activePageID = page.id
        session.activeHostID = hostID
        let input = InkCanvas(pageID: page.id, hostID: hostID, layer: layer, session: session,
            currentLayer: current, onChange: { drawing in
                guard let original = current() else { return nil }
                var replacement = original
                replacement.setDrawing(drawing)
                return store.commitSelection(bookID: bookID, pageID: page.id, placementID: nil,
                    original: original, replacement: replacement) ? replacement : nil
            }, onEnd: {})
        let coordinator = input.makeCoordinator()
        coordinator.lastModelInk = layer
        let line = (0...12).map { CGPoint(x: 10 + $0 * 5, y: 20) }
        let circle = (0...40).map { index in
            let angle = CGFloat(index) * .pi / 20
            return CGPoint(x: 100 + 30 * cos(angle), y: 100 + 30 * sin(angle))
        }
        for (index, samples) in [line, circle].enumerated() {
            let baseline = canvas.drawing
            coordinator.canvasViewDidBeginUsingTool(canvas)
            let hold = PencilShapeHold(holdDuration: 0.02)
            let snapped = expectation(description: "Visible shape")
            var preview: [CGPoint] = []
            hold.begin(at: samples[0], in: canvas) { points in
                preview = points
                snapped.fulfill()
            }
            for point in samples.dropFirst() { hold.move(to: point) }
            await fulfillment(of: [snapped], timeout: 3)
            XCTAssertTrue(coordinator.beginHeldShape())
            let vertices = try XCTUnwrap(index == 0 ? hold.finish(at: samples.last) : hold.finish())
            XCTAssertEqual(vertices, preview)
            let stroke = try XCTUnwrap(HeldPencilInk.stroke(vertices, ink: PKInk(.pencil, color: .black), diameter: 3))
            coordinator.finishHeldShape(stroke, on: canvas, baseline: baseline)
            canvas.drawing = baseline
            coordinator.canvasViewDrawingDidChange(canvas)
            XCTAssertEqual(canvas.drawing.strokes.count, index + 1)
            XCTAssertEqual(try current()?.decodedDrawing().strokes.count, index + 1)
        }
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        let saved = try XCTUnwrap(reopened.notebook(bookID)?.pages.first?.layers.first).decodedDrawing()
        XCTAssertEqual(saved.strokes.count, 2)
        for stroke in saved.strokes {
            let bounds = stroke.renderBounds.integral
            XCTAssertFalse(bounds.isEmpty)
            let image = try XCTUnwrap(PKDrawing(strokes: [stroke]).image(from: bounds, scale: 2).cgImage)
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertTrue(stride(from: 3, to: image.width * image.height * 4, by: 4).contains { pixels[$0] > 0 })
        }
    }

    func testFountainShapePaintsItsPathAfterLiftAndArchive() throws {
        let color = UIColor(red: 0.05, green: 0.12, blue: 0.85, alpha: 1)
        let line = [CGPoint(x: 20, y: 48), CGPoint(x: 140, y: 48)]
        let circle = (0...64).map { i in
            let angle = CGFloat(i) * .pi / 32
            return CGPoint(x: 80 + 35 * cos(angle), y: 55 + 35 * sin(angle))
        }
        let square = [CGPoint(x: 30, y: 20), CGPoint(x: 90, y: 20), CGPoint(x: 90, y: 80),
                      CGPoint(x: 30, y: 80), CGPoint(x: 30, y: 20)]
        let triangle = [CGPoint(x: 80, y: 15), CGPoint(x: 130, y: 85), CGPoint(x: 30, y: 85), CGPoint(x: 80, y: 15)]
        let box = CGRect(x: 0, y: 0, width: 160, height: 110)
        for widthPreset in [ToolSizePreset.thin, .medium, .thick] {
            let width = InkTool.fountain.nominalWidth(for: InkTool.fountain.widthSetting(for: widthPreset))
            for (vertices, probes) in [(line, [CGPoint(x: 40, y: 48), CGPoint(x: 80, y: 48), CGPoint(x: 120, y: 48)]),
                                       (circle, [circle[0], circle[16], circle[32], circle[48]]),
                                       (square, [CGPoint(x: 60, y: 20), CGPoint(x: 90, y: 50)]),
                                       (triangle, [CGPoint(x: 105, y: 50), CGPoint(x: 80, y: 85)])] {
                let stroke = try XCTUnwrap(HeldPencilInk.stroke(vertices, ink: PKInk(.fountainPen, color: color),
                    diameter: width, force: 0.15, azimuth: 0.8, altitude: 0.65))
                var layer = InkLayer()
                layer.setDrawing(PKDrawing(strokes: [stroke]))
                let data = try JSONEncoder().encode(layer)
                let stored = try JSONDecoder().decode(InkLayer.self, from: data)
                let restored = try stored.decodedDrawing()
                XCTAssertEqual(restored.strokes.count, 1)
                let savedStroke = try XCTUnwrap(restored.strokes.first)
                XCTAssertEqual(savedStroke.ink.inkType, .fountainPen)
                if vertices == line {
                    let outline = try XCTUnwrap(savedStroke.mask)
                    XCTAssertEqual(outline.bounds.height, width, accuracy: 0.1)
                }
                let image = try XCTUnwrap(restored.image(from: box, scale: 2).cgImage)
                let rowBytes = image.width * 4
                let bitmap = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                bitmap.setFillColor(UIColor.white.cgColor)
                bitmap.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
                for probe in probes {
                    let x = Int(probe.x * 2), y = Int(probe.y * 2)
                    let hasInk = ((y - 5)...(y + 5)).contains { row in
                        ((x - 5)...(x + 5)).contains { column in
                            let offset = row * rowBytes + 4 * column
                            return Int(pixels[offset + 2]) - Int(pixels[offset]) > 30
                        }
                    }
                    XCTAssertTrue(hasInk, "Missing fountain ink at " + String(describing: probe) + " with width " + String(describing: width))
                }
            }
        }
    }

    private func traceLine(from start: CGPoint, with hold: PencilShapeHold) {
        for index in 1...15 {
            hold.move(to: CGPoint(x: start.x + CGFloat(index * 6), y: start.y + CGFloat(index % 2)))
        }
    }
}
