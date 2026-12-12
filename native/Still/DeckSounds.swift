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

    // All changes to the audio graph run on queue. Keep the source connected
    // during a take, but reset it to silence before opening the microphone.
    private var originalBuffer: TimeInterval?
    private var originalHaptics: Bool?

    private func restorePreferences(_ session: AVAudioSession) {
        if let originalBuffer { try? session.setPreferredIOBufferDuration(originalBuffer) }
        if let originalHaptics { try? session.setAllowHapticsAndSystemSoundsDuringRecording(originalHaptics) }
        originalBuffer = nil
        originalHaptics = nil
    }

    private func stopOutput() {
        engine?.stop()
        engine = nil
        source.reset()
    }

    private func startOutput() throws {
        let audio = AVAudioEngine()
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1) else { return }
        let node = AVAudioSourceNode(format: mono, renderBlock: source.renderBlock)
        audio.attach(node)
        audio.connect(node, to: audio.mainMixerNode, format: mono)
        try audio.start()
        engine = audio
    }

    func prepare() {
        queue.async { [self] in
            let session = AVAudioSession.sharedInstance()
            if engine?.isRunning == true && session.category == .playback { return }
            stopOutput()
            restorePreferences(session)
            do {
                try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
                try startOutput()
            } catch { stopOutput() }
        }
    }

    func prepareForCapture(haptics: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                stopOutput()
                let session = AVAudioSession.sharedInstance()
                do {
                    if originalBuffer == nil { originalBuffer = session.preferredIOBufferDuration }
                    if originalHaptics == nil { originalHaptics = session.allowHapticsAndSystemSoundsDuringRecording }
                    try session.setCategory(.playAndRecord, mode: .default, options: .allowBluetoothA2DP)
                    try? session.setPreferredIOBufferDuration(0.005)
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(haptics)
                    try session.setActive(true)
                    if session.currentRoute.outputs.first?.portType == .builtInReceiver {
                        try? session.overrideOutputAudioPort(.speaker)
                    }
                    // Failure to play effects must never prevent a recording.
                    try? startOutput()
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func close() {
        queue.async { [self] in
            stopOutput()
            let session = AVAudioSession.sharedInstance()
            restorePreferences(session)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
