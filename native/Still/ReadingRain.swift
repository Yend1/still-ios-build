import AVFAudio
import SwiftUI

@MainActor
protocol RainAudio: AnyObject {
    var hasSource: Bool { get }
    func play(volume: Double) throws
    func setVolume(_ volume: Double)
    func stop()
}

@MainActor
final class ReadingRain: RainAudio {
    private var engine: AVAudioEngine?
    private var interruption: (any NSObjectProtocol)?
    var hasSource: Bool { engine != nil }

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

/// A single continuous source serves the foreground reading/writing sessions.
/// A disappearing reader cannot silence a notebook that just took over.
@MainActor final class RainPlayback {
    static let shared = RainPlayback(audio: ReadingRain())
    private let audio: RainAudio
    private var clients: [(id: UUID, volume: Double)] = []

    init(audio: RainAudio) { self.audio = audio }

    func play(for id: UUID, volume: Double) throws {
        try Task.checkCancellation()
        let volume = Self.volume(volume)
        if !audio.hasSource { try audio.play(volume: volume) }
        else { audio.setVolume(volume) }
        clients.removeAll { $0.id == id }
        clients.append((id, volume))
    }

    func setVolume(_ volume: Double, for id: UUID) {
        guard let index = clients.firstIndex(where: { $0.id == id }) else { return }
        clients[index].volume = Self.volume(volume)
        if index == clients.count - 1 { audio.setVolume(clients[index].volume) }
    }

    func stop(for id: UUID) {
        guard let index = clients.firstIndex(where: { $0.id == id }) else { return }
        clients.remove(at: index)
        if clients.isEmpty { audio.stop() }
        else if index == clients.count, let front = clients.last { audio.setVolume(front.volume) }
    }

    static func volume(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0.45 }
}
