import Foundation

/// Pressure-free input sampling shared by the direct vector writing surfaces.
enum StrokeSampling {
    /// Returns false only when retaining a new point would exceed the stroke limit.
    /// Compare against saved geometry, so sub-threshold events still accumulate
    /// into a slow stroke. A distinct final point preserves the lift-off endpoint.
    static func append(_ point: CGPoint, to points: inout [CGPoint], isFinal: Bool = false) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return true }
        if let previous = points.last {
            guard point != previous else { return true }
            if !isFinal && hypot(point.x-previous.x, point.y-previous.y) < 0.05 { return true }
        }
        guard points.count < 100_000 else { return false }
        points.append(point)
        return true
    }
}
