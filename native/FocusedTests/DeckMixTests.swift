import AVFoundation
import XCTest
@testable import Still

final class DeckMixTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func tone(_ name: String, _ hz: Double) throws -> URL {
        let url = dir.appendingPathComponent(name + ".m4a")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
        ])
        let data = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
        data.frameLength = 44100
        let channel = try XCTUnwrap(data.floatChannelData)[0]
        for i in 0..<44100 { channel[i] = 0.25 * Float(sin(Double(i) * 2 * .pi * hz / 44100)) }
        try file.write(from: data)
        return url
    }

    private func amplitude(_ url: URL, _ hz: Double, at time: Double) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let n = Int(rate / 10)
        let data = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(n)))
        file.framePosition = Int64(time * rate)
        try file.read(into: data)
        let channel = try XCTUnwrap(data.floatChannelData)[0]
        XCTAssertEqual(Int(data.frameLength), n)
        var real = 0.0, imag = 0.0
        for i in 0..<Int(data.frameLength) {
            let angle = Double(i) * 2 * .pi * hz / rate
            real += Double(channel[i]) * cos(angle)
            imag += Double(channel[i]) * sin(angle)
        }
        return 2 * hypot(real, imag) / Double(n)
    }

    func testMP3BeatRepeatMixdownAndBackup() async throws {
        let pulse = try XCTUnwrap(Bundle(for: DeckMixTests.self).url(forResource: "Pulse", withExtension: "mp3"))
        let original = try Data(contentsOf: pulse)
        let root = try DeckMusic.create([pulse], in: dir)
        let second = try DeckMusic.create([pulse, pulse], in: dir)
        XCTAssertNotEqual(root, second)
        XCTAssertEqual(try DeckMix.read(second).tracks.count, 2)
        var mix = try DeckMusic.adding([pulse], to: root, in: DeckMix.read(root), at: 0.5)
        XCTAssertEqual(try Data(contentsOf: mix.source(1, root)), original)
        mix.bpm = 120
        mix.tracks[1].steps = 0x1111
        mix.tracks[1].plays = 2
        try mix.save(root)
        XCTAssertEqual(try DeckTransport(mix, root).duration, 4.5, accuracy: 0.02)
        XCTAssertEqual(try PracticeClick.make(bpm: 120).duration, 2, accuracy: 0.001)
        let render = try await DeckMix.snapshot(root)
        defer { try? FileManager.default.removeItem(at: render) }
        for time in [0.08, 0.58, 1.08, 2.58, 4.08] {
            XCTAssertGreaterThan(try amplitude(render, 660, at: time), 0.025)
        }
        for time in [0.35, 0.85, 2.35, 3.85] {
            XCTAssertLessThan(try amplitude(render, 660, at: time), 0.005)
        }
        let backup = try DeckArchive.write(root, title: "Pulse")
        defer { try? FileManager.default.removeItem(at: backup) }
        let restored = try DeckArchive.restore(backup, into: dir)
        XCTAssertEqual(try DeckMix.read(restored), mix)
        XCTAssertEqual(try Data(contentsOf: mix.source(1, restored)), original)
        XCTAssertEqual(try Data(contentsOf: root), original)
    }

    @MainActor func testDiscKeepsItsAngleThroughStopReselectAndEndOfPlayback() async throws {
        let clip = DeckFile(url: try tone("Reel", 440), date: Date())
        let deck = VoiceDeck()
        defer { deck.closeControls() }
        deck.select(clip)
        deck.scrub(to: 0.75)
        XCTAssertEqual(deck.reelDegrees, 45, accuracy: 0.001)
        deck.pressStop()
        XCTAssertEqual(deck.elapsed, 0)
        XCTAssertEqual(deck.reelDegrees, 45, accuracy: 0.001)
        // Saving a new take also selects it and cues the counter again.
        deck.select(clip)
        deck.scrub(to: 0.5)
        XCTAssertEqual(deck.reelDegrees, 75, accuracy: 0.001)
        deck.scrub(to: 0.25)
        XCTAssertEqual(deck.reelDegrees, 60, accuracy: 0.001)
        deck.play()
        XCTAssertEqual(deck.mode, .playing)
        deck.pressStop()
        XCTAssertEqual(deck.reelDegrees, 60, accuracy: 0.001)
        deck.play()
        let deadline = Date().addingTimeInterval(6)
        while deck.mode == .playing && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(deck.mode, .ready)
        XCTAssertEqual(deck.elapsed, 0)
        XCTAssertEqual(deck.reelDegrees, 60 + deck.duration * 60, accuracy: 0.001)
    }

    @MainActor func testGuitarPracticeAndImportOnLoadedSong() async throws {
        let pulse = try XCTUnwrap(Bundle(for: DeckMixTests.self).url(forResource: "Pulse", withExtension: "mp3"))
        let song = try DeckMusic.create([pulse], in: dir)
        let deck = VoiceDeck()
        defer { deck.closeControls() }
        deck.select(DeckFile(url: song, date: Date()))
        await deck.importParts([pulse], at: 0)
        XCTAssertEqual(deck.mix.tracks.count, 2)
        guard deck.mix.tracks.count == 2 else { return }
        var edit = deck.mix
        edit.bpm = 80
        edit.tracks[0].steps = 0x0101
        edit.tracks[0].plays = 32
        edit.tracks[1].steps = 0x1010
        edit.tracks[1].plays = 32
        try deck.applyArrangement(edit)
        XCTAssertEqual(deck.duration, 96, accuracy: 0.02)
        deck.practiceRate = 0.75
        deck.loopA = 6
        deck.loopB = 12
        deck.loopOn = true
        deck.metronome = true
        deck.play()
        XCTAssertEqual(deck.mode, .playing)
        XCTAssertEqual(deck.elapsed, 6, accuracy: 0.1)
        deck.pressStop()
        XCTAssertEqual(deck.elapsed, 0)
        XCTAssertEqual(deck.selected, song)
        XCTAssertEqual(try DeckMix.read(song), edit)
        deck.select(nil)
        XCTAssertNil(deck.selected)
        XCTAssertEqual(try DeckMix.read(song), edit)
    }

    func testInvalidBatchDoesNotChangeSong() throws {
        let root = try tone("Original", 220)
        let mix = DeckMix()
        try mix.save(root)
        let invalid = dir.appendingPathComponent("broken.mp3")
        try Data([1,2,3]).write(to: invalid)
        XCTAssertThrowsError(try DeckMusic.adding([root, invalid], to: root, in: mix, at: 0))
        XCTAssertThrowsError(try DeckMusic.adding(Array(repeating: root, count: 12), to: root, in: mix, at: 0))
        XCTAssertEqual(try DeckMix.read(root), mix)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: DeckMix.folder(root).path), ["mix.json"])
    }

    func testRenderedOffsetBalanceMuteSoloAndImmutablePageCopy() async throws {
        let root = try tone("Rain", 400)
        let original = try Data(contentsOf: root)
        var mix = try DeckMix.read(root).appending(tone("Voice", 900), at: 0.5, to: root)
        mix.tracks[1].name = "Harmony"
        mix.tracks[1].level = 40
        try mix.save(root)
        XCTAssertEqual(try DeckMix.read(root), mix)
        let snapshot = try await DeckMix.snapshot(root)
        defer { try? FileManager.default.removeItem(at: snapshot) }
        let draft = try PendingPageAttachment.prepare(from: snapshot, for: UUID(), title: "Rain")
        let pageCopy = draft.temporary.appendingPathComponent(snapshot.lastPathComponent)
        let base = try amplitude(snapshot, 400, at: 0.2)
        XCTAssertGreaterThan(base, 0.08)
        XCTAssertLessThan(try amplitude(snapshot, 900, at: 0.2), 0.005)
        XCTAssertEqual(try amplitude(snapshot, 900, at: 0.7) / base, 0.4, accuracy: 0.06)
        XCTAssertGreaterThan(try amplitude(snapshot, 900, at: 1.2), 0.025)
        mix.tracks[1].muted = true
        try mix.save(root)
        let muted = try await DeckMix.snapshot(root)
        defer { try? FileManager.default.removeItem(at: muted) }
        XCTAssertLessThan(try amplitude(muted, 900, at: 0.7), 0.005)
        mix.tracks[1].muted = false
        mix.tracks[1].solo = true
        try mix.save(root)
        let solo = try await DeckMix.snapshot(root)
        defer { try? FileManager.default.removeItem(at: solo) }
        XCTAssertLessThan(try amplitude(solo, 400, at: 0.7), 0.005)
        XCTAssertGreaterThan(try amplitude(solo, 900, at: 0.7), 0.025)
        XCTAssertEqual(try Data(contentsOf: root), original)
        try DeckMix.remove(root)
        withExtendedLifetime(draft) {
            XCTAssertEqual(try? Data(contentsOf: pageCopy), try? Data(contentsOf: snapshot))
        }
    }

    func testArchiveRestoreDoesNotReplaceOriginalAndRejectsCorruption() throws {
        let root = try tone("Demo", 440)
        var mix = try DeckMix.read(root).appending(tone("Second", 880), at: 0.125, to: root)
        mix.tracks[1].name = "Double"
        mix.tracks[0].level = 55
        mix.tracks[1].muted = true
        try mix.save(root)
        let backup = try DeckArchive.write(root, title: "Demo")
        defer { try? FileManager.default.removeItem(at: backup) }
        let restored = try DeckArchive.restore(backup, into: dir)
        XCTAssertNotEqual(restored, root)
        XCTAssertEqual(try DeckMix.read(restored), mix)
        for i in mix.tracks.indices {
            XCTAssertEqual(try Data(contentsOf: mix.source(i, restored)), try Data(contentsOf: mix.source(i, root)))
        }
        let renamed = dir.appendingPathComponent("New.m4a")
        try DeckMix.move(restored, to: renamed)
        XCTAssertEqual(try DeckMix.read(renamed), mix)
        var bytes = try Data(contentsOf: backup)
        bytes[bytes.count - 40] ^= 1
        try bytes.write(to: backup)
        XCTAssertThrowsError(try DeckArchive.restore(backup, into: dir))
        XCTAssertEqual(try DeckMix.read(root), mix)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 4)
    }

    @MainActor func testReopenSeekLiveBalanceAndRemove() throws {
        let root = try tone("Demo", 440)
        _ = try DeckMix.read(root).appending(tone("Second", 880), at: 0.25, to: root)
        let deck = VoiceDeck()
        defer { deck.closeControls() }
        let file = DeckFile(url: root, date: Date())
        deck.select(file)
        deck.trackIndex = 1
        deck.play()
        deck.editTrack { $0.level = 27 }
        XCTAssertEqual(deck.mode, .playing)
        deck.scrub(to: 0.4)
        deck.arm()
        XCTAssertTrue(deck.armed)
        XCTAssertEqual(deck.elapsed, 0.4, accuracy: 0.1)
        deck.pressStop()
        XCTAssertFalse(deck.armed)
        deck.select(file)
        XCTAssertEqual(deck.mix.tracks.last?.level, 27)
        deck.trackIndex = 1
        deck.removeTrack()
        XCTAssertEqual(try DeckMix.read(root).tracks.count, 1)
        XCTAssertTrue(deck.canPlay)
    }

    func testFailedCommitPreservesTakeAndOriginal() throws {
        let root = try tone("Demo", 400)
        let take = try tone("Recovery", 600)
        let mix = try DeckMix.read(root)
        XCTAssertThrowsError(try mix.appending(take, at: -1, to: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))
        XCTAssertEqual(try DeckMix.read(root).tracks.count, 1)
    }
}
