import PencilKit
import UIKit

/// New ballpoint writing uses a round nib. Pressure-capable Pencils can vary
/// its width slightly. Speed gives the USB-C Pencil a small, independent
/// response without treating a faster stroke as a pressure measurement.
struct BallpointStroke {
    let width: CGFloat
    let color: UIColor
    let startTime: TimeInterval
    private(set) var points: [PKStrokePoint] = []
    private var smoothedSpeed: CGFloat = 0

    static func normalizedPressure(force: CGFloat, maximum: CGFloat) -> CGFloat? {
        guard maximum.isFinite, maximum > 0, force.isFinite, force >= 0,
              !(force == 1 && maximum == 1) else { return nil }
        return min(1, force / maximum)
    }

    init(width: CGFloat, color: UIColor, startTime: TimeInterval) {
        self.width = width
        self.color = color
        self.startTime = startTime
    }

    mutating func append(at point: CGPoint, time: TimeInterval, pressure: CGFloat?,
                         azimuth: CGFloat, altitude: CGFloat) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite, time >= startTime else { return }
        let elapsed = time - startTime
        if let last = points.last {
            let distance = hypot(point.x - last.location.x, point.y - last.location.y)
            guard distance >= 0.05, elapsed >= last.timeOffset else { return }
            let dt = max(1.0 / 240, elapsed - last.timeOffset)
            let speed = min(1800, distance / CGFloat(dt))
            let weight = CGFloat(1 - exp(-dt / 0.035))
            smoothedSpeed += (speed - smoothedSpeed) * weight
        }
        let force = pressure.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        let pressureFactor = force.map { 0.88 + 0.24 * $0 } ?? 1
        let speedFactor = 1 - 0.10 * min(1, smoothedSpeed / 900)
        let diameter = width * pressureFactor * speedFactor
        points.append(PKStrokePoint(location: point, timeOffset: elapsed,
            size: CGSize(width: diameter, height: diameter), opacity: 1, force: force ?? 0.5,
            azimuth: azimuth.isFinite ? azimuth : 0, altitude: altitude.isFinite ? altitude : .pi / 2))
    }

    func stroke() -> PKStroke? {
        guard let first = points.first else { return nil }
        var path = points
        if path.count == 1 {
            // A stationary Pencil tap needs a short path to render in PencilKit.
            path.append(PKStrokePoint(location: CGPoint(x: first.location.x + 0.01, y: first.location.y),
                timeOffset: first.timeOffset + 0.001, size: first.size, opacity: first.opacity,
                force: first.force, azimuth: first.azimuth, altitude: first.altitude))
        }
        // PencilKit's pen particle size includes a transparent border. In the
        // 2x calibrated swatch, a 1.7 pt particle left essentially no ink and
        // a 3.1 pt particle deposited a 2.25 pt line. The preview and picker
        // both express the deposited diameter, so convert only at archive time.
        let particles = path.map { point in
            let diameter = Self.particleDiameter(for: point.size.width)
            return PKStrokePoint(location: point.location, timeOffset: point.timeOffset,
                size: CGSize(width: diameter, height: diameter), opacity: point.opacity, force: point.force,
                azimuth: point.azimuth, altitude: point.altitude)
        }
        return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: particles, creationDate: Date()))
    }

    static func particleDiameter(for lineWidth: CGFloat) -> CGFloat { 1.7 + 0.65 * lineWidth }
}

@MainActor final class BallpointCanvas: UIView {
    var width: CGFloat = 1.75
    var color = UIColor.black
    var begin: (() -> Bool)?
    var commit: ((PKStroke) -> Void)?
    var end: (() -> Void)?
    private var pencil: UITouch?
    private var draft: BallpointStroke?
    private let preview = CALayer()
    private let hold = PencilShapeHold()
    private let shapePreview = HeldPencilPreview()
    private var chunk: CAShapeLayer?
    private var outline = CGMutablePath()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isMultipleTouchEnabled = true
        isHidden = true
        preview.allowsGroupOpacity = true
        layer.addSublayer(preview)
        layer.addSublayer(shapePreview.layer)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic input") }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        CATransaction.commit()
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pencil == nil, let touch = touches.first(where: { $0.type == .pencil }), beginStroke(time: touch.timestamp) else { return }
        pencil = touch
        hold.begin(at: touch.preciseLocation(in: self), in: self) { [weak self] points in
            guard let self, let draft = self.draft else { return }
            self.preview.isHidden = true
            self.shapePreview.show(points, in: self, color: draft.color, width: draft.width)
        }
        append(touch)
    }
    func beginStroke(time: TimeInterval) -> Bool {
        guard draft == nil, begin?() == true else { return false }
        draft = BallpointStroke(width: width, color: color, startTime: time)
        preview.opacity = Float(color.cgColor.alpha)
        return true
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        for sample in event?.coalescedTouches(for: pencil) ?? [pencil] { append(sample) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        for sample in event?.coalescedTouches(for: pencil) ?? [pencil] { append(sample) }
        finishContact(at: pencil.preciseLocation(in: self))
    }

    private func finishContact(at endpoint: CGPoint? = nil) {
        if let points = hold.finish(at: endpoint), let draft {
            let stroke = HeldPencilInk.stroke(points, ink: PKInk(.pen, color: draft.color),
                diameter: BallpointStroke.particleDiameter(for: draft.width))
            finish(with: stroke)
        } else {
            finish()
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        finishContact()
    }

    private func append(_ touch: UITouch) {
        hold.move(to: touch.preciseLocation(in: self))
        guard !hold.isSnapped else { return }
        append(at: touch.location(in: self), time: touch.timestamp,
               pressure: BallpointStroke.normalizedPressure(force: touch.force, maximum: touch.maximumPossibleForce),
               azimuth: touch.azimuthAngle(in: self), altitude: touch.altitudeAngle)
    }
    func append(at location: CGPoint, time: TimeInterval, pressure: CGFloat?, azimuth: CGFloat, altitude: CGFloat) {
        let last = draft?.points.last
        let count = draft?.points.count ?? 0
        draft?.append(at: location, time: time, pressure: pressure, azimuth: azimuth, altitude: altitude)
        guard draft?.points.count != count, let point = draft?.points.last else { return }

        // Keep each preview path small so live feedback costs the same at the
        // end of a long line. Group opacity keeps joins even at low ink density.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if count % 96 == 0 {
            let segment = CAShapeLayer()
            segment.frame = bounds
            segment.fillColor = color.withAlphaComponent(1).cgColor
            preview.addSublayer(segment)
            chunk = segment
            outline = CGMutablePath()
        }
        let line = CGMutablePath()
        line.move(to: last?.location ?? CGPoint(x: point.location.x - 0.01, y: point.location.y))
        line.addLine(to: point.location)
        let diameter = ((last?.size.width ?? point.size.width) + point.size.width) / 2
        outline.addPath(line.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 1))
        chunk?.path = outline.copy()
        CATransaction.commit()
    }

    func finish() {
        // Explicit teardown discards a pending shape when its layer or tool changes.
        finish(with: hold.isSnapped ? nil : draft?.stroke())
    }

    private func finish(with stroke: PKStroke?) {
        guard draft != nil else { return }
        hold.cancel()
        self.draft = nil
        pencil = nil
        if let stroke { commit?(stroke) }
        preview.sublayers?.forEach { $0.removeFromSuperlayer() }
        preview.isHidden = false
        shapePreview.clear()
        chunk = nil
        outline = CGMutablePath()
        end?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finish() }
    }
}

