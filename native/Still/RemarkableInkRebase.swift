import Foundation
import CoreGraphics
import PencilKit

/// Rebase only incoming translated copies into an existing page's coordinates.
/// A future upgrade must also bind the exact source, replace its flattened ink,
/// compare native pixels and commit atomically. This helper does not do those jobs.
@MainActor enum RemarkableInkRebase {
    enum Failure: Error, Equatable { case invalidGeometry, nonUniformScale }

    static func factor(from source: PageGeometry, to destination: PageGeometry) throws -> CGFloat {
        guard source.isValid, destination.isValid else { throw Failure.invalidGeometry }
        let x = destination.width / source.width, y = destination.height / source.height
        guard x.isFinite, y.isFinite, x > 0, y > 0 else { throw Failure.invalidGeometry }
        // Permit floating-point representation noise, never a page stretch.
        guard abs(x-y) <= 1e-12 * max(1, abs(x), abs(y)) else { throw Failure.nonUniformScale }
        return CGFloat(x)
    }

    static func layers(_ incoming: [InkLayer], from source: PageGeometry,
                       to destination: PageGeometry) throws -> [InkLayer] {
        let scale = try factor(from: source, to: destination)
        for layer in incoming { try layer.validateInk() }
        guard scale != 1 else { return incoming }
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        return try incoming.map { layer in
            var copy = layer
            if let strokes = layer.fineliners {
                copy.fineliners = strokes.map { $0.rebasedOriginal(by: scale) }
            } else if let strokes = layer.highlights {
                copy.highlights = strokes.map { $0.scaled(by: scale, around: .zero) }
            } else if !layer.data.isEmpty {
                copy.setDrawing(try layer.decodedDrawing().transformed(using: transform))
            }
            try copy.validateInk()
            return copy
        }
    }
}
