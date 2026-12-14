#if DEBUG && targetEnvironment(simulator)
import UIKit
import PencilKit

/// XCTest cannot send Pencil contacts. A tap in this isolated test notebook
/// feeds two samples only if UIKit routes the point to the live ballpoint.
@MainActor final class FocusedCurlProbe: UIView {
    private weak var pager: UIPageViewController?
    private weak var coordinator: CurlBook.Coordinator?

    static func mount(_ controller: UIPageViewController, _ coordinator: CurlBook.Coordinator) {
        guard FocusedNotebookFixture.runID != nil,
              ProcessInfo.processInfo.arguments.contains("--focused-curl-ink") else { return }
        let probe = FocusedCurlProbe(frame: CGRect(x: 30, y: 190, width: 2, height: 2))
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "curl-ink-result"
        probe.accessibilityLabel = "Curl ink result"
        probe.pager = controller
        probe.coordinator = coordinator
        controller.view.addSubview(probe)
        let tap = UITapGestureRecognizer(target: probe, action: #selector(probe.write(_:)))
        tap.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(tap)
    }

    @objc private func write(_ tap: UITapGestureRecognizer) {
        guard let pager, let coordinator, let host = pager.viewControllers?.first as? CurlBook.PageHost else { return }
        let parent = coordinator.parent
        let session = parent.session
        let store = parent.store
        let location = tap.location(in: pager.view)
        let hit = pager.view.hitTest(location, with: nil)
        guard let pen = hit as? BallpointCanvas, !session.isTurning,
              session.isActive(pageID: host.pageID, hostID: host.hostID),
              !store.needsDeviceGeometry(bookID: parent.bookID, pageID: host.pageID),
              pen.beginStroke(time: 1) else {
            accessibilityValue = "Blocked page \(parent.index + 1), turning \(session.isTurning), unsized \(store.needsDeviceGeometry(bookID: parent.bookID, pageID: host.pageID)), hit \(String(describing: hit.map { type(of: $0) }))"
            return
        }
        let point = tap.location(in: pen)
        for n in 0..<4 {
            pen.append(at: CGPoint(x: point.x + CGFloat(n) * 11, y: point.y + CGFloat(n) * 6),
                       time: 1 + Double(n) * 0.01, pressure: 0.5, azimuth: 0, altitude: .pi / 2)
        }
        pen.finish()
        let counts = store.notebook(parent.bookID)?.pages.map { String($0.layers[0].drawing.strokes.count) } ?? []
        accessibilityValue = counts.joined(separator: ",")
    }
}
#endif
