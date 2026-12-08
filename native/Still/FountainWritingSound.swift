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

struct FountainVolume {
    static let key = "still.experimental.fountainVolume"
    static let defaultTarget = 0.5
    static let referenceKey = "still.experimental.fountainVolumeReference"
    static let defaultReference: Float = 0.5

    // Attenuate the nib when media volume exceeds the level used to set the preset.
    // Never amplify the signal to fight a low system volume.
    static func gain(target: Double, reference: Float, output: Float) -> Float {
        guard target.isFinite, output.isFinite, target > 0, output > 0 else { return 0 }
        let baseline = reference.isFinite && reference > 0 ? min(1, reference) : defaultReference
        return Float(min(1, target)) * min(1, baseline / output)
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

    private var volumeObservation: NSKeyValueObservation?
    private var isPreviewing = false

    func begin() {
        source.updateLevel(0, brightness: 0)
        queue.async { [self] in
            isPreviewing = false
            startEngine()
        }
    }

    private func startEngine() {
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
            engine = audio
            applyVolume()
            volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
                self?.refreshVolume()
            }
            try audio.start()
            applyVolume()
        } catch { stopEngine() }
    }

    private func applyVolume() {
        let target = (UserDefaults.standard.object(forKey: FountainVolume.key) as? NSNumber)?.doubleValue
        let reference = UserDefaults.standard.float(forKey: FountainVolume.referenceKey)
        engine?.mainMixerNode.outputVolume = FountainVolume.gain(
            target: target ?? FountainVolume.defaultTarget, reference: reference, output: AVAudioSession.sharedInstance().outputVolume)
    }

    func calibrateVolume() {
        let output = AVAudioSession.sharedInstance().outputVolume
        if output > 0 { UserDefaults.standard.set(output, forKey: FountainVolume.referenceKey) }
        refreshVolume()
    }

    private func refreshVolume() {
        queue.async { [self] in applyVolume() }
    }

    func preview() {
        queue.async { [self] in
            startEngine()
            guard engine != nil else { return }
            isPreviewing = true
            let expected = generation
            // A pair of strokes uses the same motion model and friction source as the Pencil.
            for tick in 0..<48 {
                queue.asyncAfter(deadline: .now() + Double(tick) * 0.02) { [self] in
                    guard isPreviewing, expected == generation else { return }
                    let phase = CGFloat(tick % 24) / 18
                    let pace = phase < 1 ? sin(.pi * phase) : 0
                    let motion = NibMotion(distance: 4 * pace, elapsed: 0.02,
                                           force: 0.4 + 0.3 * pace, tilt: 0.7, acrossNib: pace)
                    source.updateLevel(motion.level, brightness: motion.brightness)
                    if tick == 47 {
                        isPreviewing = false
                        stopEngine()
                    }
                }
            }
        }
    }

    func cancelPreview() {
        queue.async { [self] in
            guard isPreviewing else { return }
            isPreviewing = false
            source.updateLevel(0, brightness: 0)
            stopEngine()
        }
    }

    private func stopEngine() {
        volumeObservation = nil
        engine?.stop()
        engine = nil
    }

    func end() {
        source.updateLevel(0, brightness: 0)
        queue.async { [self] in
            let expected = generation
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                guard expected == generation else { return }
                stopEngine()
            }
        }
    }
}
