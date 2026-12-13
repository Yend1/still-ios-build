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

    @MainActor func testLessonUsesRealBundledMixWithoutEditingTheUsersAudio() throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "MorningLight", withExtension: "stillmix"))
        let restored = try DeckArchive.restore(resource, into: dir)
        let mix = try DeckMix.read(restored)
        XCTAssertEqual(mix.tracks.map(\.level), [80, 65, 35])
        XCTAssertEqual(mix.tracks.map(\.start), [0, 6, 18])
        let demo = MixLesson()
        defer { demo.finish() }
        demo.start(volume: 1)
        XCTAssertTrue(demo.playing, demo.problem ?? "")
        demo.update(volume: 1) { $0.level = 125 }
        XCTAssertEqual(demo.practice.tracks[2].level, 100)
        demo.update(volume: 1) { $0.muted = true }
        XCTAssertEqual(demo.practice.gain(2), 0)
        demo.update(volume: 1) { $0.solo = true; $0.muted = false }
        XCTAssertEqual(demo.practice.gain(1), 0)
        demo.pause()
        XCTAssertFalse(demo.playing)
        XCTAssertEqual(try DeckMix.read(restored), mix)
    }

    func testScriptedPerformanceAndHoldUseSameTimeline() {
        XCTAssertEqual(MixCue(t: 4).segment, 0)
        XCTAssertTrue(MixCue(t: 4).mix)
        XCTAssertEqual(MixCue(t: 5).status, "ARMED 3")
        XCTAssertEqual(MixCue(t: 6.5).position, 18)
        XCTAssertTrue(MixCue(t: 7).recording)
        XCTAssertEqual(MixCue(t: 9).position, MixCue(t: 10.5).position)
        XCTAssertEqual(MixCue(t: 9.5).segment, 0)
        XCTAssertEqual(MixCue(t: 10.6).position, 20.6, accuracy: 0.001)
        XCTAssertEqual(MixCue(t: 17).level, 100)
        XCTAssertEqual(MixCue(t: 19.5).level, 35)
        XCTAssertEqual(MixCue(t: 21).part, .solo)
        XCTAssertEqual(MixCue(t: 22.1).part, .finish)
    }

    @MainActor func testDemoPauseReplayAndTakeover() async throws {
        let lesson = MixLesson()
        defer { lesson.finish() }
        lesson.demonstrate(volume: 1)
        // The simulator may not schedule the first frame before a single sleep
        // expires. Wait for a real cue advance, then prove pause freezes it.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while lesson.time == 0 && lesson.playing && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        lesson.pause()
        let paused = lesson.time
        XCTAssertGreaterThan(paused, 0, lesson.problem ?? "")
        try await Task.sleep(nanoseconds: 110_000_000)
        XCTAssertEqual(lesson.time, paused)
        lesson.demonstrate(volume: 1, replay: true)
        XCTAssertEqual(lesson.time, 0)
        lesson.tryIt(volume: 1)
        XCTAssertTrue(lesson.manual)
        XCTAssertFalse(lesson.playing)
        XCTAssertEqual(lesson.practice.gain(2), 0.35, accuracy: 0.001)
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
