import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

extension UTType {
    static let stillMix = UTType(exportedAs: "com.personal.still.mix", conformingTo: .data)
}

/// Length-prefixed metadata followed by the original bytes for each track and a SHA-256 trailer.
/// No paths from an archive are used for extraction.
struct DeckArchive: Codable {
    let title: String
    let ext: String
    let mix: DeckMix
    let sizes: [Int]
    private static let magic = Data("STILLMIX1".utf8)
    private static let fm = FileManager.default

    static func write(_ original: URL, title: String) throws -> URL {
        let mix = try DeckMix.read(original)
        let files = mix.tracks.indices.map { mix.source($0, original) }
        let sizes = try files.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        let header = try JSONEncoder().encode(Self(title: title, ext: original.pathExtension, mix: mix, sizes: sizes))
        let output = fm.temporaryDirectory.appendingPathComponent("Still-" + UUID().uuidString + ".stillmix")
        var finished = false
        defer { if !finished { try? fm.removeItem(at: output) } }
        try magic.write(to: output)
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        try file.seekToEnd()
        var digest = SHA256()
        var size = UInt32(header.count).bigEndian
        try file.write(contentsOf: withUnsafeBytes(of: &size) { Data($0) })
        try file.write(contentsOf: header)
        digest.update(data: header)
        for i in files.indices {
            let input = try FileHandle(forReadingFrom: files[i])
            defer { try? input.close() }
            try copy(input, file, count: sizes[i], digest: &digest)
        }
        try file.write(contentsOf: Data(digest.finalize()))
        try file.synchronize()
        finished = true
        return output
    }

    private static func copy(_ input: FileHandle, _ output: FileHandle, count: Int, digest: inout SHA256) throws {
        guard count > 0 else { throw MixError.invalid }
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: min(remaining, 262144)), !data.isEmpty else { throw MixError.invalid }
            try output.write(contentsOf: data)
            digest.update(data: data)
            remaining -= data.count
        }
    }

    static func restore(_ url: URL, into folder: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let total = try file.seekToEnd()
        try file.seek(toOffset: 0)
        guard try file.read(upToCount: magic.count) == magic,
              let bytes = try file.read(upToCount: 4), bytes.count == 4 else { throw MixError.invalid }
        let length = bytes.reduce(0) { $0 * 256 + Int($1) }
        guard length > 0, length <= 65536, let header = try file.read(upToCount: length), header.count == length else { throw MixError.invalid }
        let archive = try JSONDecoder().decode(Self.self, from: header)
        try archive.mix.validate()
        guard archive.sizes.count == archive.mix.tracks.count,
              archive.sizes.allSatisfy({ (1...4_294_967_296).contains($0) }),
              UInt64(magic.count + 4 + length + 32 + archive.sizes.reduce(0, +)) == total,
              archive.ext.range(of: "^[a-zA-Z0-9]{1,8}$", options: .regularExpression) != nil,
              UTType(filenameExtension: archive.ext)?.conforms(to: .audio) == true
        else { throw MixError.invalid }
        var digest = SHA256()
        digest.update(data: header)
        let staging = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let original = staging.appendingPathComponent("Audio." + archive.ext)
        try archive.mix.save(original)
        for i in archive.sizes.indices {
            let target = archive.mix.source(i, original)
            try Data().write(to: target)
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            try copy(file, output, count: archive.sizes[i], digest: &digest)
        }
        guard try file.read(upToCount: 32) == Data(digest.finalize()) else { throw MixError.invalid }
        for i in archive.sizes.indices {
            let audio = try AVAudioFile(forReading: archive.mix.source(i, original))
            guard audio.length > 0 else { throw MixError.invalid }
        }
        let title = String(archive.title.prefix(44))
        var index = 1
        while true {
            let suffix = index == 1 ? "" : " \(index)"
            let output = try DeckFiles.destination(in: folder, name: title + suffix, ext: archive.ext)
            if !fm.fileExists(atPath: output.path), !fm.fileExists(atPath: DeckMix.folder(output).path) {
                try DeckMix.move(original, to: output)
                return output
            }
            index += 1
        }
    }
}
