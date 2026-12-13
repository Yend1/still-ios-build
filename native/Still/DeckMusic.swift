import AVFoundation
import UniformTypeIdentifiers
import CryptoKit

enum MusicError: LocalizedError {
    case capacity(Int), unsupported(String), pattern, longLoop
    var errorDescription: String? {
        switch self {
        case .capacity(let n): return "Choose up to \(n) more files. A mix can hold 12 tracks."
        case .unsupported(let name): return "Can’t open \(name). Choose an unprotected MP3, M4A, WAV, AIFF or CAF file."
        case .pattern: return "Tap at least one step for each beat pattern."
        case .longLoop: return "Use fewer repeats. Each part can play for up to 24 hours."
        }
    }
}

enum DeckMusic {
    static let extensions = Set(["mp3", "m4a", "wav", "aif", "aiff", "caf"])
    static let formats = extensions.sorted().compactMap { UTType(filenameExtension: $0) }

    // Copy from Files before decoding. Security-scoped URLs may be cloud backed.
    // Never modify or remove the user's source, even when importing from Still.
    private static func copy(_ source: URL, to url: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              extensions.contains(source.pathExtension.lowercased()) else { throw MusicError.unsupported(source.lastPathComponent) }
        try FileManager.default.copyItem(at: source, to: url)
        guard let f = try? AVAudioFile(forReading: url), f.length > 0,
              f.processingFormat.channelCount <= 2, (8000...192000).contains(f.processingFormat.sampleRate),
              let data = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 2048),
              (try? f.read(into: data)) != nil, data.frameLength > 0,
              let player = try? AVAudioPlayer(contentsOf: url), player.duration > 0
        else { throw MusicError.unsupported(source.lastPathComponent) }
    }

    private static func title(_ source: URL) -> String {
        let s = source.deletingPathExtension().lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return s.isEmpty ? "Sound" : String(s.prefix(48))
    }

    static func create(_ sources: [URL], in folder: URL) throws -> URL {
        guard let first = sources.first, sources.count <= DeckMix.limit else { throw MusicError.capacity(DeckMix.limit) }
        let fm = FileManager.default
        let stem = title(first)
        let dir = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let ext = first.pathExtension.lowercased()
        guard extensions.contains(ext) else { throw MusicError.unsupported(first.lastPathComponent) }
        let temp = dir.appendingPathComponent("Root." + ext)
        try copy(first, to: temp)
        var mix = DeckMix()
        mix.tracks[0].name = stem
        if sources.count > 1 {
            mix.tracks[0].level = 75
            _ = try adding(Array(sources.dropFirst()), to: temp, in: mix, at: 0)
        } else { try mix.save(temp) }
        try? fm.setAttributes([.creationDate: Date()], ofItemAtPath: temp.path)
        var suffix = 1
        while true {
            let name = suffix == 1 ? stem : "\(stem) \(suffix)"
            let dest = try DeckFiles.destination(in: folder, name: name, ext: ext)
            if !fm.fileExists(atPath: dest.path), !fm.fileExists(atPath: DeckMix.folder(dest).path) {
                try DeckMix.move(temp, to: dest)
                return dest
            }
            suffix += 1
        }
    }

    static func adding(_ sources: [URL], to original: URL, in current: DeckMix, at start: Double) throws -> DeckMix {
        let available = DeckMix.limit - current.tracks.count
        guard !sources.isEmpty, sources.count <= available else { throw MusicError.capacity(available) }
        let fm = FileManager.default
        let folder = DeckMix.folder(original)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw MixError.invalid }
        var next = current
        next.version = 2
        var created = [URL]()
        do {
            for source in sources {
                try Task.checkCancellation()
                let ext = source.pathExtension.lowercased()
                guard extensions.contains(ext) else { throw MusicError.unsupported(source.lastPathComponent) }
                let track = DeckTrack(name: title(source), start: start, level: 75,
                                      solo: current.tracks.contains(where: \.solo), audioExtension: ext)
                next.tracks.append(track)
                let file = next.source(next.tracks.count - 1, original)
                created.append(file)
                try copy(source, to: file)
            }
            try next.validate()
            try next.save(original)
            return next
        } catch {
            for file in created { try? fm.removeItem(at: file) }
            throw error
        }
    }
}

extension DeckMix {
    var tempo: Int { bpm ?? 100 }

    // Cache just one bar, never the whole performance. Playback, overdubs,
    // waveforms and mixdown all read this same PCM data. Backups keep originals.
    func playable(_ i: Int, _ original: URL) throws -> URL {
        let track = tracks[i]
        let url = source(i, original)
        guard let steps = track.steps else { return url }
        guard steps != 0 else { throw MusicError.pattern }
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let token = "\(url.path)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values.fileSize ?? 0)|\(track.id)|\(tempo)|\(steps)"
        let key = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        let dest = fm.temporaryDirectory.appendingPathComponent("StillBar-" + key + ".caf")
        if fm.fileExists(atPath: dest.path) { return dest }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.channelCount <= 2, (8000...192000).contains(format.sampleRate) else { throw MixError.invalid }
        let frames = Int((240 * format.sampleRate / Double(tempo)).rounded())
        guard let sample = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { throw MixError.invalid }
        try file.read(into: sample)
        output.frameLength = AVAudioFrameCount(frames)
        guard sample.frameLength > 0, let data = sample.floatChannelData, let out = output.floatChannelData else { throw MixError.invalid }
        var hits: [Int] = []
        for index in 0..<16 where (steps & (UInt16(1) << index)) != 0 { hits.append(index * frames / 16) }
        hits.append(frames)
        for c in 0..<Int(format.channelCount) {
            out[c].update(repeating: 0, count: frames)
            for (start, end) in zip(hits, hits.dropFirst()) {
                let n = min(end - start, Int(sample.frameLength))
                out[c].advanced(by: start).update(from: data[c], count: n)
                let fade = min(Int(format.sampleRate * 0.002), n / 2)
                for j in 0..<fade { out[c][start + n - j - 1] *= Float(j) / Float(fade) }
            }
        }
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? fm.removeItem(at: temp) }
        do {
            let audio = try AVAudioFile(forWriting: temp, settings: format.settings)
            try audio.write(from: output)
        }
        do { try fm.moveItem(at: temp, to: dest) }
        catch { if !fm.fileExists(atPath: dest.path) { throw error } }
        return dest
    }
}
