import SwiftUI
import UIKit

enum StickyPeelEvent {
    case begin(contactX: CGFloat, settled: () -> Void)
    case follow(progress: CGFloat)
    case release(progress: CGFloat, commit: Bool)
}

enum StickyPeelPolicy {
    static func resized(from old: CGSize, to new: CGSize) -> Bool {
        (old.width > old.height) != (new.width > new.height)
            || abs(old.width - new.width) > max(12, old.width * 0.08)
            || abs(old.height - new.height) > max(12, old.height * 0.08)
    }
    /// Distances are fractions of the initial sheet height, positive toward the bottom of the screen.
    static func shouldFile(progress: CGFloat, velocity: CGFloat, cancelled: Bool, availableBelow: CGFloat = 1, peak: CGFloat = 0) -> Bool {
        guard !cancelled, progress.isFinite, velocity.isFinite, availableBelow.isFinite else { return false }
        let threshold = min(0.16, max(0.065, availableBelow * 0.62))
        // Once clear of the tape, a wobble at lift-off cannot reattach the sheet.
        // Bringing it deliberately back to the tape still cancels.
        if max(peak, progress) >= threshold { return progress >= threshold * 0.5 }
        return progress >= 0.06 && velocity >= 0.9
    }
}

/// The editor and its ink leave on the front sheet. The tape is attached to the cover.
struct ClosedStickyPeelCard<Editor: View>: View {
    let color: String
    let nextColor: String
    let coverHeight: CGFloat
    let haptics: Bool
    let archive: () -> Bool
    let editor: (@escaping (StickyPeelEvent) -> Void) -> Editor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    @State private var contactX: CGFloat = 0.5
    @State private var interaction = UUID()
    @State private var settling = false
    @State private var tracking = false
    @State private var dismissed = false
    @State private var endGesture: (() -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                ClosedStickyPaper(color: nextColor, miniature: false, showsTape: false) { Color.clear }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                ClosedStickyPaper(color: color, miniature: false, showsTape: false, restingShadow: false) {
                    editor { event in handle(event, sheetHeight: size.height) }
                }
                    .modifier(DownwardPaperPeel(progress: progress, contactX: contactX, height: size.height, reduced: reduceMotion))
                    .opacity(dismissed ? 0 : 1)
            }
            .overlay(alignment: .top) {
                ClosedStickyTape(sheetWidth: size.width, miniature: false)
            }
            .onChange(of: size) { old, new in
                if StickyPeelPolicy.resized(from: old, to: new) { interrupt() }
            }
        }
        .onDisappear { interrupt() }
    }

    private func interrupt() {
        interaction = UUID()
        tracking = false
        settling = false
        progress = 0
        dismissed = false
        let finish = endGesture
        endGesture = nil
        finish?()
    }

    private func handle(_ event: StickyPeelEvent, sheetHeight: CGFloat) {
        switch event {
        case .begin(let x, let settled):
            guard !settling else { return }
            interaction = UUID()
            tracking = true
            endGesture = settled
            contactX = min(1, max(0, x))
        case .follow(let amount):
            guard tracking, !settling else { return }
            progress = max(0, amount)
        case .release(_, let commit):
            guard tracking, !settling else { return }
            let token = interaction
            settling = true
            tracking = false
            if commit && haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            // The note passes over the shelf and exits the display. Use a short dissolve
            // at its current position when Reduce Motion is enabled.
            let animation: Animation = reduceMotion ? .easeOut(duration: 0.12) :
                (commit ? .easeIn(duration: 0.27) : .spring(duration: 0.30, bounce: 0.08))
            withAnimation(animation, completionCriteria: .logicallyComplete) {
                if commit {
                    if reduceMotion { dismissed = true }
                    else { progress = max(progress, (coverHeight + 32) / max(sheetHeight, 1) + 0.03) }
                } else { progress = 0 }
            } completion: {
                guard token == interaction else { return }
                let finish = endGesture
                endGesture = nil
                defer { finish?() }
                settling = false
                guard commit else { return }
                if !archive() {
                    withAnimation(.easeOut(duration: 0.15)) { progress = 0; dismissed = false }
                }
            }
        }
    }
}

private struct DownwardPaperPeel: AnimatableModifier {
    var progress: CGFloat
    let contactX: CGFloat
    let height: CGFloat
    let reduced: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let pull = max(0, progress)
        // Initially the top edge catches under the tape. Its free ends bow down
        // before the center slips out and the sheet hangs flat again.
        let flex = reduced ? 0 : min(1, pull / 0.07) * max(0, 1 - max(0, pull - 0.07) / 0.34)
        let bow = min(17, height * 0.040) * flex
        let edge = StickyLeadingEdge(bow: bow, crest: 0.5 + 0.13 * (contactX - 0.5))
        let travel = reduced ? pull : pull - 0.024 * (1 - exp(-pull / 0.045))
        content
            .overlay(alignment: .top) {
                LinearGradient(stops: [.init(color: .white.opacity(0.46), location: 0),
                                       .init(color: .white.opacity(0.13), location: 0.34),
                                       .init(color: .black.opacity(0.10), location: 0.60),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: max(1, bow * 2.8))
                    .opacity(Double(flex))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipShape(edge)
            .shadow(color: .black.opacity(Double(flex) * 0.20), radius: 5 * flex, y: 4 * flex)
            .offset(y: height * travel)
    }
}

private struct StickyLeadingEdge: Shape {
    let bow: CGFloat
    let crest: CGFloat

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, x = w * crest
        return Path { path in
            path.move(to: CGPoint(x: 0, y: bow))
            path.addCurve(to: CGPoint(x: x, y: 0),
                          control1: CGPoint(x: x * 0.45, y: bow), control2: CGPoint(x: x * 0.69, y: 0))
            path.addCurve(to: CGPoint(x: w, y: bow),
                          control1: CGPoint(x: x + (w - x) * 0.31, y: 0), control2: CGPoint(x: w * 0.84, y: bow))
            path.addLine(to: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: 0, y: h))
            path.closeSubpath()
        }
    }
}
