import AVFAudio
import XCTest
@testable import Still

final class DeckTransportTests: XCTestCase {
    func testReelFeelFollowsEachRevolutionAndSpeed() {
        let resting = ReelFeel.moving(at: 0, speed: 0, recording: true)
        XCTAssertEqual(resting, .still)
        let record = ReelFeel.moving(at: 0, speed: 1, recording: true)
        let play = ReelFeel.moving(at: 0, speed: 1, recording: false)
        XCTAssertGreaterThan(record.level, 0)
        XCTAssertLessThan(record.level, play.level)
        XCTAssertEqual(record, ReelFeel.moving(at: 6, speed: 1, recording: true))
        XCTAssertGreaterThan(record.level, ReelFeel.moving(at: 3, speed: 1, recording: true).level)
        let winding = ReelFeel.moving(at: 0, speed: DeckScan.maximum, recording: false)
        XCTAssertGreaterThan(winding.level, play.level)
        XCTAssertGreaterThan(winding.texture, play.texture)
        for i in 0...360 {
            let seconds = Double(i) / 60
            let forward = ReelFeel.moving(at: seconds, speed: 24, recording: false)
            let backwards = ReelFeel.moving(at: 6 - seconds, speed: 24, recording: false)
            XCTAssertEqual(forward, backwards)
            XCTAssertLessThanOrEqual(forward.level, 0.52)
        }
    }

    func testRockerAccelerationBoundsAndDirection() {
        let forward = DeckScan(direction: .forward, origin: 50, started: 10, resume: false)
        let reverse = DeckScan(direction: .rewind, origin: 50, started: 10, resume: true)
        XCTAssertEqual(forward.position(at: 10, duration: 100).speed, 10)
        XCTAssertEqual(forward.position(at: 10, duration: 100).time, 50)
        XCTAssertEqual(forward.position(at: 10.1, duration: 100).time, 51.15556, accuracy: 0.001)
        XCTAssertEqual(reverse.position(at: 10.1, duration: 100).time, 48.84444, accuracy: 0.001)
        XCTAssertEqual(forward.position(at: 10.45, duration: 100).speed, 24, accuracy: 0.001)
        XCTAssertEqual(forward.position(at: 10.45, duration: 100).time, 57.65, accuracy: 0.001)
        XCTAssertEqual(reverse.position(at: 11.45, duration: 100).time, 18.35, accuracy: 0.001)
        XCTAssertEqual(reverse.position(at: 13, duration: 100).speed, 24)
        XCTAssertEqual(reverse.position(at: 13, duration: 100).time, 0)
        XCTAssertEqual(forward.position(at: 13, duration: 100).time, 100)
    }

    func testBriefTapOnlyAppliesMinimumOnReleaseAndClampsAtEnds() {
        let forward = DeckScan(direction: .forward, origin: 12, started: 0, resume: false)
        let reverse = DeckScan(direction: .rewind, origin: 12, started: 0, resume: true)
        XCTAssertLessThan(forward.position(at: 0.03, duration: 20).time, 13)
        XCTAssertEqual(forward.position(at: 0.03, duration: 20, released: true).time, 13)
        XCTAssertEqual(reverse.position(at: 0.03, duration: 20, released: true).time, 11)
        XCTAssertEqual(forward.position(at: 0.03, duration: 12.4, released: true).time, 12.4)
        let nearStart = DeckScan(direction: .rewind, origin: 0.3, started: 0, resume: false)
        XCTAssertEqual(nearStart.position(at: 0.03, duration: 20, released: true).time, 0)
        XCTAssertEqual(reverse.position(at: 0.2, duration: 20, released: true).time,
                       reverse.position(at: 0.2, duration: 20).time)
    }

    @MainActor func testReleasePreservesPlaybackStateAndStopCancels() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
        buffer.frameLength = 8000
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: 8000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            for _ in 0..<60 { try file.write(from: buffer) }
        }
        let deck = VoiceDeck()
        defer { deck.closeControls() }
        deck.select(DeckFile(url: url, date: Date()))
        deck.scrub(to: 30)
        XCTAssertTrue(deck.beginScan(.forward))
        XCTAssertFalse(deck.beginScan(.rewind))
        try await Task.sleep(nanoseconds: 120_000_000)
        deck.finishScan()
        XCTAssertGreaterThanOrEqual(deck.elapsed, 31)
        XCTAssertEqual(deck.mode, .paused)
        deck.play()
        XCTAssertEqual(deck.mode, .playing)
        XCTAssertTrue(deck.beginScan(.rewind))
        let origin = try XCTUnwrap(deck.scan).origin
        try await Task.sleep(nanoseconds: 120_000_000)
        deck.finishScan()
        XCTAssertLessThanOrEqual(deck.elapsed, origin - 1)
        XCTAssertEqual(deck.mode, .playing)
        XCTAssertTrue(deck.beginScan(.forward))
        deck.pressStop()
        deck.finishScan()
        XCTAssertEqual(deck.mode, .ready)
        XCTAssertNil(deck.scan)
        XCTAssertEqual(deck.elapsed, 0)
    }

    func testMechanicalSamplesAndMotor() throws {
        let source = StillDeckSource()
        let render = source.renderBlock
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192))
        buffer.frameLength = 8192
        let data = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: 8192)
        func samples() -> [Float] {
            var quiet = ObjCBool(false), timestamp = AudioTimeStamp()
            XCTAssertEqual(render(&quiet, &timestamp, buffer.frameLength, buffer.mutableAudioBufferList), noErr)
            XCTAssertTrue(data.allSatisfy { $0.isFinite && abs($0) < 1 })
            return Array(data)
        }
        source.gain = 1
        for effect: StillDeckSound in [.record, .play, .pause, .stop, .detent, .rocker, .release, .brake, .restart] {
            source.strike(effect)
            let clip = samples()
            XCTAssertTrue(clip.prefix(1000).contains { abs($0) > 0.001 })
            XCTAssertTrue(clip.suffix(128).allSatisfy { $0 == 0 })
            if effect == .stop {
                XCTAssertTrue(clip.prefix(44).contains { abs($0) > 0.1 })
                XCTAssertTrue(clip[1410..<1550].contains { abs($0) > 0.1 })
            }
        }
        func crossings() -> Int {
            let s = samples()
            return (4096..<s.count).filter { s[$0 - 1] < 0 && s[$0] >= 0 }.count
        }
        source.speed = 0.15
        let slow = crossings()
        source.speed = 1
        XCTAssertGreaterThan(crossings(), slow)
        source.gain = 0
        source.strike(.record)
        XCTAssertTrue(samples().allSatisfy { $0 == 0 })
        source.reset()
        source.gain = 1
        XCTAssertTrue(samples().allSatisfy { $0 == 0 })
    }
}
