import CoreGraphics
import Foundation

/// Direct rendering of qualified constant-width fineliner centerlines. Unlike
/// PencilKit interpolation, this joins the saved points with straight segments.
/// This primitive does not qualify a source page or replace the editing engine.
enum ReferenceFineliner {
    struct RGB: Codable, Equatable {
        var red: Double
        var green: Double
        var blue: Double
        var isValid: Bool { [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) } }
    }
    /// Source paths and their separate PDF transforms. Baking those transforms
    /// into page coordinates before drawing can change antialiased edge pixels.
    struct SourceBasis: Codable, Equatable {
        struct Matrix: Codable, Equatable {
            let xScale, yScale, xOffset, yOffset: CGFloat
            var transform: CGAffineTransform {
                .init(a: xScale, b: 0, c: 0, d: yScale, tx: xOffset, ty: yOffset)
            }
            var isValid: Bool {
                [xScale, yScale, xOffset, yOffset].allSatisfy(\.isFinite)
                    && (0.0001...100).contains(xScale) && abs(yScale) == xScale
                    && abs(xOffset) <= 100_000 && abs(yOffset) <= 100_000
            }
        }

        let pdfHeight: CGFloat
        var pageScale: CGFloat
        let matrices: [Matrix]
        let paths: [[CGPoint]]
        let lineWidth: CGFloat?

        var isValid: Bool {
            guard (0.0001...100).contains(pageScale), (0.01...100_000).contains(pdfHeight),
                  (1...8).contains(matrices.count), matrices.allSatisfy(\.isValid),
                  (1...16_384).contains(paths.count) else { return false }
            if let lineWidth {
                guard (0.0001...4096).contains(lineWidth), paths.count == 1, paths[0].count >= 2 else { return false }
            } else if !paths.allSatisfy({ $0.count >= 3 }) { return false }
            return paths.reduce(0) { $0 + $1.count } <= 200_000 && paths.allSatisfy { path in
                path.allSatisfy { abs($0.x) <= 100_000 && abs($0.y) <= 100_000 }
            }
        }

        var projectedPaths: [[CGPoint]] {
            let matrix = matrices.reversed().reduce(CGAffineTransform.identity) { $0.concatenating($1.transform) }
            return paths.map { path in path.map { point in
                let p = point.applying(matrix)
                return CGPoint(x: p.x * pageScale, y: (pdfHeight - p.y) * pageScale)
            } }
        }

        var projectedWidth: CGFloat {
            guard let lineWidth else { return 1 }
            return matrices.reversed().reduce(lineWidth) { $0 * $1.xScale } * pageScale
        }

        func draw(in context: CGContext) {
            context.translateBy(x: 0, y: pdfHeight * pageScale)
            context.scaleBy(x: pageScale, y: -pageScale)
            for matrix in matrices { context.concatenate(matrix.transform) }
            context.beginPath()
            for path in paths {
                context.addLines(between: path)
                if lineWidth == nil { context.closePath() }
            }
            if let lineWidth { context.setLineWidth(lineWidth); context.strokePath() }
            else { context.drawPath(using: .eoFill) }
        }
    }

    struct Stroke: Codable, Equatable, Identifiable {
        var id = UUID()
        var points: [CGPoint]
        var width: CGFloat
        var color: RGB
        // Unchanged source provenance, not edited coordinates or simulated input.
        var originalRecord: Data? = nil
        var eraseMasks: [[CGPoint]]? = nil
        /// Exact filled outline from a recovered vector paint. Multiple rings
        /// can form one ink mark with holes. Live pen samples use points.
        var contours: [[CGPoint]]? = nil
        /// Position of this recovered paint in the original page's vector stream.
        var originalPaintOrder: Int? = nil
        var sourceBasis: SourceBasis? = nil
        /// A translucent Darken fill from the original PDF paint program.
        var darkenOpacity: CGFloat? = nil

        var filledPath: CGPath? {
            guard let contours else { return nil }
            let path = CGMutablePath()
            for contour in contours { path.addPath(InkRegion.path(contour)) }
            return path
        }

        var pointCount: Int {
            points.count + (contours?.reduce(0) { $0 + $1.count } ?? 0)
        }

        var bounds: CGRect {
            if let filledPath { return filledPath.boundingBoxOfPath }
            guard let first = points.first else { return .null }
            return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                .insetBy(dx: -width/2, dy: -width/2)
        }

        var isValid: Bool {
            func validPoint(_ point: CGPoint) -> Bool {
                point.x.isFinite && point.y.isFinite && abs(point.x) <= 100_000 && abs(point.y) <= 100_000
            }
            guard (1...200_000).contains(pointCount), width.isFinite, width > 0, width <= 4096,
                  InkRegion.valid(eraseMasks), color.isValid, (originalRecord?.count ?? 0) <= 8 * 1024 * 1024,
                  originalPaintOrder.map({ (0..<1_000_000).contains($0) }) ?? true,
                  darkenOpacity.map({ $0.isFinite && $0 > 0 && $0 < 1 && contours != nil }) ?? true,
                  points.allSatisfy(validPoint) else { return false }
            if let sourceBasis {
                guard sourceBasis.isValid, width == sourceBasis.projectedWidth else { return false }
                let projected = sourceBasis.projectedPaths
                if sourceBasis.lineWidth == nil {
                    guard contours == projected else { return false }
                } else if contours != nil || points != projected[0] { return false }
            }
            if let contours {
                return points.isEmpty && !contours.isEmpty && contours.count <= 16_384
                    && contours.allSatisfy { $0.count >= 3 && $0.allSatisfy(validPoint) }
            }
            return !points.isEmpty
        }
        mutating func transformGeometry(by transform: CGAffineTransform) {
            points = points.map { $0.applying(transform) }
            contours = contours?.map { $0.map { $0.applying(transform) } }
            sourceBasis = nil
        }

        func rebasedOriginal(by scale: CGFloat) -> Stroke {
            var result = scaled(by: scale, around: .zero)
            if var basis = sourceBasis {
                basis.pageScale *= scale
                let projected = basis.projectedPaths
                result.points = contours == nil ? projected[0] : []
                result.contours = contours != nil ? projected : nil
                result.width = basis.projectedWidth
                result.sourceBasis = basis
            }
            return result
        }

        private func transformed(by transform: CGAffineTransform, scalingWidthBy scale: CGFloat) -> Stroke {
            var result = self
            result.transformGeometry(by: transform)
            result.eraseMasks = eraseMasks?.map { $0.map { $0.applying(transform) } }
            if contours == nil { result.width *= scale }
            return result
        }

        func moved(by delta: CGSize) -> Stroke {
            transformed(by: CGAffineTransform(translationX: delta.width, y: delta.height), scalingWidthBy: 1)
        }

        func scaled(by scale: CGFloat, around origin: CGPoint) -> Stroke {
            transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                               tx: origin.x * (1 - scale), ty: origin.y * (1 - scale)),
                        scalingWidthBy: scale)
        }
    }
    enum RenderError: Error { case invalidPage, invalidStroke, excessivePoints }

    static func draw(_ strokes: [Stroke], in context: CGContext, page: CGRect, opacity: CGFloat = 1) throws {
        guard [page.origin.x, page.origin.y, page.width, page.height, opacity].allSatisfy(\.isFinite),
              page.width > 0, page.height > 0, (0...1).contains(opacity) else { throw RenderError.invalidPage }
        var points = 0
        for stroke in strokes {
            guard stroke.isValid else { throw RenderError.invalidStroke }
            guard stroke.pointCount <= 1_000_000-points else { throw RenderError.excessivePoints }
            points += stroke.pointCount
        }
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to: page)
        context.setBlendMode(.normal)
        context.setAlpha(opacity)
        // A layer's opacity applies once to its combined artwork. Applying it
        // independently to strokes would darken overlapping fineliner marks.
        if opacity < 1 { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if opacity < 1 { context.endTransparencyLayer() } }
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setLineDash(phase: 0, lengths: [])
        context.setLineCap(.round); context.setLineJoin(.round)
        for stroke in strokes {
            context.saveGState()
            defer { context.restoreGState() }
            InkRegion.clip(context, page: page, masks: stroke.eraseMasks)
            if let alpha = stroke.darkenOpacity {
                context.setBlendMode(.darken)
                context.setAlpha(alpha)
            }
            if let basis = stroke.sourceBasis {
                let color = stroke.color
                if basis.lineWidth == nil {
                    context.setFillColor(red: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: 1)
                } else {
                    context.setStrokeColor(red: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: 1)
                }
                basis.draw(in: context)
                continue
            }
            if let path = stroke.filledPath {
                context.setFillColor(red: CGFloat(stroke.color.red), green: CGFloat(stroke.color.green),
                                     blue: CGFloat(stroke.color.blue), alpha: 1)
                context.beginPath()
                context.addPath(path)
                context.drawPath(using: .eoFill)
                continue
            }
            if stroke.points.count == 1 {
                context.setFillColor(red: CGFloat(stroke.color.red), green: CGFloat(stroke.color.green),
                                     blue: CGFloat(stroke.color.blue), alpha: 1)
                context.fillEllipse(in: stroke.bounds)
                continue
            }
            context.setStrokeColor(red: CGFloat(stroke.color.red), green: CGFloat(stroke.color.green),
                                   blue: CGFloat(stroke.color.blue), alpha: 1)
            context.setLineWidth(stroke.width)
            context.beginPath(); context.addLines(between: stroke.points); context.strokePath()
        }
    }
}
