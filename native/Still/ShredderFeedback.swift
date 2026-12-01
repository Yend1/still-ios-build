import CoreHaptics
import UIKit

@MainActor final class ShredderFeedback {
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var fallback: UIImpactFeedbackGenerator?
    private var lastPulse = 0.0

    func grip(enabled: Bool) {
        stop()
        guard enabled else { return }
        let impact = UIImpactFeedbackGenerator(style: .heavy)
        impact.prepare()
        impact.impactOccurred(intensity: 1)
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            fallback = impact
            return
        }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            try engine.start()
            let cycle = 0.48
            let motor = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: 0.74),
                .init(parameterID: .hapticSharpness, value: 0.30)
            ], relativeTime: 0, duration: cycle)
            let teeth = [0.02, 0.135, 0.255, 0.37].map { time in
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: 0.9),
                    .init(parameterID: .hapticSharpness, value: 0.66)
                ], relativeTime: time)
            }
            let pattern = try CHHapticPattern(events: [motor] + teeth, parameters: [])
            let player = try engine.makeAdvancedPlayer(with: pattern)
            player.loopEnabled = true
            player.loopEnd = cycle
            try player.start(atTime: CHHapticTimeImmediate)
            self.engine = engine
            self.player = player
        } catch {
            fallback = impact
        }
    }

    func tick(_ time: Double) {
        if let fallback, time - lastPulse > 0.16 {
            fallback.impactOccurred(intensity: 0.82)
            lastPulse = time
        }
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        engine?.stop(completionHandler: nil)
        engine = nil
        fallback = nil
    }
}
