import SwiftUI
import UIKit

enum StickyPeelEvent {
    case begin(contactHeight: CGFloat, settled: () -> Void)
    case follow(progress: CGFloat)
    case release(progress: CGFloat, commit: Bool)
}

enum StickyPeelPolicy {
    static func resized(from old: CGSize, to new: CGSize) -> Bool {
        (old.width > old.height) != (new.width > new.height)
            || abs(old.width - new.width) > max(12, old.width * 0.08)
            || abs(old.height - new.height) > max(12, old.height * 0.08)
    }
    /// Signed fractions of a card width, and widths per second. A tiny flick
    /// or lifting while pulling the sheet back must never file the note.
    static func shouldFile(progress: CGFloat, velocity: CGFloat, cancelled: Bool) -> Bool {
        guard !cancelled, progress.isFinite, velocity.isFinite else { return false }
        let directedSpeed = velocity * (progress < 0 ? -1 : 1)
        guard directedSpeed > -0.65 else { return false }
        return abs(progress) >= 0.34 || (abs(progress) >= 0.09 && directedSpeed >= 1.20)
    }
}

/// The actual editor, paper, tape and shadow travel together. The gesture
/// lives inside the writing surface so a Pencil or a toolbar tap cannot file a note.
struct ClosedStickyPeelCard<Editor: View>: View {
    let color: String
    let nextColor: String
    let archive: () -> Bool
    let editor: (@escaping (StickyPeelEvent) -> Void) -> Editor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    @State private var contactHeight: CGFloat = 0.5
    @State private var interaction = UUID()
    @State private var settling = false
    @State private var tracking = false
    @State private var endGesture: (() -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let lift = min(abs(progress), 1)
            ZStack {
                ClosedStickyPaper(color: nextColor, miniature: false) { Color.clear }
                    .opacity(min(1, Double(lift * 8)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                ClosedStickyPaper(color: color, miniature: false) { editor(handle) }
                    .shadow(color: .black.opacity(reduceMotion ? 0 : 0.16 * Double(lift)),
                            radius: 8 * lift, x: -progress * 3, y: lift * 7)
                    .rotation3DEffect(.degrees(reduceMotion ? 0 : -Double(progress) * 22),
                                      axis: (x: (contactHeight - 0.5) * 0.6, y: 1, z: 0),
                                      anchor: UnitPoint(x: progress < 0 ? 1 : 0, y: contactHeight),
                                      perspective: 0.60)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(progress * (0.5 - contactHeight)) * 7))
                    .offset(x: reduceMotion ? 0 : size.width * progress * 0.95,
                            y: reduceMotion ? 0 : -min(14, size.height * 0.05) * lift)
                    .opacity(reduceMotion ? 1 - min(1, Double(abs(progress)) * 0.82) :
                                1 - min(1, max(0, Double(abs(progress) - 0.86) / 0.32)))
            }
            .onChange(of: size) { old, new in
                // A rotation changes both the card's width and the physical drag axis.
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
        let finish = endGesture
        endGesture = nil
        finish?()
    }

    private func handle(_ event: StickyPeelEvent) {
        switch event {
        case .begin(let height, let settled):
            guard !settling else { return }
            interaction = UUID()
            tracking = true
            endGesture = settled
            contactHeight = min(1, max(0, height))
        case .follow(let amount):
            guard tracking, !settling else { return }
            progress = min(1, max(-1, amount))
        case .release(let amount, let commit):
            guard tracking, !settling else { return }
            let token = interaction
            settling = true
            tracking = false
            let target: CGFloat = commit ? (amount < 0 ? -1.23 : 1.23) : 0
            let animation: Animation = reduceMotion ? .easeOut(duration: 0.12) :
                (commit ? .easeInOut(duration: 0.23) : .spring(duration: 0.32, bounce: 0.17))
            withAnimation(animation, completionCriteria: .logicallyComplete) {
                progress = target
            } completion: {
                guard token == interaction else { return }
                let finish = endGesture
                endGesture = nil
                defer { finish?() }
                settling = false
                guard commit else { return }
                if archive() {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else {
                    withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
                }
            }
        }
    }
}
