import XCTest
@testable import Still

@MainActor final class NotebookRainTests: XCTestCase {
    private final class RecordingAudio: RainAudio {
        var hasSource = false
        var starts = 0
        var stops = 0
        var volume = 0.0
        func play(volume: Double) {
            starts += 1
            self.volume = volume
            hasSource = true
        }
        func setVolume(_ volume: Double) { self.volume = volume }
        func stop() { stops += 1; hasSource = false }
    }

    func testNotebookRainIsOptInAndPreferencesAreSeparateFromBooks() throws {
        let suite = "rain-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "still.books.autoRain")
        defaults.set(0.13, forKey: "still.books.rainVolume")
        let audio = RecordingAudio()
        let mixer = RainPlayback(audio: audio)
        let writing = NotebookRainSession(defaults: defaults, playback: mixer)
        writing.update(open: true, foreground: true)
        XCTAssertFalse(writing.enabled)
        XCTAssertEqual(writing.volume, 0.45)
        XCTAssertEqual(audio.starts, 0)
        writing.autoStart = true
        writing.volume = 0.72
        writing.update(open: false, foreground: true)
        let reopened = NotebookRainSession(defaults: defaults, playback: mixer)
        reopened.update(open: true, foreground: true)
        XCTAssertTrue(reopened.enabled)
        XCTAssertEqual(audio.volume, 0.72)
        XCTAssertEqual(audio.starts, 1)
        XCTAssertEqual(defaults.double(forKey: "still.books.rainVolume"), 0.13)
        XCTAssertTrue(defaults.bool(forKey: "still.books.autoRain"))
        reopened.update(open: false, foreground: true)
        XCTAssertEqual(audio.stops, 1)
    }

    func testPageAndPanelChangesKeepRainRunningAndSceneExitStopsIt() throws {
        let suite = "rain-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = RecordingAudio()
        let writing = NotebookRainSession(defaults: defaults, playback: RainPlayback(audio: audio))
        writing.update(open: true, foreground: true)
        writing.setEnabled(true)
        for _ in 0..<4 { writing.update(open: true, foreground: true) }
        writing.volume = 0.6
        XCTAssertEqual(audio.starts, 1)
        XCTAssertEqual(audio.volume, 0.6)
        writing.update(open: true, foreground: false)
        XCTAssertEqual(audio.stops, 1)
        writing.update(open: true, foreground: true)
        XCTAssertEqual(audio.starts, 2)
        writing.update(open: false, foreground: true)
        writing.update(open: true, foreground: true)
        XCTAssertFalse(writing.enabled)
        XCTAssertEqual(audio.stops, 2)
        XCTAssertEqual(audio.starts, 2)
    }

    func testBookAndNotebookHandoffSharesOneSourceAndRespectsTheForegroundVolume() throws {
        let audio = RecordingAudio()
        let mixer = RainPlayback(audio: audio)
        let book = UUID(), notebook = UUID()
        try mixer.play(for: book, volume: 0.3)
        try mixer.play(for: notebook, volume: 0.8)
        XCTAssertEqual(audio.starts, 1)
        mixer.setVolume(0.22, for: book)
        XCTAssertEqual(audio.volume, 0.8)
        mixer.stop(for: notebook)
        XCTAssertEqual(audio.volume, 0.22)
        XCTAssertEqual(audio.stops, 0)
        mixer.stop(for: book)
        mixer.stop(for: notebook)
        XCTAssertEqual(audio.stops, 1)
    }
}
