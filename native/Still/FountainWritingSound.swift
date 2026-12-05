import AVFAudio
import UIKit

struct NibMotion {
    let level: Float
    let brightness: Float

    init(distance: CGFloat, elapsed: TimeInterval, force: CGFloat, tilt: CGFloat, acrossNib: CGFloat) {
        guard elapsed > 0, elapsed <= 0.15, distance.isFinite, distance > 0 else {
            level = 0; brightness = 0
            return
        }
        let speed = distance / elapsed
        let movement = max(0, speed - 2)
        let pace = movement / (movement + 190)
        let pressure = force.isFinite ? min(1, max(0, force)) : 0.45
        let angle = tilt.isFinite ? min(.pi / 2, max(0, tilt)) : .pi / 2
        let direction = acrossNib.isFinite ? min(1, abs(acrossNib)) : 0
        level = Float(0.19 * sqrt(pace) * (0.65 + 0.35 * pressure))
        brightness = Float(min(1, 0.12 + 0.68 * pace + 0.15 * direction * cos(angle) + 0.05 * pressure))
    }
}

// Engine setup never runs in the Pencil event handler. Only the two friction
// parameters and their revision cross into the Core Audio render callback.
final class FountainPlayback: @unchecked Sendable {
    static let shared = FountainPlayback()
    static let setting = "still.experimental.fountainSound"
    let source = StillNibSource()
    private let queue = DispatchQueue(label: "still.fountain-audio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var generation: UInt = 0

    func begin() {
        source.updateLevel(0, brightness: 0)
        queue.async { [self] in
            generation &+= 1
            if engine?.isRunning == true { return }
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1) else { return }
            let audio = AVAudioEngine()
            let node = AVAudioSourceNode(format: format, renderBlock: source.renderBlock)
            audio.attach(node)
            audio.connect(node, to: audio.mainMixerNode, format: format)
            do {
                let session = AVAudioSession.sharedInstance()
                if session.category == .soloAmbient { try session.setCategory(.ambient) }
                try audio.start()
                engine = audio
            } catch { audio.stop(); engine = nil }
        }
    }

    func end() {
        source.updateLevel(0, brightness: 0)
        queue.async { [self] in
            let expected = generation
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                guard expected == generation else { return }
                engine?.stop()
                engine = nil
            }
        }
    }
}

