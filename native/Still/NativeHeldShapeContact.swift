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
    private var soundPoint: CGPoint?
    private var soundTime: TimeInterval = 0
    private var tookOver = false
    private var canvas: NotebookCanvas? { view as? NotebookCanvas }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
        guard let canvas, let owner = other.view, owner.isDescendant(of: canvas),
              other !== canvas.drawingGestureRecognizer else { return false }
        return other is UILongPressGestureRecognizer
    }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard pencil == nil, let canvas, let tool = canvas.tool as? PKInkingTool,
              let touch = touches.first(where: { $0.type == .pencil }) else { return }
        // Claim menu long presses from Pencil-down, before either hold timer fires.
        // The drawing recognizer continues to receive the same stroke.
        state = .began
        pencil = touch
        self.tool = tool
        if tool.inkType == .fountainPen && UserDefaults.standard.bool(forKey: FountainPlayback.setting) {
            soundPoint = touch.preciseLocation(in: canvas.window)
            soundTime = touch.timestamp
            FountainPlayback.shared.begin()
        }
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
            if !tookOver {
                sampleNib(sample, in: canvas)
                if let previous = soundPoint, sample.timestamp > soundTime {
                    let point = sample.preciseLocation(in: canvas.window)
                    let dx = point.x - previous.x, dy = point.y - previous.y
                    let heading = atan2(dy, dx)
                    let sound = NibMotion(distance: hypot(dx, dy), elapsed: sample.timestamp - soundTime,
                                          force: pressure, tilt: altitude,
                                          acrossNib: sin(heading - sample.azimuthAngle(in: canvas.window)))
                    FountainPlayback.shared.source.updateLevel(sound.level, brightness: sound.brightness)
                    soundPoint = point
                    soundTime = sample.timestamp
                }
            }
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
            stopSound()
            tookOver = true
            canvas.drawingGestureRecognizer.isEnabled = false
            guard tookOver else { return }
            // Cancellation can finish a provisional stroke on some PencilKit versions.
            if canvas.drawing != baseline { canvas.drawing = baseline }
        }
        preview.show(points, in: canvas, color: tool.color, width: tool.width)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pencil, touches.contains(pencil), let canvas else { return }
        finishContact(at: pencil.preciseLocation(in: canvas))
        state = .ended
    }

    private func finishContact(at endpoint: CGPoint? = nil) {
        let points = hold.finish(at: endpoint)
        var stroke: PKStroke?
        if let points, let tool {
            stroke = HeldPencilInk.stroke(points, ink: PKInk(tool.inkType, color: tool.color),
                diameter: tool.width, force: pressure, azimuth: azimuth, altitude: altitude)
        }
        finish(with: stroke)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pencil, touches.contains(pencil) else { return }
        finishContact()
        state = state == .possible ? .failed : .cancelled
    }
    override func reset() {
        super.reset()
        finishContact()
    }
    func cancelTracking() { finish(with: nil) }

    private func stopSound() {
        if soundPoint != nil {
            soundPoint = nil
            FountainPlayback.shared.end()
        }
    }

    private func finish(with stroke: PKStroke?) {
        stopSound()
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
