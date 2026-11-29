import XCTest
import UIKit
@testable import Still

final class PageLinkPlacementTests: XCTestCase {
    func testBothSpreadLeavesAcceptNewLinksAndMoveTargetsTheOriginalLeaf() {
        let left = UUID(), right = UUID()
        let adding = PageLinkPlacement(sourcePageID: left, action: .add(targetBookID: UUID(), targetPageID: UUID()))
        XCTAssertTrue(adding.accepts(pageID: left))
        XCTAssertTrue(adding.accepts(pageID: right))
        let moving = PageLinkPlacement(sourcePageID: right, action: .move(linkID: UUID()))
        XCTAssertTrue(moving.accepts(pageID: right))
        XCTAssertFalse(moving.accepts(pageID: left))
    }

    @MainActor func testMarkerOnlyRecognizesFingerTapAndAccessibilityActivation() throws {
        let control = PageLinkActivation.Control()
        var times = 0
        control.follow = { times += 1 }
        let tap = try XCTUnwrap(control.gestureRecognizers?.first as? UITapGestureRecognizer)
        XCTAssertEqual(tap.allowedTouchTypes, [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        XCTAssertTrue(control.accessibilityActivate())
        XCTAssertEqual(times, 1)
    }

    func testPlacementIsRelativeToPageBoundsAtAnyZoom() {
        XCTAssertEqual(PageLinkGeometry.normalized(CGPoint(x: 150, y: 75), in: CGRect(x: 50, y: 25, width: 400, height: 100)),
                       CGPoint(x: 0.25, y: 0.5))
        XCTAssertEqual(PageLinkGeometry.normalized(CGPoint(x: 200, y: 100), in: CGRect(x: 0, y: 0, width: 800, height: 200)),
                       CGPoint(x: 0.25, y: 0.5))
        XCTAssertNil(PageLinkGeometry.normalized(CGPoint(x: -1, y: 10), in: CGRect(x: 0, y: 0, width: 350, height: 560)))
        XCTAssertNil(PageLinkGeometry.normalized(.zero, in: .zero))
    }

    func testLinkLabelAndTapTargetStayInsideEachPageCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 600)
        let size = CGSize(width: 180, height: 44)
        for point in [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)] {
            let marker = PageLinkGeometry.marker(center: point, canvas: bounds.size, desiredSize: size)
            XCTAssertTrue(bounds.contains(marker))
            XCTAssertEqual(marker.size, size)
        }
        XCTAssertEqual(PageLinkGeometry.marker(center: CGPoint(x: 0.5, y: 0.5), canvas: bounds.size, desiredSize: size),
                       CGRect(x: 105, y: 278, width: 180, height: 44))
        let narrow = CGSize(width: 100, height: 32)
        XCTAssertEqual(PageLinkGeometry.marker(center: .zero, canvas: narrow, desiredSize: size),
                       CGRect(origin: .zero, size: narrow))
    }
}
