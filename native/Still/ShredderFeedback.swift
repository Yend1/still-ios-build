import CoreHaptics
import UIKit

@MainActor final class ShredderFeedback {
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var fallback: UIImpactFeedbackGenerator?
    private var lastPulse = 0.0

    enum Mode { case idle, shredding }
    private var idlePulses: Task<Void, Never>?

    func play(_ mode: Mode, enabled: Bool) {
        guard enabled else { stop(); return }
        stopPattern()
        let cutting = mode == .shredding
        let impact = UIImpactFeedbackGenerator(style: cutting ? .heavy : .soft)
        impact.prepare()
        if cutting { impact.impactOccurred(intensity: 1) }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            startFallback(mode, impact)
            return
        }
        do {
            let engine: CHHapticEngine
            if let running = self.engine {
                engine = running
            } else {
                engine = try CHHapticEngine()
                engine.playsHapticsOnly = true
                try engine.start()
                self.engine = engine
            }
            let cycle = 0.48
            let motor = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: cutting ? 0.74 : 0.16),
                .init(parameterID: .hapticSharpness, value: cutting ? 0.30 : 0.08)
            ], relativeTime: 0, duration: cycle)
            let teeth = [0.02, 0.135, 0.255, 0.37].map { time in
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: 0.9),
                    .init(parameterID: .hapticSharpness, value: 0.66)
                ], relativeTime: time)
            }
            let pattern = try CHHapticPattern(events: cutting ? [motor] + teeth : [motor], parameters: [])
            let player = try engine.makeAdvancedPlayer(with: pattern)
            player.loopEnabled = true
            player.loopEnd = cycle
            try player.start(atTime: CHHapticTimeImmediate)
            self.player = player
        } catch {
            startFallback(mode, impact)
        }
    }

    private func startFallback(_ mode: Mode, _ impact: UIImpactFeedbackGenerator) {
        if mode == .shredding {
            fallback = impact
        } else {
            idlePulses = Task {
                while !Task.isCancelled {
                    impact.impactOccurred(intensity: 0.15)
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                }
            }
        }
    }

    func tick(_ time: Double) {
        if let fallback, time - lastPulse > 0.16 {
            fallback.impactOccurred(intensity: 0.82)
            lastPulse = time
        }
    }

    private func stopPattern() {
        idlePulses?.cancel()
        idlePulses = nil
        fallback = nil
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }

    func stop() {
        stopPattern()
        engine?.stop(completionHandler: nil)
        engine = nil
    }
}
