import Foundation

/// A pencil stroke recognized at a standstill, before the user lifts the tip.
struct HeldInkShape {
    enum Kind { case line, square, circle, triangle }

    let kind: Kind
    private let vertices: [CGPoint]
    private let center: CGPoint
    private let holdPoint: CGPoint

    func points(at tip: CGPoint) -> [CGPoint] {
        guard tip.x.isFinite, tip.y.isFinite else { return vertices }
        if kind == .line { return [vertices[0], tip] }
        let handle = holdPoint.minus(center)
        let current = tip.minus(center)
        let lengthSquared = handle.dot(handle)
        guard lengthSquared > 0 else { return vertices }
        // Complex multiplication maps the original handle to the current tip.
        // It preserves angles and scales both dimensions by the same amount.
        let a = handle.dot(current) / lengthSquared
        let b = handle.cross(current) / lengthSquared
        return vertices.map {
            let p = $0.minus(center)
            return CGPoint(x: center.x + a * p.x - b * p.y, y: center.y + b * p.x + a * p.y)
        }
    }

    static func recognize(_ points: [CGPoint], minimumSize: CGFloat = 18) -> Self? {
        guard minimumSize.isFinite, minimumSize > 0, points.count >= 2,
              let start = points.first, let end = points.last,
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var bounds = CGRect(origin: start, size: .zero)
        var length: CGFloat = 0
        var last = start
        for point in points {
            bounds = bounds.union(CGRect(origin: point, size: .zero))
            length += point.distance(to: last)
            last = point
        }
        let span = hypot(bounds.width, bounds.height)
        guard span.isFinite, length.isFinite, span >= minimumSize else { return nil }
        let chord = end.minus(start)
        let reach = hypot(chord.x, chord.y)
        if reach >= minimumSize, length <= 1.5 * reach,
           points.allSatisfy({ abs($0.minus(start).cross(chord)) <= 0.17 * reach * reach }) {
            return Self(kind: .line, vertices: [start, end], center: start, holdPoint: end)
        }

        guard reach <= 0.18 * span, min(bounds.width, bounds.height) >= minimumSize * 0.65,
              length <= 4.1 * span else { return nil }
        // Uniform arc-length samples give corners and fast pencil motions the same
        // weight as slow motions. The closing segment permits a small gap at the tip.
        let trace = resampleClosed(points, perimeter: length + reach)
        let traceArea = area(trace)
        guard traceArea >= 0.09 * span * span else { return nil }
        let perimeter = zip(trace, trace.dropFirst() + [trace[0]]).reduce(CGFloat.zero) {
            $0 + $1.0.distance(to: $1.1)
        }
        var best: (shape: Self, error: CGFloat)?
        func consider(_ kind: Kind, _ vertices: [CGPoint], _ center: CGPoint,
                      area modelArea: CGFloat, perimeter modelLength: CGFloat,
                      distance: (CGPoint) -> CGFloat) {
            guard traceArea >= modelArea * 0.72, traceArea <= modelArea * 1.28,
                  perimeter >= modelLength * 0.78, perimeter <= modelLength * 1.28,
                  center.distance(to: end) >= 0.08 * span else { return }
            var sum: CGFloat = 0
            for p in trace {
                let error = distance(p)
                guard error <= span * 0.115 else { return }
                sum += error * error
            }
            let rms = sqrt(sum / CGFloat(trace.count))
            guard rms <= span * 0.038, rms < (best?.error ?? .infinity) else { return }
            let shape = Self(kind: kind, vertices: vertices + [vertices[0]], center: center, holdPoint: end)
            best = (shape, rms)
        }

        let center = mean(trace)
        let radius = trace.reduce(CGFloat.zero) { $0 + $1.distance(to: center) } / CGFloat(trace.count)
        let circle = (0..<96).map { step in
            let angle = CGFloat(step) * 2 * .pi / 96
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        consider(.circle, circle, center, area: .pi * radius * radius, perimeter: 2 * .pi * radius) {
            abs($0.distance(to: center) - radius)
        }

        // A square may be drawn in any orientation. Test its two perpendicular
        // axes, then compare the equal-sided outline with the actual pencil trace.
        for degrees in stride(from: 0, to: 90, by: 3) {
            let angle = CGFloat(degrees) * .pi / 180
            let u = CGPoint(x: cos(angle), y: sin(angle))
            let v = CGPoint(x: -u.y, y: u.x)
            let oriented = trace.map { CGPoint(x: $0.dot(u), y: $0.dot(v)) }
            var box = CGRect(origin: oriented[0], size: .zero)
            for p in oriented.dropFirst() { box = box.union(CGRect(origin: p, size: .zero)) }
            // Estimate each edge from all of its samples, so a wobbly corner
            // doesn't increase the fitted side length or shift the square.
            var sums = [CGFloat](repeating: 0, count: 4)
            var counts = [Int](repeating: 0, count: 4)
            for p in oriented {
                let dx = p.x - box.midX, dy = p.y - box.midY
                let onVerticalSide = abs(dx) > abs(dy)
                let side = onVerticalSide ? (dx < 0 ? 0 : 1) : (dy < 0 ? 2 : 3)
                sums[side] += onVerticalSide ? p.x : p.y
                counts[side] += 1
            }
            guard counts.allSatisfy({ $0 >= 5 }) else { continue }
            let edges = zip(sums, counts).map { $0 / CGFloat($1) }
            box = CGRect(x: edges[0], y: edges[2], width: edges[1] - edges[0], height: edges[3] - edges[2])
            guard min(box.width, box.height) * 1.32 >= max(box.width, box.height) else { continue }
            let half = (box.width + box.height) / 4
            let middle = CGPoint(x: u.x * box.midX + v.x * box.midY, y: u.y * box.midX + v.y * box.midY)
            let square = [CGPoint(x: -half, y: -half), CGPoint(x: half, y: -half),
                          CGPoint(x: half, y: half), CGPoint(x: -half, y: half)].map {
                CGPoint(x: middle.x + u.x * $0.x + v.x * $0.y, y: middle.y + u.y * $0.x + v.y * $0.y)
            }
            consider(.square, square, middle, area: 4 * half * half, perimeter: 8 * half) { p in
                let d = p.minus(middle)
                let x = abs(d.dot(u)) - half, y = abs(d.dot(v)) - half
                return hypot(max(0, x), max(0, y)) + max(0, -max(x, y))
            }
        }

        // On a triangle its diameter joins two corners. The point farthest from
        // that side provides the third, including for scalene or rotated triangles.
        var a = trace[0], b = trace[1]
        var longest: CGFloat = 0
        for i in 1..<trace.count {
            for j in 0..<i {
                let delta = trace[i].minus(trace[j])
                let squared = delta.dot(delta)
                if squared > longest { longest = squared; a = trace[j]; b = trace[i] }
            }
        }
        let baseline = b.minus(a)
        if let c = trace.max(by: { abs($0.minus(a).cross(baseline)) < abs($1.minus(a).cross(baseline)) }) {
            let corners = [a, b, c]
            let length = a.distance(to: b) + b.distance(to: c) + c.distance(to: a)
            consider(.triangle, corners, mean(corners), area: area(corners), perimeter: length) { p in
                min(p.distance(toSegmentFrom: a, to: b), p.distance(toSegmentFrom: b, to: c),
                    p.distance(toSegmentFrom: c, to: a))
            }
        }
        return best?.shape
    }

    private static func mean(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    private static func area(_ points: [CGPoint]) -> CGFloat {
        var twiceArea: CGFloat = 0
        let anchor = points[0]
        for i in 2..<points.count { twiceArea += points[i - 1].minus(anchor).cross(points[i].minus(anchor)) }
        return abs(twiceArea) * 0.5
    }

    private static func resampleClosed(_ points: [CGPoint], perimeter: CGFloat) -> [CGPoint] {
        let count = 72
        var result = [points[0]]
        var traversed: CGFloat = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let distance = a.distance(to: b)
            guard distance > 0 else { continue }
            while result.count < count {
                let target = perimeter * CGFloat(result.count) / CGFloat(count)
                guard target <= traversed + distance else { break }
                let fraction = (target - traversed) / distance
                result.append(CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction))
            }
            traversed += distance
        }
        return result
    }
}

private extension CGPoint {
    func minus(_ other: CGPoint) -> CGPoint { CGPoint(x: x - other.x, y: y - other.y) }
    func dot(_ other: CGPoint) -> CGFloat { x * other.x + y * other.y }
    func cross(_ other: CGPoint) -> CGFloat { x * other.y - y * other.x }
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }

    func distance(toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let side = b.minus(a)
        let length = side.dot(side)
        guard length > 0 else { return distance(to: a) }
        let fraction = max(0, min(1, minus(a).dot(side) / length))
        return distance(to: CGPoint(x: a.x + fraction * side.x, y: a.y + fraction * side.y))
    }
}
