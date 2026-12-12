import AVFAudio

/// Owned only by the full recorder. Playback inside notebook attachments
/// continues to manage its own session.
final class DeckSounds: @unchecked Sendable {
    static let levelKey = "voice.mechanicalVolume"
    static let defaultLevel = 0.55
    private let queue = DispatchQueue(label: "still.deck.output", qos: .userInitiated)
    private let source = StillDeckSource()
    private var engine: AVAudioEngine?

    func setLevel(_ level: Double) {
        source.gain = Float(level)
    }

    func strike(_ sound: StillDeckSound) {
        source.strike(sound)
    }

    func wind(_ fraction: Double) {
        source.speed = Float(fraction)
    }

    func prepare(afterStop: Bool = false) {
        queue.async { [self] in
            if engine?.isRunning != true {
                engine?.stop()
                source.reset()
                let audio = AVAudioEngine()
                guard let mono = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1) else { return }
                let node = AVAudioSourceNode(format: mono, renderBlock: source.renderBlock)
                audio.attach(node)
                audio.connect(node, to: audio.mainMixerNode, format: mono)
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
                    try audio.start()
                    engine = audio
                } catch {
                    engine = nil
                    return
                }
            }
            if afterStop { source.strike(.stop) }
        }
    }

    func silenceForCapture() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                engine?.stop()
                engine = nil
                source.reset()
                continuation.resume()
            }
        }
    }

    func close() {
        queue.async { [self] in
            guard let engine else { return }
            engine.stop()
            self.engine = nil
            source.reset()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
