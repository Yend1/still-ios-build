import SwiftUI
import PencilKit

/// Shapes remain ordinary PencilKit strokes, including after a save or export.
enum ShapeInk {
    static func segments(tool: InkTool, from start: CGPoint, to end: CGPoint, canvasSize: CGSize = PageGeometry.legacy.size) -> [[CGPoint]] {
        guard tool.isShape, start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return [] }
        guard canvasSize.width.isFinite, canvasSize.height.isFinite, canvasSize.width > 0, canvasSize.height > 0 else { return [] }
        let a = clamp(start, to: canvasSize), b = clamp(end, to: canvasSize)
        guard hypot(b.x - a.x, b.y - a.y) >= 3 else { return [] }
        if tool == .line { return [line(a, b)] }
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard rect.width >= 3, rect.height >= 3 else { return [] }
        if tool == .rectangle {
            let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
            // Independent, sampled edges prevent a spline from rounding the corners.
            return (0..<4).map { line(corners[$0], corners[($0 + 1) % 4]) }
        }
        let count = 128
        return [(0...count).map { index in
            let angle = CGFloat(index) / CGFloat(count) * 2 * .pi
            return CGPoint(x: rect.midX + cos(angle) * rect.width / 2, y: rect.midY + sin(angle) * rect.height / 2)
        }]
    }

    static func drawing(tool: InkTool, from start: CGPoint, to end: CGPoint, color: UIColor, width: CGFloat, canvasSize: CGSize = PageGeometry.legacy.size) -> PKDrawing {
        guard width.isFinite, width > 0 else { return PKDrawing() }
        let width = min(width, 30)
        let strokes = segments(tool: tool, from: start, to: end, canvasSize: canvasSize).map { locations in
            let points = locations.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) / 120, size: CGSize(width: width, height: width), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: PKInk(.monoline, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        return PKDrawing(strokes: strokes)
    }

    private static func clamp(_ point: CGPoint, to size: CGSize) -> CGPoint {
        CGPoint(x: min(size.width, max(0, point.x)), y: min(size.height, max(0, point.y)))
    }
    private static func line(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let steps = max(2, Int(ceil(hypot(b.x - a.x, b.y - a.y) / 4)))
        return (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }
}

struct ShapeSurface: UIViewRepresentable {
    let identity: String
    let tool: InkTool
    let color: String
    let width: CGFloat
    let enabled: Bool
    let commit: (PKDrawing) -> Void
    let writingChanged: (Bool) -> Void

    func makeUIView(context: Context) -> ShapeInputView { ShapeInputView() }
    func updateUIView(_ view: ShapeInputView, context: Context) {
        if view.identity != identity || view.tool != tool || view.colorHex != color || view.lineWidth != width || !enabled { view.cancelStroke() }
        view.identity = identity; view.tool = tool; view.colorHex = color
        view.lineWidth = width
        view.isUserInteractionEnabled = enabled
        view.commit = commit
        view.writingChanged = writingChanged
    }
}

final class ShapeInputView: UIView {
    var identity = ""
    var tool = InkTool.line
    var colorHex = "#292B27"
    var lineWidth: CGFloat = 2.5
    var commit: ((PKDrawing) -> Void)?
    var writingChanged: ((Bool) -> Void)?
    private var trackedTouch: UITouch?
    private var start: CGPoint?
    private let preview = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear; isOpaque = false; isMultipleTouchEnabled = true
        preview.fillColor = UIColor.clear.cgColor
        preview.lineCap = .round; preview.lineJoin = .round
        layer.addSublayer(preview)
        accessibilityLabel = "Drag to draw a shape"
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    override func layoutSubviews() { super.layoutSubviews(); preview.frame = bounds }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard trackedTouch == nil, let touch = touches.first(where: { $0.type == .pencil }) else { return }
        trackedTouch = touch
        begin(at: touch.paperLocation(in: self))
    }
    func begin(at point: CGPoint) {
        start = point
        updatePreview(to: point)
        writingChanged?(true)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        updatePreview(to: touch.paperLocation(in: self))
    }
    func updatePreview(to point: CGPoint) {
        guard let start else { return }
        let path = CGMutablePath()
        for segment in ShapeInk.segments(tool: tool, from: start, to: point, canvasSize: bounds.size) {
            guard let first = segment.first else { continue }
            path.move(to: first); for point in segment.dropFirst() { path.addLine(to: point) }
        }
        if path.isEmpty {
            path.move(to: start)
            path.addLine(to: point == start ? CGPoint(x: point.x + 0.01, y: point.y) : point)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        preview.path = path; preview.strokeColor = UIColor(hex: colorHex).cgColor; preview.lineWidth = lineWidth
        CATransaction.commit()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        finish(at: touch.paperLocation(in: self))
    }
    func finish(at point: CGPoint) {
        guard let start else { return }
        let drawing = ShapeInk.drawing(tool: tool, from: start, to: point, color: UIColor(hex: colorHex), width: lineWidth, canvasSize: bounds.size)
        cancelStroke()
        if !drawing.strokes.isEmpty { commit?(drawing) }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let trackedTouch, touches.contains(trackedTouch) else { return }
        cancelStroke()
    }
    func cancelStroke() {
        let wasWriting = start != nil
        trackedTouch = nil; start = nil
        CATransaction.begin(); CATransaction.setDisableActions(true); preview.path = nil; CATransaction.commit()
        if wasWriting { writingChanged?(false) }
    }
}
