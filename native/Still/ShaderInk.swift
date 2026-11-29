import Foundation
import CoreGraphics

/// Sweep the measured page-aligned nib along a pressure-free touch path.
final class ShaderInk {
    private static let nominalOpacity: CGFloat = 60.0 / 255.0
    private let id = UUID()
    private let width: CGFloat
    private let color: ReferenceFineliner.RGB
    private let opacity: CGFloat
    private let nib: [CGPoint]
    private let outlines = CGMutablePath()
    private var last: CGPoint
    private var preview: ReferenceFineliner.Stroke?
    private var needsUpdate = false

    init?(start: CGPoint, width: CGFloat, color: ReferenceFineliner.RGB, density: Double) {
        guard Self.validPoint(start), width.isFinite, (0.01...4096).contains(width), density.isFinite, color.isValid
        else { return nil }
        self.last = start
        self.width = width
        self.color = color
        opacity = Self.nominalOpacity * CGFloat(InkTool.validDensitySetting(density))
        let r = width / 2
        let flat = r / 4
        nib = [CGPoint(x: -r, y: -flat), CGPoint(x: -flat, y: -r),
               CGPoint(x: flat, y: -r), CGPoint(x: r, y: -flat),
               CGPoint(x: r, y: flat), CGPoint(x: flat, y: r),
               CGPoint(x: -flat, y: r), CGPoint(x: -r, y: flat)]
        preview = ReferenceFineliner.Stroke(id: id, points: [], width: width, color: color,
                                            contours: [nib.map { CGPoint(x: start.x + $0.x, y: start.y + $0.y) }],
                                            darkenOpacity: opacity)
    }

    func append(_ end: CGPoint) {
        guard end != last, Self.validPoint(end) else { return }
        let corners = [last, end].flatMap { center in
            nib.map { CGPoint(x: center.x + $0.x, y: center.y + $0.y) }
        }
        outlines.addLines(between: Self.convexOutline(corners))
        outlines.closeSubpath()
        last = end
        needsUpdate = true
    }

    func stroke() -> ReferenceFineliner.Stroke? {
        guard needsUpdate else { return preview }
        needsUpdate = false
        // Each segment is wound in the same direction. Normalize their union
        // so a self-crossing stroke shades once and keeps any enclosed holes.
        let rings = Self.straightRings(outlines.normalized(using: .winding))
        let result = ReferenceFineliner.Stroke(id: id, points: [], width: width, color: color,
                                             contours: rings, darkenOpacity: opacity)
        preview = result.isValid ? result : nil
        return preview
    }

    /// The moving nib can fill its raw, consistently wound sweep directly.
    /// Polygon union is only needed once when saving editable contours.
    func drawPreview(in context: CGContext, layerOpacity: CGFloat) {
        context.saveGState(); defer { context.restoreGState() }
        context.setBlendMode(.darken)
        context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: opacity * layerOpacity)
        context.beginPath()
        if outlines.isEmpty {
            context.addLines(between: nib.map { CGPoint(x: last.x + $0.x, y: last.y + $0.y) })
            context.closePath()
        } else {
            context.addPath(outlines)
        }
        context.fillPath()
    }

    private static func validPoint(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && abs(point.x) <= 100_000 && abs(point.y) <= 100_000
    }

    private static func convexOutline(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func half<S: Sequence>(_ points: S) -> [CGPoint] where S.Element == CGPoint {
            var result: [CGPoint] = []
            for point in points {
                while result.count >= 2 {
                    let a = result[result.count - 2], b = result[result.count - 1]
                    if (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x) > 0 { break }
                    result.removeLast()
                }
                result.append(point)
            }
            return result
        }
        return Array(half(sorted).dropLast()) + Array(half(sorted.reversed()).dropLast())
    }

    private static func straightRings(_ path: CGPath) -> [[CGPoint]] {
        var rings: [[CGPoint]] = []
        var current: [CGPoint] = []
        var hasCurves = false
        func appendRing() {
            if current.count > 1 && current.first == current.last { current.removeLast() }
            if current.count >= 3 { rings.append(current) }
            current = []
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                appendRing()
                current = [element.points[0]]
            case .addLineToPoint: current.append(element.points[0])
            case .closeSubpath: appendRing()
            default: hasCurves = true
            }
        }
        appendRing()
        return hasCurves ? [] : rings
    }
}
