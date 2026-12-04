import SwiftUI

/// The pair is anchored to a page identity, not odd/even numbering. Selecting
/// the second page must not silently turn [2,3] into [3,4].
struct SpreadNavigation: Equatable {
    private(set) var isSpread = false
    private(set) var anchor: UUID?
    private(set) var active: UUID?

    mutating func setSpread(_ value: Bool, current: UUID?, pages: [UUID]) {
        reconcile(current: current, pages: pages)
        if value && !isSpread { anchor = active }
        isSpread = value
    }
    func pair(in pages: [UUID]) -> [UUID] {
        guard let anchor, let start = pages.firstIndex(of: anchor) else { return [] }
        return Array(pages[start..<min(start + 2, pages.count)])
    }
    mutating func reconcile(current: UUID?, pages: [UUID]) {
        active = current.flatMap { pages.contains($0) ? $0 : nil }
            ?? active.flatMap { pages.contains($0) ? $0 : nil } ?? pages.first
        if !isSpread || active.map({ !pair(in: pages).contains($0) }) != false { anchor = active }
    }
    func destination(_ direction: Int, pages: [UUID]) -> UUID? {
        guard direction != 0, let anchor, let position = pages.firstIndex(of: anchor) else { return nil }
        let target = position + (direction > 0 ? 2 : -2)
        guard target < pages.count else { return nil }
        return pages[max(0, target)]
    }
}

/// Measure a bend relative to a system-reported fully-open sample, avoiding
/// assumptions about the hardware angle's zero or direction. Thresholds are
/// provisional until tested on the actual device.
struct NotebookFoldIntent {
    enum Status { case unavailable, closed, partial, flat }
    private(set) var flatDegrees: Double?
    private(set) var wantsSpread = false
    mutating func update(status: Status, degrees: Double?) -> Bool? {
        guard status != .unavailable else { return nil }
        if status == .closed { return nil } // Closed capture is routed separately.
        if status == .flat {
            if let degrees, degrees.isFinite { flatDegrees = degrees }
            wantsSpread = false; return false
        }
        guard let degrees, degrees.isFinite else { return nil }
        if let flatDegrees {
            let bend = abs(degrees - flatDegrees)
            if bend >= 8 { wantsSpread = true }
            else if bend <= 3 { wantsSpread = false }
        } else {
            // Opening the app already folded must also expose the spread.
            wantsSpread = true
        }
        return wantsSpread
    }
}

enum SpreadFrames {
    /// UIKit uses physical coordinates, so callers request unmirrored regions.
    static func pages(in bounds: CGRect, divisions: [CGRect], gutter: CGFloat = 12) -> [CGRect] {
        guard bounds.width > 0, bounds.height > 0 else { return [.zero, .zero] }
        for region in divisions {
            let r = region.intersection(bounds)
            guard !r.isNull, !r.isInfinite else { continue }
            if r.height >= bounds.height * 0.8, r.minX > bounds.minX, r.maxX < bounds.maxX {
                let lo = max(bounds.minX, r.minX - gutter/2), hi = min(bounds.maxX, r.maxX + gutter/2)
                return [CGRect(x: bounds.minX, y: bounds.minY, width: lo-bounds.minX, height: bounds.height),
                        CGRect(x: hi, y: bounds.minY, width: bounds.maxX-hi, height: bounds.height)]
            }
            if r.width >= bounds.width * 0.8, r.minY > bounds.minY, r.maxY < bounds.maxY {
                let lo = max(bounds.minY, r.minY - gutter/2), hi = min(bounds.maxY, r.maxY + gutter/2)
                return [CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: lo-bounds.minY),
                        CGRect(x: bounds.minX, y: hi, width: bounds.width, height: bounds.maxY-hi)]
            }
        }
        if bounds.height > bounds.width {
            let half = max(0, (bounds.height - gutter) / 2)
            return [CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: half),
                    CGRect(x: bounds.minX, y: bounds.maxY-half, width: bounds.width, height: half)]
        }
        let half = max(0, (bounds.width - gutter)/2)
        return [CGRect(x: bounds.minX, y: bounds.minY, width: half, height: bounds.height),
                CGRect(x: bounds.maxX-half, y: bounds.minY, width: half, height: bounds.height)]
    }
}


#if DEBUG && targetEnvironment(simulator)
private struct SimulatedNotebookPostureKey: EnvironmentKey {
    static let defaultValue: NotebookFoldIntent.Status? = nil
}
extension EnvironmentValues {
    var simulatedNotebookPosture: NotebookFoldIntent.Status? {
        get { self[SimulatedNotebookPostureKey.self] }
        set { self[SimulatedNotebookPostureKey.self] = newValue }
    }
}
#endif

struct NotebookHingeObserver: ViewModifier {
    #if DEBUG && targetEnvironment(simulator)
    @Environment(\.simulatedNotebookPosture) private var simulatedPosture
    #endif
    var enabled = true
    let changed: (NotebookFoldIntent.Status, Double?) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { observe(content) } else { content }
    }
    @ViewBuilder private func observe(_ content: Content) -> some View {
        observeHardware(content)
    }
    @ViewBuilder private func observeHardware(_ content: Content) -> some View {
        #if DEBUG && targetEnvironment(simulator)
        if let simulatedPosture {
            content.onAppear { changed(simulatedPosture, nil) }
        } else if FocusedNotebookFixture.runID != nil {
            content.onAppear {
                if FocusedNotebookFixture.closedCover || FocusedNotebookFixture.launchPosture == "closed" { changed(.closed, 0) }
                else if FocusedNotebookFixture.launchPosture == "unavailable" { changed(.unavailable, nil) }
                else { changed(.flat, 180) }
            }
        } else {
            observeDevice(content)
        }
        #else
        observeDevice(content)
        #endif
    }
    @ViewBuilder private func observeDevice(_ content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                guard let hinge = context.hinge else { changed(.unavailable, nil); return }
                let status: NotebookFoldIntent.Status = hinge.status == .fullyOpen ? .flat
                    : hinge.status == .closed ? .closed : hinge.status == .partiallyOpen ? .partial : .unavailable
                changed(status, hinge.angle.degrees)
            }
        } else { content.onAppear { changed(.unavailable, nil) } }
    }
}
