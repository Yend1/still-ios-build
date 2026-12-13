import AVFoundation
import CryptoKit

struct DeckTrack: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var start: Double = 0
    var level = 100
    var muted = false
    var solo = false
    var audioExtension: String? = nil
    var steps: UInt16? = nil
    var plays: Int? = nil
    var cycles: Int { plays ?? 1 }
}

struct DeckMix: Codable, Equatable {
    var version = 1
    var tracks = [DeckTrack(name: "Original")]
    var bpm: Int? = nil
    static let limit = 12

    func gain(_ i: Int) -> Float {
        let t = tracks[i]
        return t.muted || (!t.solo && tracks.contains(where: \.solo)) ? 0 : Float(t.level) / 100
    }

    func validate() throws {
        guard (1...2).contains(version), (40...240).contains(tempo), (1...Self.limit).contains(tracks.count),
              Set(tracks.map(\.id)).count == tracks.count,
              tracks.allSatisfy({ track in
                  guard track.steps != 0, (1...64).contains(track.cycles) else { return false }
                  if let ext = track.audioExtension, !DeckMusic.extensions.contains(ext) { return false }
                  return !track.name.isEmpty && track.name.count <= 48 &&
                  (0...100).contains(track.level) && (0...86400).contains(track.start) })
        else { throw MixError.invalid }
    }

    // Track one stays exactly where earlier versions saved it. Never overwrite it with a bounce.
    static func folder(_ original: URL) -> URL {
        let key = SHA256.hash(data: Data(original.lastPathComponent.utf8)).map { String(format: "%02x", $0) }.joined()
        return original.deletingLastPathComponent().appendingPathComponent(".mix-" + key, isDirectory: true)
    }

    func source(_ i: Int, _ original: URL) -> URL {
        i == 0 ? original : Self.folder(original).appendingPathComponent(tracks[i].id.uuidString + "." + (tracks[i].audioExtension ?? "m4a"))
    }

    static func read(_ original: URL) throws -> Self {
        let folder = folder(original)
        let file = folder.appendingPathComponent("mix.json")
        guard FileManager.default.fileExists(atPath: folder.path) else { return Self() }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw MixError.invalid }
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        let mix = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        try mix.validate()
        for i in mix.tracks.indices {
            let values = try mix.source(i, original).resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink == false, values.isRegularFile == true else { throw MixError.invalid }
        }
        return mix
    }

    func save(_ original: URL) throws {
        try validate()
        let folder = Self.folder(original)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("mix.json"), options: .atomic)
    }

    // A pending overdub is itself a playable top-level recording. If committing fails,
    // leave that file in Recordings so the performer can recover the take.
    func appending(_ take: URL, at start: Double, to original: URL) throws -> Self {
        guard try AVAudioFile(forReading: take).length > 0 else { throw MixError.empty }
        var next = self
        // Leave a monitored solo group audible and include the new part on playback.
        let solo = tracks.contains(where: \.solo)
        next.tracks.append(DeckTrack(name: "Track \(tracks.count + 1)", start: start, solo: solo))
        try next.validate()
        try FileManager.default.createDirectory(at: Self.folder(original), withIntermediateDirectories: true)
        let target = next.source(tracks.count, original)
        try FileManager.default.copyItem(at: take, to: target)
        do { try next.save(original) }
        catch { try? FileManager.default.removeItem(at: target); throw error }
        try? FileManager.default.removeItem(at: take)
        return next
    }

    static func move(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder(to).path) else { throw CocoaError(.fileWriteFileExists) }
        try fm.moveItem(at: from, to: to)
        do {
            if fm.fileExists(atPath: folder(from).path) { try fm.moveItem(at: folder(from), to: folder(to)) }
        } catch { try? fm.moveItem(at: to, to: from); throw error }
    }

    static func remove(_ url: URL) throws {
        let fm = FileManager.default
        let dir = folder(url)
        guard fm.fileExists(atPath: dir.path) else { try fm.removeItem(at: url); return }
        let staging = dir.appendingPathComponent("original-" + UUID().uuidString)
        try fm.moveItem(at: url, to: staging)
        do { try fm.removeItem(at: dir) }
        catch { try? fm.moveItem(at: staging, to: url); throw error }
    }

    // Render only for sharing, transcription and placement. Live fader changes never re-encode audio.
    static func snapshot(_ original: URL) async throws -> URL {
        let mix = try read(original)
        if mix.tracks.count == 1 && mix.gain(0) == 1 && mix.tracks[0].start == 0 &&
            mix.tracks[0].steps == nil && mix.tracks[0].cycles == 1 { return original }
        let timeline = AVMutableComposition()
        var levels = [AVMutableAudioMixInputParameters]()
        for i in mix.tracks.indices {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: try mix.playable(i, original), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let input = try await asset.loadTracks(withMediaType: .audio).first,
                  let output = timeline.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MixError.invalid }
            let range = try await input.load(.timeRange)
            var offset = CMTime(seconds: mix.tracks[i].start, preferredTimescale: 44100)
            guard range.duration.seconds > 0, range.duration.seconds * Double(mix.tracks[i].cycles) <= 86400
            else { throw MusicError.longLoop }
            for _ in 0..<mix.tracks[i].cycles {
                try output.insertTimeRange(range, of: input, at: offset)
                offset = CMTimeAdd(offset, range.duration)
            }
            let parameters = AVMutableAudioMixInputParameters(track: output)
            parameters.setVolume(mix.gain(i), at: .zero)
            levels.append(parameters)
        }
        let balance = AVMutableAudioMix()
        balance.inputParameters = levels
        guard let session = AVAssetExportSession(asset: timeline, presetName: AVAssetExportPresetAppleM4A) else { throw MixError.invalid }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Mix-" + UUID().uuidString + ".m4a")
        session.audioMix = balance
        session.outputFileType = .m4a
        session.outputURL = url
        await session.export()
        guard session.status == .completed, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: url)
            throw session.error ?? MixError.invalid
        }
        return url
    }
}

enum MixError: LocalizedError {
    case invalid, empty, schedule
    var errorDescription: String? {
        switch self {
        case .invalid: return "The mix is incomplete or has an unsupported format."
        case .empty: return "The microphone did not capture a usable take."
        case .schedule: return "The audio device couldn’t start all tracks together."
        }
    }
}

// AVAudioRecorder and AVAudioPlayer both expose the output device clock.
// Start every active stream on the same deadline. Re-cue from recorded time
// after a hold, so UI ticks and time spent holding never accumulate as drift.
final class DeckTransport {
    private let players: [AVAudioPlayer]
    private var origin = 0.0
    private(set) var deadline = 0.0
    private var speed = 1.0
    private var click: AVAudioPlayer?
    let duration: Double
    private let starts: [Double]
    private let repeats: [Int]
    private let ends: [Double]
    private var clock = 0
    var position: Double { min(duration, origin + max(0, players[clock].deviceCurrentTime - deadline) * speed) }

    init(_ mix: DeckMix, _ url: URL) throws {
        try mix.validate()
        let audio = try mix.tracks.indices.map { try AVAudioPlayer(contentsOf: mix.playable($0, url)) }
        players = audio
        starts = mix.tracks.map(\.start)
        repeats = mix.tracks.map(\.cycles)
        ends = try mix.tracks.indices.map { i in
            let length = audio[i].duration * Double(mix.tracks[i].cycles)
            guard length > 0 && (mix.tracks[i].cycles == 1 || length <= 86400) else { throw MusicError.longLoop }
            return mix.tracks[i].start + length
        }
        duration = ends.max() ?? 0
    }

    func balance(_ mix: DeckMix, volume: Int) {
        for i in players.indices { players[i].volume = mix.gain(i) * Float(volume) / 10 }
    }

    func pause() { click?.stop(); click = nil; for p in players { p.stop() } }

    func start(at time: Double, microphone: AVAudioRecorder? = nil, rate: Double = 1,
               monitor: AVAudioPlayer? = nil, preRoll: Double = 0) throws {
        pause()
        origin = time
        speed = microphone == nil ? rate : 1
        click = monitor
        let active = players.indices.filter { time < ends[$0] }
        for i in active {
            let p = players[i]
            p.enableRate = speed != 1
            if p.enableRate { p.rate = Float(speed) }
            let local = max(0, time - starts[i])
            p.numberOfLoops = max(0, repeats[i] - 1 - Int(local / p.duration))
            p.currentTime = local.truncatingRemainder(dividingBy: p.duration)
            guard p.prepareToPlay() else { throw MixError.schedule }
        }
        clock = active.max { ends[$0] < ends[$1] } ?? 0
        let now = microphone?.deviceCurrentTime ?? players[clock].deviceCurrentTime
        deadline = now + (microphone == nil ? 0.045 : 0.085) + preRoll
        if let monitor, !monitor.play(atTime: deadline - preRoll) { pause(); throw MixError.schedule }
        for i in active {
            guard players[i].play(atTime: deadline + max(0, starts[i] - time) / speed) else {
                pause(); throw MixError.schedule
            }
        }
        if let microphone, !microphone.record(atTime: deadline) { pause(); throw MixError.schedule }
    }
}
