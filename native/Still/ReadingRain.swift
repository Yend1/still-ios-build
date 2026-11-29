import AVFAudio
import SwiftUI

@MainActor
final class ReadingRain: ObservableObject {
    private var engine: AVAudioEngine?
    private var interruption: (any NSObjectProtocol)?

    func play(volume: Double) throws {
        if engine != nil { setVolume(volume); return }
        try Task.checkCancellation()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(StillRainSampleRate), channels: 2) else {
            throw BookError.invalid("Couldn’t prepare rain audio.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let source = StillRainSource(seed: UInt64.random(in: UInt64.min...UInt64.max))
        let node = AVAudioSourceNode(format: format, renderBlock: source.renderBlock)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = Float(volume)
        do { try engine.start() }
        catch {
            try? session.setActive(false)
            throw error
        }
        self.engine = engine
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self, weak engine] notification in
            guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            Task { @MainActor in
                guard let self, let engine, self.engine === engine else { return }
                if type == .began {
                    engine.pause()
                } else if shouldResume && !engine.isRunning {
                    do {
                        try session.setActive(true)
                        try engine.start()
                    } catch { self.stop() }
                }
            }
        }
    }

    func setVolume(_ volume: Double) { engine?.mainMixerNode.outputVolume = Float(volume) }

    func stop() {
        if let interruption { NotificationCenter.default.removeObserver(interruption); self.interruption = nil }
        guard engine != nil else { return }
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
