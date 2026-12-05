import PencilKit
import SwiftUI

protocol AreaMaskedStroke {
    var id: UUID { get set }
    var points: [CGPoint] { get set }
    var width: CGFloat { get set }
    var bounds: CGRect { get }
    var eraseMasks: [[CGPoint]]? { get set }
    static var cap: CGLineCap { get }
    static var join: CGLineJoin { get }
    var filledPath: CGPath? { get }
    mutating func transformGeometry(by transform: CGAffineTransform)
}

extension ReferenceFineliner.Stroke: AreaMaskedStroke {
    static var cap: CGLineCap { .round }
    static var join: CGLineJoin { .round }
}

extension HighlighterStroke: AreaMaskedStroke {
    static var cap: CGLineCap { .butt }
    static var join: CGLineJoin { .bevel }
    var filledPath: CGPath? { nil }
    mutating func transformGeometry(by transform: CGAffineTransform) {
        points = points.map { $0.applying(transform) }
        renderBasis = nil
    }
}

enum InkRegion {
    static let maxPoints = 2048
    static let maxMasks = 64

    static func valid(_ polygons: [[CGPoint]]?) -> Bool {
        guard let polygons else { return true }
        return polygons.count <= maxMasks && polygons.allSatisfy { points in
            (3...maxPoints).contains(points.count) && points.allSatisfy {
                $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 100_000 && abs($0.y) <= 100_000
            }
        }
    }

    static func path(_ points: [CGPoint]) -> CGPath {
        let result = CGMutablePath()
        if let start = points.first {
            result.move(to: start)
            for point in points.dropFirst() { result.addLine(to: point) }
            result.closeSubpath()
        }
        return result
    }

    static func excluding(_ polygons: [[CGPoint]], from initial: CGPath) -> CGPath {
        polygons.reduce(initial) { visible, polygon in
            visible.subtracting(path(polygon), using: .evenOdd)
        }
    }

    static func clip(_ context: CGContext, page: CGRect, masks: [[CGPoint]]?) {
        guard let masks, !masks.isEmpty else { return }
        let visible = excluding(masks, from: CGPath(rect: page, transform: nil))
        if visible.isEmpty { context.clip(to: .zero) }
        else {
            context.beginPath()
            context.addPath(visible)
            context.clip(using: .evenOdd)
        }
    }

    static func silhouette<S: AreaMaskedStroke>(_ stroke: S) -> CGPath {
        if let filledPath = stroke.filledPath { return filledPath }
        if stroke.points.count == 1 { return CGPath(ellipseIn: stroke.bounds, transform: nil) }
        let line = CGMutablePath()
        line.addLines(between: stroke.points)
        return line.copy(strokingWithWidth: stroke.width, lineCap: S.cap, lineJoin: S.join, miterLimit: 4)
    }

    static func eraserFootprint(from start: CGPoint, to end: CGPoint, radius: CGFloat) -> [CGPoint] {
        let angle = atan2(end.y - start.y, end.x - start.x)
        var points: [CGPoint] = []
        for (center, base) in [(end, angle - .pi / 2), (start, angle + .pi / 2)] {
            for step in 0...10 {
                let a = base + .pi * CGFloat(step) / 10
                points.append(CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a)))
            }
        }
        return points
    }

    // Adjacent samples normally make one filled outline. Keep holes or disjoint
    // regions as separate masks so looping the eraser never fills the loop.
    private static func mergedOutline(_ first: [CGPoint], _ second: CGPath) -> [CGPoint]? {
        let combined = path(first).union(second, using: .evenOdd)
        var points: [CGPoint] = []
        var contours = 0
        var linear = true
        combined.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint:
                contours += 1
                points.append(element.pointee.points[0])
            case .addLineToPoint: points.append(element.pointee.points[0])
            case .closeSubpath: break
            default: linear = false
            }
        }
        return contours == 1 && linear && (3...maxPoints).contains(points.count) ? points : nil
    }

    static func drawEraserCursor(in context: CGContext, center: CGPoint, radius: CGFloat) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(3)
        context.setStrokeColor(UIColor.white.cgColor)
        context.strokeEllipse(in: rect)
        context.setLineWidth(1.4)
        context.setStrokeColor(UIColor.darkGray.cgColor)
        context.strokeEllipse(in: rect)
    }

    static func erased<S: AreaMaskedStroke>(_ strokes: [S], polygon: [CGPoint], mergeAdjacent: Bool = false) throws -> [S] {
        let area = path(polygon)
        let bounds = area.boundingBoxOfPath
        return try strokes.compactMap { original -> S? in
            guard original.bounds.intersects(bounds) else { return original }
            let drawn = excluding(original.eraseMasks ?? [], from: silhouette(original))
            guard drawn.intersects(area, using: .evenOdd) else { return original }
            if drawn.subtracting(area, using: .evenOdd).isEmpty { return nil }
            var stroke = original
            var masks = original.eraseMasks ?? []
            if mergeAdjacent, let last = masks.last, let merged = mergedOutline(last, area) {
                masks[masks.count - 1] = merged
            } else { masks.append(polygon) }
            stroke.eraseMasks = masks
            guard valid(stroke.eraseMasks) else { throw HighlighterError.invalid }
            return stroke
        }
    }

    static func erased(_ drawing: PKDrawing, polygon: [CGPoint]) -> PKDrawing {
        let area = path(polygon)
        let bounds = area.boundingBoxOfPath
        let strokes = drawing.strokes.compactMap { original -> PKStroke? in
            guard original.renderBounds.intersects(bounds) else { return original }
            let transform = original.transform
            guard abs(transform.a * transform.d - transform.b * transform.c) > .ulpOfOne else { return original }
            var inverse = transform.inverted()
            guard let localErase = area.copy(using: &inverse) else { return original }
            let safeBounds = original.renderBounds.insetBy(dx: -2, dy: -2).applying(inverse)
            let prior = original.mask?.cgPath ?? CGPath(rect: safeBounds, transform: nil)
            let fill: CGPathFillRule = original.mask?.usesEvenOddFillRule == false ? .winding : .evenOdd
            guard prior.intersects(localErase, using: fill) else { return original }
            let visible = prior.normalized(using: fill).subtracting(localErase.normalized(using: .evenOdd))
            if visible.isEmpty { return nil }
            return PKStroke(ink: original.ink, path: original.path, transform: original.transform,
                            mask: UIBezierPath(cgPath: visible), randomSeed: original.randomSeed)
        }
        return PKDrawing(strokes: strokes)
    }
}

extension InkLayer {
    var editableStrokeBounds: [CGRect] {
        if let fineliners { return fineliners.map(\.bounds) }
        if let highlights { return highlights.map(\.bounds) }
        return drawing.strokes.map(\.renderBounds)
    }

    func strokeIndices(in area: CGPath) -> IndexSet {
        func inside<S: AreaMaskedStroke>(_ strokes: [S]) -> IndexSet {
            IndexSet(strokes.indices.filter { index in
                let stroke = strokes[index]
                return stroke.bounds.intersects(area.boundingBoxOfPath)
                    && InkRegion.excluding(stroke.eraseMasks ?? [], from: InkRegion.silhouette(stroke))
                        .intersects(area, using: .evenOdd)
            })
        }
        if let fineliners { return inside(fineliners) }
        if let highlights { return inside(highlights) }
        let strokes = drawing.strokes
        return IndexSet(strokes.indices.filter { index in
            let stroke = strokes[index]
            return area.boundingBoxOfPath.intersects(stroke.renderBounds)
                && stroke.path.interpolatedPoints(by: .distance(4)).contains { sample in
                    (stroke.mask?.contains(sample.location) ?? true)
                        && area.contains(sample.location.applying(stroke.transform), using: .evenOdd)
                }
        })
    }

    func replacingSelection(_ indices: IndexSet, keepSelected: Bool) -> InkLayer {
        func filtered<T>(_ strokes: [T]) -> [T] {
            strokes.enumerated().compactMap { indices.contains($0.offset) == keepSelected ? $0.element : nil }
        }
        var layer = self
        if keepSelected { layer.textBlocks = nil }
        if let fineliners { layer.fineliners = filtered(fineliners) }
        else if let highlights { layer.highlights = filtered(highlights) }
        else { layer.setDrawing(PKDrawing(strokes: filtered(drawing.strokes))) }
        return layer
    }

    func transforming(_ indices: IndexSet, by transform: CGAffineTransform, widthScale: CGFloat = 1) -> InkLayer {
        func transformed<S: AreaMaskedStroke>(_ strokes: [S]) -> [S] {
            strokes.enumerated().map { index, source in
                guard indices.contains(index) else { return source }
                var stroke = source
                stroke.transformGeometry(by: transform)
                stroke.eraseMasks = source.eraseMasks?.map { $0.map { $0.applying(transform) } }
                if source.filledPath == nil { stroke.width *= widthScale }
                return stroke
            }
        }
        var layer = self
        if let fineliners { layer.fineliners = transformed(fineliners) }
        else if let highlights { layer.highlights = transformed(highlights) }
        else {
            let strokes = drawing.strokes.enumerated().map { index, original -> PKStroke in
                guard indices.contains(index) else { return original }
                return PKStroke(ink: original.ink, path: original.path,
                                transform: original.transform.concatenating(transform),
                                mask: original.mask, randomSeed: original.randomSeed)
            }
            layer.setDrawing(PKDrawing(strokes: strokes))
        }
        return layer
    }

    func erasing(_ polygon: [CGPoint]) throws -> InkLayer {
        guard InkRegion.valid([polygon]) else { return self }
        var layer = self
        if let fineliners { layer.fineliners = try InkRegion.erased(fineliners, polygon: polygon) }
        else if let highlights { layer.highlights = try InkRegion.erased(highlights, polygon: polygon) }
        else { layer.setDrawing(InkRegion.erased(drawing, polygon: polygon)) }
        return layer
    }

    func appendingSelection(_ addition: InkLayer) -> InkLayer? {
        var layer = self
        func withNewIDs<S: AreaMaskedStroke>(_ strokes: [S]) -> [S] {
            strokes.map { original in var copy = original; copy.id = UUID(); return copy }
        }
        if let fineliners, let copies = addition.fineliners {
            layer.fineliners = fineliners + withNewIDs(copies).map { stroke in
                var stroke = stroke; stroke.originalPaintOrder = nil; return stroke
            }
        }
        else if let highlights, let copies = addition.highlights { layer.highlights = highlights + withNewIDs(copies) }
        else if !isVectorInk && !addition.isVectorInk {
            layer.setDrawing(PKDrawing(strokes: drawing.strokes + addition.drawing.strokes))
        } else { return nil }
        return layer
    }
}

extension NotebookStore {
    @discardableResult func commitSelection(bookID: UUID, pageID: UUID, placementID: UUID?,
                                            original: InkLayer, replacement: InkLayer) -> Bool {
        guard original.id == replacement.id, original.visible, !original.locked,
              let content = pageContent(bookID: bookID, pageID: pageID, placementID: placementID),
              let index = content.layers.firstIndex(of: original),
              (try? replacement.validateInk()) != nil else { return false }
        editContent(bookID: bookID, pageID: pageID, placementID: placementID) { page in
            page.layers[index] = replacement
            page.inkRevision += 1
            page.recognizedText = ""
        }
        scheduleRecognition(bookID: bookID, pageID: pageID)
        return true
    }
}
