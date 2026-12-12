import XCTest
@testable import Still

@MainActor final class VoiceTitleTests: XCTestCase {
    func testFallbackNamesTheSubjectAndSkipsFiller() {
        XCTAssertEqual(VoiceTitle.fallback("Um. Okay. Remind me to measure the bracket mounting holes."), "Measure the bracket mounting holes")
        XCTAssertNil(VoiceTitle.fallback("Um, uh. Okay."))
        XCTAssertNil(VoiceTitle.fallback(""))
        XCTAssertTrue(PageAttachment.safe(VoiceTitle.clean("Bracket: left/right")!))
    }

    func testPendingJobSurvivesFailureAndManualRenameWins() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try DeckFiles.directory().appendingPathComponent(UUID().uuidString + ".m4a")
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let failed = expectation(description: "first attempt")
        let first = VoiceNoteNaming(defaults: defaults) { _ in
            failed.fulfill()
            throw CocoaError(.fileReadUnknown)
        }
        first.enqueue(url)
        await fulfillment(of: [failed], timeout: 4)
        let updated = expectation(description: "restored pending job")
        let token = NotificationCenter.default.addObserver(forName: VoiceNoteNaming.changed, object: nil, queue: .main) { _ in updated.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }
        let retry = VoiceNoteNaming(defaults: defaults) { _ in "Bracket mounting holes" }
        retry.resume()
        await fulfillment(of: [updated], timeout: 4)
        XCTAssertEqual(defaults.dictionary(forKey: VoiceNoteNaming.titlesKey)?[url.lastPathComponent] as? String, "Bracket mounting holes")
        XCTAssertEqual(try Data(contentsOf: url), Data([1]))

        let started = expectation(description: "title generation started")
        let finished = expectation(description: "generation finished")
        var release: CheckedContinuation<Void, Never>?
        let late = VoiceNoteNaming(defaults: defaults) { _ in
            await withCheckedContinuation { release = $0; started.fulfill() }
            finished.fulfill()
            return "Obsolete suggestion"
        }
        late.enqueue(url)
        await fulfillment(of: [started], timeout: 4)
        late.forget(url)
        release?.resume()
        await fulfillment(of: [finished], timeout: 4)
        XCTAssertNil(defaults.dictionary(forKey: VoiceNoteNaming.titlesKey)?[url.lastPathComponent])
    }
}
