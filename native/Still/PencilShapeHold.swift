import PencilKit
import UIKit

/// Observes real Pencil samples alongside the ordinary freehand renderer.
/// Only a pause after a recognizable stroke switches the renderer to a shape.
@MainActor final class PencilShapeHold {
    private let holdDuration: TimeInterval
    private var wake: DispatchWorkItem?
    private var lastMotion: TimeInterval = 0
    private var points: [CGPoint] = []
    private var tip = CGPoint.zero
    private var pauseAnchor = CGPoint.zero
    private var unitsPerScreenPoint: CGFloat = 1
    private var shape: HeldInkShape?
    private var onSnap: (([CGPoint]) -> Void)?
    var isSnapped: Bool { shape != nil }

    init(holdDuration: TimeInterval = 0.45) { self.holdDuration = holdDuration }

    func begin(at point: CGPoint, in view: UIView, onSnap: @escaping ([CGPoint]) -> Void) {
        cancel()
        guard point.x.isFinite, point.y.isFinite else { return }
        if let window = view.window {
            let zero = view.convert(.zero as CGPoint, from: window)
            let unit = view.convert(CGPoint(x: 1, y: 0), from: window)
            let scale = hypot(unit.x - zero.x, unit.y - zero.y)
            unitsPerScreenPoint = scale > 0 && scale.isFinite ? scale : 1
        } else {
            unitsPerScreenPoint = 1
        }
        self.onSnap = onSnap
        points = [point]
        tip = point
        pauseAnchor = point
        lastMotion = CACurrentMediaTime()
    }

    func move(to point: CGPoint) {
        guard let onSnap, point.x.isFinite, point.y.isFinite, point != tip else { return }
        tip = point
        if let shape {
            onSnap(shape.points(at: point))
            return
        }
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) >= 0.65 * unitsPerScreenPoint {
            // A long handwriting stroke stays freehand; its cost must stay bounded.
            guard points.count < 4096 else { cancel(); return }
            points.append(point)
        }
        guard hypot(point.x - pauseAnchor.x, point.y - pauseAnchor.y) > 3 * unitsPerScreenPoint else { return }
        pauseAnchor = point
        lastMotion = CACurrentMediaTime()
        if wake == nil { schedule(after: holdDuration) }
    }

    private func schedule(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.checkPause() }
        wake = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func checkPause() {
        wake = nil
        guard let onSnap else { return }
        let remaining = holdDuration - (CACurrentMediaTime() - lastMotion)
        if remaining > 0 { schedule(after: remaining); return }
        if points.last != tip { points.append(tip) }
        guard let recognized = HeldInkShape.recognize(points, minimumSize: 18 * unitsPerScreenPoint) else { return }
        shape = recognized
        points.removeAll()
        onSnap(recognized.points(at: tip))
    }

    func finish(at point: CGPoint? = nil) -> [CGPoint]? {
        let endpoint = point.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil } ?? tip
        let result = shape?.points(at: endpoint)
        cancel()
        return result
    }

    func cancel() {
        wake?.cancel()
        wake = nil
        shape = nil
        points.removeAll()
        onSnap = nil
    }
}

enum HeldPencilInk {
    static func stroke(_ vertices: [CGPoint], ink: PKInk, diameter: CGFloat,
                       force: CGFloat = 0.5, azimuth: CGFloat = 0, altitude: CGFloat = .pi / 2) -> PKStroke? {
        guard let first = vertices.first, vertices.count >= 2, diameter.isFinite, diameter > 0 else { return nil }
        var controls: [PKStrokePoint] = []
        // The fountain renderer can paint a 1.5-point control entirely transparent.
        // Use a visible stamp and clip it to the exact outline the Pencil preview showed.
        let stampDiameter = ink.inkType == .fountainPen ? max(5, diameter + 2) : diameter
        let size = CGSize(width: stampDiameter, height: stampDiameter)
        func append(_ point: CGPoint) {
            controls.append(PKStrokePoint(location: point, timeOffset: Double(controls.count) / 240,
                size: size, opacity: 1, force: force, azimuth: azimuth, altitude: altitude))
        }
        append(first)
        for (a, b) in zip(vertices, vertices.dropFirst()) {
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return nil }
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = Int(min(2048, max(1, ceil(length / 4))))
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            // Repeated corner controls pin the PencilKit spline at a square or triangle vertex.
            if vertices.count <= 5 { append(b); append(b) }
        }
        let path = PKStrokePath(controlPoints: controls, creationDate: Date())
        if ink.inkType == .fountainPen {
            let centerline = CGMutablePath()
            centerline.addLines(between: vertices)
            let outline = centerline.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 1)
            return PKStroke(ink: ink, path: path, transform: .identity, mask: UIBezierPath(cgPath: outline))
        }
        return PKStroke(ink: ink, path: path)
    }
}

@MainActor final class HeldPencilPreview {
    let layer = CAShapeLayer()
    init() {
        layer.fillColor = nil
        layer.lineCap = .round
        layer.lineJoin = .round
    }
    func show(_ points: [CGPoint], in view: UIView, color: UIColor, width: CGFloat) {
        let path = CGMutablePath()
        path.addLines(between: points)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = view.bounds
        layer.strokeColor = color.cgColor
        layer.lineWidth = width
        layer.path = path
        CATransaction.commit()
    }
    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.path = nil
        CATransaction.commit()
    }
}
