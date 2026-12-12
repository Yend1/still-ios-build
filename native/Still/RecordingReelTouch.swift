import SwiftUI

/// Follow physical contact, including a stationary finger on the hub. A long-press
/// recognizer would capture audio between touch-down and the recognition delay.
struct RecordingReelTouch: UIViewRepresentable {
    let deck: VoiceDeck

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.deck = deck }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.finish(cancelled: true) }

    final class Surface: UIView {
        weak var deck: VoiceDeck?
        private var contact: UUID?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            hypot(point.x - bounds.midX, point.y - bounds.midY) <= min(bounds.width, bounds.height) / 2
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard contact == nil else { return }
            contact = deck?.holdReel()
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(cancelled: false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(cancelled: true) }

        func finish(cancelled: Bool) {
            guard let contact else { return }
            self.contact = nil
            deck?.releaseReel(contact, cancelled: cancelled)
        }
    }
}
