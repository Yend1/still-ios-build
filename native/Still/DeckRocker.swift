import SwiftUI

struct DeckScan {
    enum Direction: String {
        case forward = "FWD", rewind = "REW"
    }

    let direction: Direction
    let origin: TimeInterval
    let started: TimeInterval
    let resume: Bool
    static let maximum = 24.0
    private static let initial = 10.0
    private static let ramp = 0.45

    // Integrate speed from the touch timestamp so dropped frames can't
    // change the distance travelled or where release lands.
    func position(at now: TimeInterval, duration: TimeInterval, released: Bool = false) -> (time: Double, speed: Double) {
        let held = max(0, now - started)
        let rising = min(Self.ramp, held)
        let speed = Self.initial + (Self.maximum - Self.initial) * rising / Self.ramp
        let travel = (Self.initial + speed) * rising / 2 + (held - rising) * Self.maximum
        // Make short taps register on the whole-second display without
        // jumping the reel on touch-down or imposing a delay before winding.
        let distance = released ? max(1, travel) : travel
        let target = origin + (direction == .forward ? distance : -distance)
        return (min(duration, max(0, target)), speed)
    }
}

struct DeckRocker: View {
    @ObservedObject var deck: VoiceDeck
    let feedback: DeckFeedback
    @GestureState private var touching = false
    @State private var pressed: DeckScan.Direction?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color(white: 0.16))
                    .frame(width: 32)
                    .shadow(color: .white, radius: 1, y: 1)
                VStack(spacing: 0) {
                    end(.forward)
                    Circle().fill(LinearGradient(colors: [.gray, .white], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 7, height: 7).overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 0.6))
                    end(.rewind)
                }
                .frame(width: 28, height: height - 4)
                .background(LinearGradient(colors: [Color(white: 0.75), .white, Color(white: 0.8), Color(white: 0.63)],
                                           startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.65), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.44), radius: 2, x: 1, y: pressed == .forward ? 3 : -1)
                .rotation3DEffect(.degrees(pressed == nil || reduced ? 0 : pressed == .forward ? 6 : -6),
                                  axis: (x: 1, y: 0, z: 0), perspective: 0.4)
                .animation(.easeOut(duration: 0.06), value: pressed)
            }
            .frame(width: proxy.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, down, _ in down = true }
                .onChanged { touch in
                    guard pressed == nil, deck.canPlay else { return }
                    let direction: DeckScan.Direction = touch.startLocation.y < height / 2 ? .forward : .rewind
                    if deck.beginScan(direction) {
                        pressed = direction
                        feedback.push()
                    }
                }
                .onEnded { _ in lift(released: true) })
            .onChange(of: touching) { _, down in if !down { lift() } }
            .onDisappear { lift() }
        }
        .opacity(deck.canPlay || deck.scan != nil ? 1 : 0.52)
        .allowsHitTesting(deck.canPlay || deck.scan != nil)
    }

    private func lift(released: Bool = false) {
        guard pressed != nil else { return }
        pressed = nil
        deck.finishScan(released: released)
        feedback.release()
    }

    private func end(_ direction: DeckScan.Direction) -> some View {
        Image(systemName: direction == .forward ? "forward.fill" : "backward.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(pressed == direction ? Color.orange : Color(white: 0.24))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(direction == .forward ? "Fast forward" : "Rewind")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Skip ten seconds")
            .accessibilityAction {
                guard deck.canPlay else { return }
                deck.scrub(to: deck.elapsed + (direction == .forward ? 10 : -10))
                feedback.tick()
            }
    }
}
