import Foundation
import XCTest
@testable import Still

final class HeldInkShapeTests: XCTestCase {
    func testWobblyLineKeepsItsStartWhileEndpointFollowsThePencil() throws {
        let trace = (0...30).map { index -> CGPoint in
            let t = CGFloat(index) / 30
            return CGPoint(x: 30 + 115 * t, y: 70 + 49 * t + 3 * sin(t * 3 * .pi))
        }
        let line = try XCTUnwrap(HeldInkShape.recognize(trace))
        XCTAssertEqual(line.kind, .line)
        for tip in [CGPoint(x: 18, y: 18), CGPoint(x: 30, y: 177)] {
            let result = line.points(at: tip)
            XCTAssertEqual(result, [trace[0], tip])
        }
    }

    func testUnevenRotatedSquareIsRegularAndKeepsItsDrawnSize() throws {
        let corners = [CGPoint(x: 78, y: 24), CGPoint(x: 144, y: 76),
                       CGPoint(x: 92, y: 144), CGPoint(x: 23, y: 91)]
        let trace = roughPolygon(corners, startIndex: 6)
        let square = try XCTUnwrap(HeldInkShape.recognize(trace))
        XCTAssertEqual(square.kind, .square)
        let points = square.points(at: try XCTUnwrap(trace.last))
        XCTAssertEqual(points.count, 5)
        guard points.count == 5 else { return }
        XCTAssertEqual(points.first, points.last)
        let side = distance(points[0], points[1])
        XCTAssertEqual(side, 86, accuracy: 9)
        for index in 0..<4 {
            let a = points[index]
            let b = points[(index + 1) % 4]
            let c = points[(index + 2) % 4]
            XCTAssertEqual(distance(a, b), side, accuracy: 0.05)
            let dot = (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)
            XCTAssertEqual(dot / (side * side), 0, accuracy: 0.001)
        }
    }

    func testNearCircleSnapsInEitherDirectionAndProducesOneRadius() throws {
        let center = CGPoint(x: 110, y: 95)
        let trace = (0...72).map { i -> CGPoint in
            let angle = CGFloat(i) * 2 * .pi / 72 + 0.43
            let radius = 44 + 2.5 * sin(5 * angle) + 1.4 * cos(3 * angle)
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        for path in [trace, Array(trace.reversed())] {
            let circle = try XCTUnwrap(HeldInkShape.recognize(path))
            XCTAssertEqual(circle.kind, .circle)
            let ring = circle.points(at: try XCTUnwrap(path.last))
            XCTAssertGreaterThan(ring.count, 12)
            XCTAssertEqual(distance(try XCTUnwrap(ring.first), try XCTUnwrap(ring.last)), 0, accuracy: 0.001)
            let xs = ring.map(\.x), ys = ring.map(\.y)
            let width = try XCTUnwrap(xs.max()) - XCTUnwrap(xs.min())
            let height = try XCTUnwrap(ys.max()) - XCTUnwrap(ys.min())
            XCTAssertEqual(width, height, accuracy: 0.5)
            XCTAssertEqual(width, 88, accuracy: 7)
            let fittedCenter = CGPoint(x: try XCTUnwrap(xs.min()) + width / 2,
                                       y: try XCTUnwrap(ys.min()) + height / 2)
            for vertex in ring {
                XCTAssertEqual(distance(vertex, fittedCenter), width / 2, accuracy: 0.5)
            }
        }
    }

    func testRoughScaleneTriangleGetsThreeStraightEdges() throws {
        let corners = [CGPoint(x: 37, y: 40), CGPoint(x: 129, y: 73), CGPoint(x: 53, y: 145)]
        let trace = roughPolygon(corners, startIndex: 5)
        let triangle = try XCTUnwrap(HeldInkShape.recognize(trace))
        XCTAssertEqual(triangle.kind, .triangle)
        let adjusted = triangle.points(at: try XCTUnwrap(trace.last))
        XCTAssertEqual(adjusted.count, 4)
        XCTAssertEqual(adjusted.first, adjusted.last)
        for corner in corners {
            XCTAssertLessThan(try XCTUnwrap(adjusted.map { distance($0, corner) }.min()), 10)
        }
    }

    func testClosedShapeCanRotateAndGrowInTheSameDrag() throws {
        let center = CGPoint(x: 100, y: 100)
        let square = [CGPoint(x: 150, y: 150), CGPoint(x: 50, y: 150),
                      CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50)]
        let trace = roughPolygon(square, wobble: 0)
        let shape = try XCTUnwrap(HeldInkShape.recognize(trace))
        let tip = try XCTUnwrap(trace.last)
        let baseline = shape.points(at: tip)
        func rotateAndGrow(_ point: CGPoint) -> CGPoint {
            CGPoint(x: center.x - 1.5 * (point.y - center.y), y: center.y + 1.5 * (point.x - center.x))
        }
        let transformed = shape.points(at: rotateAndGrow(tip))
        XCTAssertEqual(transformed.count, baseline.count)
        for (old, new) in zip(baseline, transformed) {
            let expected = rotateAndGrow(old)
            XCTAssertEqual(new.x, expected.x, accuracy: 1.5)
            XCTAssertEqual(new.y, expected.y, accuracy: 1.5)
        }
        XCTAssertEqual(shape.points(at: tip), baseline)
    }

    func testDotsScribblesAndOrdinaryHandwritingStayFreehand() {
        let zigzag = [CGPoint(x: 20, y: 80), CGPoint(x: 38, y: 30), CGPoint(x: 56, y: 76),
                      CGPoint(x: 72, y: 32), CGPoint(x: 90, y: 73), CGPoint(x: 110, y: 27)]
        let openHook = (0...30).map { i -> CGPoint in
            let angle = CGFloat(i) * .pi / 30
            return CGPoint(x: 94 + 36 * cos(angle), y: 72 + 56 * sin(angle))
        }
        for trace in [[], [.zero], Array(repeating: .zero, count: 12),
                      [.zero, CGPoint(x: 2, y: 1)], zigzag, openHook] as [[CGPoint]] {
            XCTAssertNil(HeldInkShape.recognize(trace))
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // Starting partway along an edge is common when drawing a closed outline.
    private func roughPolygon(_ corners: [CGPoint], startIndex: Int = 0, wobble: CGFloat = 1.8) -> [CGPoint] {
        var samples: [CGPoint] = []
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count]
            let length = distance(a, b)
            for j in 0..<14 {
                let t = CGFloat(j) / 14
                let offset = wobble * sin(t * 2 * .pi)
                samples.append(CGPoint(x: a.x + (b.x - a.x) * t - (b.y - a.y) / length * offset,
                                       y: a.y + (b.y - a.y) * t + (b.x - a.x) / length * offset))
            }
        }
        return Array(samples[startIndex...]) + Array(samples[..<startIndex]) + [samples[startIndex]]
    }
}
