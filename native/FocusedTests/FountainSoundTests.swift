import AVFAudio
import XCTest
@testable import Still

final class FountainSoundTests: XCTestCase {
    func testPresetAttenuatesLouderMediaAndRespectsQuietAndMute() {
        let target = 0.5
        XCTAssertEqual(FountainVolume.gain(target: target, reference: 0.5, output: 1), 0.25)
        XCTAssertEqual(FountainVolume.gain(target: target, reference: 0.5, output: 0.5), 0.5)
        XCTAssertEqual(FountainVolume.gain(target: target, reference: 0.5, output: 0.125), 0.5)
        XCTAssertEqual(FountainVolume.gain(target: target, reference: 0.5, output: 0), 0)
        XCTAssertEqual(FountainVolume.gain(target: 0, reference: 0.5, output: 1), 0)
    }

    func testMovementControlsSoundAndRestIsSilent() {
        func stroke(_ distance: CGFloat, _ force: CGFloat = 0.4, _ across: CGFloat = 0) -> NibMotion {
            NibMotion(distance: distance, elapsed: 0.01, force: force, tilt: 0.65, acrossNib: across)
        }
        XCTAssertEqual(stroke(0).level, 0)
        XCTAssertGreaterThan(stroke(4).brightness, stroke(1).brightness)
        XCTAssertGreaterThan(stroke(4, 1).level, stroke(4, 0.1).level)
        XCTAssertGreaterThan(stroke(4, 0.4, 1).brightness, stroke(4, 0.4, 0).brightness)
    }

    func testAudioProducesFiniteSamplesAndFadesWhenMotionStops() throws {
        let source = StillNibSource()
        let render = source.renderBlock
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192))
        buffer.frameLength = 8192
        var quiet = ObjCBool(false), timestamp = AudioTimeStamp()
        source.updateLevel(0.12, brightness: 0.5)
        XCTAssertEqual(render(&quiet, &timestamp, buffer.frameLength, buffer.mutableAudioBufferList), noErr)
        let data = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: 8192)
        XCTAssertTrue(data.allSatisfy { $0.isFinite && abs($0) < 1 })
        XCTAssertTrue(data.prefix(2205).contains { abs($0) > 0.0001 })
        XCTAssertTrue(data.suffix(128).allSatisfy { $0 == 0 })
        source.updateLevel(0, brightness: 0)
        XCTAssertEqual(render(&quiet, &timestamp, buffer.frameLength, buffer.mutableAudioBufferList), noErr)
        XCTAssertTrue(quiet.boolValue)
    }
}
