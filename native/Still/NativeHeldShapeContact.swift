import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Tracks the same Pencil as PencilKit, without delaying or claiming touches.
/// PencilKit owns normal strokes. Only a recognized hold cancels its draft.
@MainActor final class NativeHeldShapeContact: UIGestureRecognizer {
    let preview = HeldPencilPreview()
    var canTakeOver: (() -> Bool)?
    var didFinish: ((PKStroke?, PKDrawing) -> Void)?
    private let hold = PencilShapeHold()
    private var pencil: UITouch?
    private var baseline: PKDrawing?
    private var tool: PKInkingTool?
    private var pressure: CGFloat = 0.5
    private var azimuth: CGFloat = 0
    private var altitude: CGFloat = .pi / 2
    private var tookOver = false
    private var canvas: NotebookCanvas? { view as? NotebookCanvas }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard pencil == nil, let canvas, let tool = canvas.tool as? PKInkingTool,
              let touch = touches.first(where: { $0.type == .pencil }) else { return }
        pencil = touch
        self.tool = tool
        pressure = 0.5
        baseline = canvas.drawing
        sampleNib(touch, in: canvas)
        hold.begin(at: touch.preciseLocation(in: canvas), in: canvas) { [weak self] points in
            self?.show(points)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pencil, touches.contains(pencil), let canvas else { return }
        for sample in event.coalescedTouches(for: pencil) ?? [pencil] {
            if !tookOver { sampleNib(sample, in: canvas) }
            hold.move(to: sample.preciseLocation(in: canvas))
        }
    }

    private func sampleNib(_ touch: UITouch, in canvas: NotebookCanvas) {
        if let value = BallpointStroke.normalizedPressure(force: touch.force, maximum: touch.maximumPossibleForce), value > 0 {
            pressure = value
        }
        let angle = touch.azimuthAngle(in: canvas)
        azimuth = angle.isFinite ? angle : 0
        altitude = touch.altitudeAngle.isFinite ? touch.altitudeAngle : .pi / 2
    }

    private func show(_ points: [CGPoint]) {
        guard let canvas, let baseline, let tool else { return }
        if !tookOver {
            guard canTakeOver?() == true else { hold.cancel(); return }
            tookOver = true
            canvas.drawingGestureRecognizer.isEnabled = false
            // Cancellation can finish a provisional stroke on some PencilKit versions.
            if canvas.drawing != baseline { canvas.drawing = baseline }
        }
        preview.show(points, in: canvas, color: tool.color, width: tool.width)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pencil, touches.contains(pencil), let canvas else { return }
        let points = hold.finish(at: pencil.preciseLocation(in: canvas))
        var stroke: PKStroke?
        if let points, let tool {
            stroke = HeldPencilInk.stroke(points, ink: PKInk(tool.inkType, color: tool.color),
                diameter: tool.width, force: pressure, azimuth: azimuth, altitude: altitude)
        }
        finish(with: stroke)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelTracking()
        state = .failed
    }
    override func reset() {
        super.reset()
        cancelTracking()
    }
    func cancelTracking() { finish(with: nil) }

    private func finish(with stroke: PKStroke?) {
        let shouldFinish = tookOver
        let original = baseline
        tookOver = false
        hold.cancel()
        pencil = nil
        baseline = nil
        tool = nil
        guard shouldFinish, let original else { return }
        didFinish?(stroke, original)
        preview.clear()
        canvas?.drawingGestureRecognizer.isEnabled = true
    }
}
