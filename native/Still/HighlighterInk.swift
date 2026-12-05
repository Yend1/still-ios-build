import Foundation
import CoreGraphics
import PencilKit

/// Page coordinates, never viewport coordinates. Measured source attributes can
/// remain verbatim in originalRecord for qualified imported strokes.
struct HighlighterStroke: Identifiable, Codable, Equatable {
    struct RenderBasis: Codable, Equatable {
        var points: [CGPoint]
        var width: CGFloat
        var scale: CGFloat = 1
        var offset: CGPoint = .zero
        var transform: CGAffineTransform { CGAffineTransform(a: scale,b: 0,c: 0,d: scale,tx: offset.x,ty: offset.y) }
        func matches(points current: [CGPoint], width currentWidth: CGFloat) -> Bool {
            guard scale.isFinite, scale > 0, width.isFinite, width > 0, width <= 4096,
                  offset.x.isFinite, offset.y.isFinite, points.count == current.count else { return false }
            func equal(_ a: CGFloat,_ b: CGFloat, magnitude: CGFloat = 1) -> Bool {
                a.isFinite && b.isFinite && abs(a-b) <= 16*CGFloat.ulpOfOne*max(magnitude,abs(a),abs(b))
            }
            guard equal(width*scale,currentWidth) else { return false }
            return zip(points,current).allSatisfy { source,target in
                source.x.isFinite && source.y.isFinite && abs(source.x) <= 100000 && abs(source.y) <= 100000
                    && equal(source.x*scale+offset.x,target.x,magnitude: max(1,abs(source.x*scale),abs(offset.x)))
                    && equal(source.y*scale+offset.y,target.y,magnitude: max(1,abs(source.y*scale),abs(offset.y)))
            }
        }
    }
    var id = UUID()
    var points: [CGPoint]
    var width: CGFloat
    var color: ReferenceHighlighter.RGB
    var originalRecord: Data? = nil
    // Retain the original drawing commands as well as editable page coordinates.
    // Baking a fractional canvas scale into every point can change edge pixels.
    var renderBasis: RenderBasis? = nil
    var eraseMasks: [[CGPoint]]? = nil

    var isValid: Bool {
        (2...100_000).contains(points.count) && width.isFinite && width > 0 && width <= 4096
            && points.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 100000 && abs($0.y) <= 100000 }
            && (originalRecord?.count ?? 0) <= 8 * 1024 * 1024
            && InkRegion.valid(eraseMasks)
            && (renderBasis?.matches(points: points,width: width) ?? true)
    }
    var renderStroke: ReferenceHighlighter.Stroke {
        if let basis = renderBasis {
            return .init(points: basis.points,width: basis.width,color: color,transform: basis.transform, eraseMasks: eraseMasks)
        }
        return .init(points: points,width: width,color: color,eraseMasks: eraseMasks)
    }
    var bounds: CGRect {
        guard let first = points.first else { return .null }
        return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            .insetBy(dx: -width/2, dy: -width/2)
    }
    func moved(by delta: CGSize) -> HighlighterStroke {
        var result = self
        result.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
        result.eraseMasks = eraseMasks?.map { $0.map { point in
            CGPoint(x: point.x + delta.width, y: point.y + delta.height)
        } }
        if var basis = renderBasis {
            basis.offset.x += delta.width; basis.offset.y += delta.height
            result.renderBasis = basis
        }
        return result
    }
    func scaled(by factor: CGFloat, around center: CGPoint) -> HighlighterStroke {
        guard factor != 1 else { return self }
        var result = self
        result.points = points.map { CGPoint(x: center.x + ($0.x-center.x)*factor, y: center.y + ($0.y-center.y)*factor) }
        result.eraseMasks = eraseMasks?.map { $0.map { point in
            CGPoint(x: center.x + (point.x-center.x)*factor, y: center.y + (point.y-center.y)*factor)
        } }
        result.width *= factor
        var basis = renderBasis ?? RenderBasis(points: points,width: width)
        basis.scale *= factor
        basis.offset = CGPoint(x: center.x+(basis.offset.x-center.x)*factor,
                               y: center.y+(basis.offset.y-center.y)*factor)
        result.renderBasis = basis
        return result
    }
}

enum HighlighterError: LocalizedError {
    case invalid, layerLimit
    var errorDescription: String? {
        switch self {
        case .invalid: return "This layer contains unsupported or damaged ink. The original data has been preserved."
        case .layerLimit: return "This page already has 100 layers. Choose an existing layer or another page."
        }
    }
}

extension InkLayer {
    var isHighlighter: Bool { highlights != nil }
    var isFineliner: Bool { fineliners != nil }
    var isVectorInk: Bool { isHighlighter || isFineliner }
    var isEmpty: Bool { highlights?.isEmpty ?? fineliners?.isEmpty ?? drawing.strokes.isEmpty }
    var inkBounds: CGRect {
        if let highlights { return highlights.reduce(CGRect.null) { $0.union($1.bounds) } }
        if let fineliners { return fineliners.reduce(CGRect.null) { $0.union($1.bounds) } }
        return drawing.bounds
    }
    func accepts(_ tool: InkTool) -> Bool {
        if tool == .eraser || tool == .lasso { return true }
        if isFineliner { return tool.usesFinelinerLayer }
        if isHighlighter { return tool == .highlighter }
        // Existing PencilKit fineliner drawings stay in their original engine.
        // An empty layer can adopt direct fineliner input without conversion.
        return tool != .highlighter && tool != .shader && !(tool == .monoline && isEmpty)
    }
    func validateInk() throws {
        if let blocks = textBlocks {
            guard blocks.count <= 10000, Set(blocks.map(\.id)).count == blocks.count,
                  blocks.allSatisfy(\.valid) else { throw HighlighterError.invalid }
        }
        guard opacity.isFinite, (0...1).contains(opacity) else { throw HighlighterError.invalid }
        guard highlights == nil || fineliners == nil else { throw HighlighterError.invalid }
        if let strokes = fineliners {
            guard data.isEmpty, inkTypes == nil, strokes.count <= 100_000,
                  Set(strokes.map(\.id)).count == strokes.count else { throw HighlighterError.invalid }
            var points = 0
            for stroke in strokes {
                guard stroke.isValid, stroke.pointCount <= 1_000_000-points else { throw HighlighterError.invalid }
                points += stroke.pointCount
            }
        } else if let strokes = highlights {
            guard data.isEmpty, inkTypes == nil, strokes.count <= 100_000, Set(strokes.map(\.id)).count == strokes.count else { throw HighlighterError.invalid }
            var points = 0
            for stroke in strokes {
                guard stroke.isValid, stroke.points.count <= 1_000_000-points else { throw HighlighterError.invalid }
                points += stroke.points.count
            }
        } else { try validateNativeInk() }
    }
}

extension NotePage {
    var usesOriginalDarkenBackdrop: Bool {
        referenceArtwork == nil && pdf != nil && originalTemplateVisible != false && layers.contains { layer in
            layer.belowText == true && (layer.isHighlighter || layer.fineliners?.contains { $0.darkenOpacity != nil } == true)
        }
    }
    var hasHighlighter: Bool { layers.contains(where: \.isHighlighter) }
    var hasFineliner: Bool { layers.contains(where: \.isFineliner) }
    // Preserved PDF ink can contain Darken groups even when no native highlight
    // layer was translated. Placed copies must blend with the destination page.
    var requiresInkCompositing: Bool {
        let placements = quickNotes ?? []
        // Typed page text sits above placed notes in the exported layer stack.
        return hasHighlighter || hasFineliner || layers.contains { $0.belowText == true }
            || (!text.isEmpty && !placements.isEmpty) || placements.contains {
                $0.content.hasHighlighter || $0.content.hasFineliner || $0.content.referenceArtwork?.showsInk == true
        }
    }

    /// A layer has one ink engine. Changing engines inserts immediately above
    /// the selected layer, keeping old writing and stacking order unchanged.
    mutating func writingLayer(for tool: InkTool, selected id: UUID?) throws -> UUID {
        guard let index = layers.firstIndex(where: { $0.id == id }) ?? layers.indices.first else { throw HighlighterError.invalid }
        let current = layers[index]
        guard !current.locked, current.visible else { return current.id }
        if current.accepts(tool) { return current.id }
        if current.isEmpty {
            layers[index].data = Data()
            layers[index].highlights = tool == .highlighter ? [] : nil
            layers[index].fineliners = tool.usesFinelinerLayer ? [] : nil
            return current.id
        }
        guard layers.count < 100 else { throw HighlighterError.layerLimit }
        let fresh = InkLayer(name: tool == .highlighter ? "Highlights" : "Ink",
                             highlights: tool == .highlighter ? [] : nil, fineliners: tool.usesFinelinerLayer ? [] : nil)
        layers.insert(fresh, at: index+1)
        return fresh.id
    }
}

protocol PolylineInk {
    var points: [CGPoint] { get }
    var width: CGFloat { get }
}
extension HighlighterStroke: PolylineInk {}
extension ReferenceFineliner.Stroke: PolylineInk {}

enum HighlighterSelection {
    static func distance(_ p: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x-a.x, dy = b.y-a.y, length = dx*dx+dy*dy
        if length == 0 { return hypot(p.x-a.x, p.y-a.y) }
        let t = min(1, max(0, ((p.x-a.x)*dx+(p.y-a.y)*dy)/length))
        return hypot(p.x-a.x-t*dx, p.y-a.y-t*dy)
    }
    private static func crosses(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat { (q.x-p.x)*(r.y-p.y)-(q.y-p.y)*(r.x-p.x) }
        let ab = CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y)).insetBy(dx: -0.00001, dy: -0.00001)
        let cd = CGRect(x: min(c.x,d.x), y: min(c.y,d.y), width: abs(c.x-d.x), height: abs(c.y-d.y)).insetBy(dx: -0.00001, dy: -0.00001)
        return ab.intersects(cd) && side(a,b,c)*side(a,b,d) <= 0 && side(c,d,a)*side(c,d,b) <= 0
    }
    static func hit(_ stroke: ReferenceFineliner.Stroke, from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
        guard let filledPath = stroke.filledPath else { return hitPolyline(stroke, from: a, to: b, radius: radius) }
        let area: CGPath
        if a == b {
            area = CGPath(ellipseIn: CGRect(x: a.x - radius, y: a.y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
        } else {
            let line = CGMutablePath()
            line.addLines(between: [a, b])
            area = line.copy(strokingWithWidth: 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 4)
        }
        return stroke.bounds.intersects(area.boundingBoxOfPath)
            && InkRegion.excluding(stroke.eraseMasks ?? [], from: filledPath).intersects(area, using: .evenOdd)
    }

    static func hit<T: PolylineInk>(_ stroke: T, from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
        hitPolyline(stroke, from: a, to: b, radius: radius)
    }

    private static func hitPolyline<T: PolylineInk>(_ stroke: T, from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
        let distance = radius + stroke.width/2
        if stroke.points.count == 1, let point = stroke.points.first {
            return self.distance(point, from: a, to: b) <= distance
        }
        for (p,q) in zip(stroke.points,stroke.points.dropFirst()) {
            if crosses(a,b,p,q) || min(self.distance(p,from:a,to:b), self.distance(q,from:a,to:b),
                                       self.distance(a,from:p,to:q), self.distance(b,from:p,to:q)) <= distance { return true }
        }
        return false
    }
    static func enclosed<T: PolylineInk>(_ stroke: T, by polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        let path = CGMutablePath(); path.addLines(between: polygon); path.closeSubpath()
        if stroke.points.contains(where: { path.contains($0, using: .evenOdd) }) { return true }
        let edges = zip(polygon, Array(polygon.dropFirst()) + [polygon[0]])
        return edges.contains { a,b in zip(stroke.points,stroke.points.dropFirst()).contains { crosses(a,b,$0,$1) } }
    }
}
