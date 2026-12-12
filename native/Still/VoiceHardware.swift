import SwiftUI
import UIKit
import CoreHaptics

/// Use the same six-second revolution as the orange index on the reel.
/// The slightly heavier spot passes once per turn, in either direction.
struct ReelFeel: Equatable {
    static let enabledKey = "voice.reelHaptics"
    static let captureKey = "voice.recordingHaptics"
    static let still = ReelFeel(level: 0, texture: 0, recording: false)
    let level: Float
    let texture: Float
    let recording: Bool

    static func moving(at seconds: Double, speed: Double, recording: Bool) -> Self {
        guard speed > 0 else { return .still }
        let rotation = seconds.truncatingRemainder(dividingBy: 6) * .pi / 3
        let crest = pow(0.5 + 0.5 * cos(rotation), 10)
        let wind = min(1, max(0, (speed - 1) / (DeckScan.maximum - 1)))
        let force = recording ? 0.105 + 0.055 * crest : 0.19 + 0.22 * wind + 0.11 * crest
        // Quantize to avoid sending redundant commands on every UI frame.
        return Self(level: Float((force * 200).rounded() / 200),
                    texture: recording ? 0.08 : Float(((0.16 + wind * 0.46) * 50).rounded() / 50),
                    recording: recording)
    }
}

@MainActor final class DeckFeedback: ObservableObject {
    var enabled = true
    private let latch = UIImpactFeedbackGenerator(style: .heavy)
    private let spring = UIImpactFeedbackGenerator(style: .rigid)
    private var lastTick = -1.0
    func prime() { guard enabled else { return }; latch.prepare(); spring.prepare() }
    private var engine: CHHapticEngine?
    private var press: CHHapticPatternPlayer?
    private var motor: CHHapticAdvancedPatternPlayer?
    private var motion = ReelFeel.still

    func spin(_ next: ReelFeel) {
        if next.recording != motion.recording || next == .still { stopMotor() }
        motion = next
        guard next != .still, enabled else { return }
        if engine == nil { preparePress() }
        if press != nil { applyMotion() }
    }

    private func stopMotor() {
        try? motor?.stop(atTime: CHHapticTimeImmediate)
        motor = nil
    }

    private func applyMotion() {
        guard enabled, let engine, motion != .still else { return }
        do {
            let ceiling: Float = motion.recording ? 0.16 : 0.52
            if motor == nil {
                let hum = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                    .init(parameterID: .hapticIntensity, value: ceiling),
                    .init(parameterID: .hapticSharpness, value: 0.08)
                ], relativeTime: 0, duration: 6)
                let pattern = try CHHapticPattern(events: [hum], parameters: [])
                let player = try engine.makeAdvancedPlayer(with: pattern)
                player.loopEnabled = true
                player.loopEnd = 6
                try player.start(atTime: CHHapticTimeImmediate)
                motor = player
            }
            try motor?.sendParameters([
                .init(parameterID: .hapticIntensityControl, value: motion.level / ceiling, relativeTime: 0),
                .init(parameterID: .hapticSharpnessControl, value: motion.texture - 0.08, relativeTime: 0)
            ], atTime: CHHapticTimeImmediate)
        } catch { stopMotor() }
    }

    // Create the player before contact. Never wait for an engine on the touch path.
    func preparePress() {
        guard enabled else { return }
        prime()
        guard engine == nil, CHHapticEngine.capabilitiesForHardware().supportsHaptics,
              let engine = try? CHHapticEngine() else { return }
        engine.playsHapticsOnly = true
        self.engine = engine
        engine.stoppedHandler = { [weak self, weak engine] _ in
            Task { @MainActor in
                guard let self, let engine, self.engine === engine else { return }
                self.motor = nil
                self.press = nil
                self.engine = nil
            }
        }
        engine.resetHandler = { [weak self, weak engine] in
            Task { @MainActor in
                guard let self, let engine, self.engine === engine else { return }
                self.suspend()
                self.preparePress()
            }
        }
        engine.start(completionHandler: { [weak self, weak engine] error in
            Task { @MainActor in
                guard let self, let engine, self.engine === engine else { return }
                guard error == nil else { self.suspend(); return }
                do {
                    let contact = CHHapticEvent(eventType: .hapticTransient, parameters: [
                        .init(parameterID: .hapticIntensity, value: 1),
                        .init(parameterID: .hapticSharpness, value: 0.87)
                    ], relativeTime: 0)
                    let body = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                        .init(parameterID: .hapticIntensity, value: 0.94),
                        .init(parameterID: .hapticSharpness, value: 0.16)
                    ], relativeTime: 0.007, duration: 0.033)
                    let pattern = try CHHapticPattern(events: [contact, body], parameters: [])
                    self.press = try engine.makePlayer(with: pattern)
                    self.applyMotion()
                } catch { self.suspend() }
            }
        })
    }

    func suspend() {
        stopMotor()
        try? press?.stop(atTime: CHHapticTimeImmediate)
        press = nil
        engine?.stop(completionHandler: nil)
        engine = nil
    }

    func push() {
        guard enabled else { return }
        if let press {
            do {
                try press.start(atTime: CHHapticTimeImmediate)
                spring.prepare()
                return
            } catch { suspend() }
        }
        latch.impactOccurred(intensity: 1)
        spring.prepare()
    }

    func release() { guard enabled else { return }; spring.impactOccurred(intensity: 0.95); latch.prepare() }
    func tick(end: Bool = false, reel: Bool = false) {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard end || now - lastTick >= (reel ? 0.065 : 0.026) else { return }
        lastTick = now
        if end { push() }
        else { spring.impactOccurred(intensity: reel ? 0.74 : 1) }
        prime()
    }
}

private let brushed = AngularGradient(colors: [0.77,0.94,0.74,0.8,0.95,0.72,0.93,0.78,0.96,0.74,0.77].map { Color(white: $0) }, center: .center)

struct DeckGrille: View {
    var body: some View {
        Canvas { ctx, size in
            let pitch = max(4, min(9, size.width / 19))
            for x in stride(from: pitch / 2, to: size.width, by: pitch) {
                for y in stride(from: pitch / 2, to: size.height, by: pitch) {
                    let hole = CGRect(x: x, y: y, width: pitch * 0.4, height: pitch * 0.4)
                    ctx.fill(Path(ellipseIn: hole.offsetBy(dx: 0, dy: 1)), with: .color(.white.opacity(0.75)))
                    ctx.fill(Path(ellipseIn: hole), with: .color(.black.opacity(0.79)))
                }
            }
        }.accessibilityHidden(true)
    }
}

struct DeckReel: View {
    let angle: Double
    let number: Int
    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(Color(white: 0.12)).shadow(color: .white, radius: 1, y: 1)
                Circle().fill(brushed).padding(d * 0.015)
                    .overlay(Circle().stroke(.white.opacity(0.75), lineWidth: 1).padding(d * 0.018))
                Canvas { ctx, size in
                    let rect = CGRect(origin: .zero, size: size)
                    for i in stride(from: d * 0.027, to: d * 0.37, by: 1.6) {
                        ctx.stroke(Path(ellipseIn: rect.insetBy(dx: i, dy: i)), with: .color(.black.opacity(0.054)), lineWidth: 0.55)
                    }
                }
                ZStack {
                    Rectangle().fill(Color.black.opacity(0.47)).frame(width: d * 0.9, height: 0.85).shadow(color: .white, radius: 0.3, y: 1)
                    Rectangle().fill(Color.orange).frame(width: d * 0.064, height: d * 0.012).offset(x: d * 0.424)
                    Text(String(format: "STILL  /  %02d", number)).tracking(1.6).offset(y: -d * 0.293)
                    Text("VOICE").tracking(1.6).offset(y: d * 0.297)
                }.foregroundStyle(Color(white: 0.28)).font(.system(size: d * 0.031, weight: .medium))
                    .rotationEffect(.degrees(angle - 43))
                Circle().fill(LinearGradient(colors: [.white, Color(white: 0.74), Color(white: 0.45), Color(white: 0.87)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: d * 0.265, height: d * 0.265)
                    .overlay(Circle().stroke(.black.opacity(0.32), lineWidth: 0.9))
                    .shadow(color: .white.opacity(0.9), radius: 1, x: -1, y: -1)
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(LinearGradient(colors: [.black, .white], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: d * 0.018, height: d * 0.018).offset(y: -d * 0.092)
                        .rotationEffect(.degrees(Double(i) * 120 - 39 + angle))
                }
            }.frame(width: d, height: d)
        }.aspectRatio(1, contentMode: .fit)
    }
}

struct DeckKnob: View {
    let level: Int
    let feedback: DeckFeedback
    let set: (Int) -> Void
    @State private var previous: Double?
    @State private var floating = 0.0
    private func detent(_ value: Int) {
        guard value != level, (0...10).contains(value) else { return }
        set(value)
        feedback.tick(end: value == 0 || value == 10)
    }
    var body: some View {
        GeometryReader { geo in
            let d = min(geo.size.width, geo.size.height)
            ZStack {
                ForEach(0..<21, id: \.self) { i in
                    Rectangle().fill(.black.opacity(i % 2 == 0 ? 0.84 : 0.4))
                        .frame(width: 1, height: d * (i % 2 == 0 ? 0.095 : 0.05))
                        .offset(y: -d * 0.446).rotationEffect(.degrees(Double(i - 10) * 13.5))
                }
                Circle().fill(Color(white: 0.31)).padding(d * 0.103)
                    .shadow(color: .black.opacity(0.5), radius: d * 0.043, y: d * 0.042)
                Circle().strokeBorder(.white.opacity(0.92), style: StrokeStyle(lineWidth: d * 0.068, dash: [d * 0.012,d * 0.016]))
                    .padding(d * 0.106)
                Circle().fill(brushed).padding(d * 0.147)
                    .overlay(Circle().stroke(.white.opacity(0.75), lineWidth: 1.3).padding(d * 0.148))
                Capsule().fill(Color(white: 0.12)).frame(width: d * 0.042, height: d * 0.17)
                    .offset(y: -d * 0.234).rotationEffect(.degrees(Double(level - 5) * 27))
                    .animation(.easeOut(duration: 0.045), value: level)
            }.frame(width: d, height: d).contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let dx = v.location.x - d / 2, dy = v.location.y - d / 2
                    guard hypot(dx, dy) > d * 0.095 else { previous = nil; return }
                    let a = atan2(Double(dy), Double(dx))
                    if let previous {
                        floating = min(10, max(0, floating + DeckMotion.delta(previous, a) * 10 / (1.5 * .pi)))
                        detent(DeckMotion.step(floating, current: level))
                    } else { floating = Double(level); feedback.prime() }
                    previous = a
                }.onEnded { _ in previous = nil })
        }.aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .ignore).accessibilityLabel("Playback volume")
            .accessibilityValue("\(level) out of 10")
            .accessibilityAdjustableAction { direction in detent(level + (direction == .increment ? 1 : -1)) }
    }
}

struct DeckButtonStyle: ButtonStyle {
    let feedback: DeckFeedback
    var engaged = false
    var round = false
    var onPress: (() -> Void)?
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || engaged
        let shape = RoundedRectangle(cornerRadius: round ? 100 : 5, style: .continuous)
        configuration.label
            .opacity(enabled || engaged ? 1 : 0.43)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LinearGradient(stops: [
                .init(color: Color(white: down ? 0.55 : 1), location: 0),
                .init(color: Color(white: down ? 0.72 : 0.89), location: 0.085),
                .init(color: Color(white: down ? 0.86 : 0.76), location: 0.94),
                .init(color: Color(white: down ? 0.95 : 0.66), location: 1)
            ], startPoint: .top, endPoint: .bottom), in: shape)
            .overlay(shape.stroke(.black.opacity(0.38), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.38), radius: down ? 0.3 : 1.4, y: down ? 0 : 1.6)
            .offset(y: configuration.isPressed ? 3.5 : (engaged ? 2 : 0))
            .animation(.easeOut(duration: configuration.isPressed ? 0.045 : 0.095), value: configuration.isPressed)
            .contentShape(shape)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    onPress?()
                    feedback.push()
                } else if !engaged {
                    feedback.release()
                }
            }
    }
}
