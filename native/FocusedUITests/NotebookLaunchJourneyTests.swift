import XCTest

@MainActor final class NotebookLaunchJourneyTests: XCTestCase {
    func testPlaceMoveAndPlayVoiceNote() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--focused-notebook-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        // Three seconds of mono 8 kHz PCM with a changing amplitude.
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ n: T) {
            var value = n.littleEndian
            withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) }
        }
        append(UInt32(48036)); wav.append(Data("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(8000)); append(UInt32(16000))
        append(UInt16(2)); append(UInt16(16)); wav.append(Data("data".utf8)); append(UInt32(48000))
        for i in 0..<24000 { append(Int16(i % 256 * 64)) }
        app.launchEnvironment["STILL_TEST_VOICE_WAV"] = wav.base64EncodedString()
        app.launch()
        showTools(in: app)
        tapButton("editor-voice-note", in: app)
        // List row labels also contain the recording date.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Notebook audio test")).firstMatch
        waitForHittable(row, in: app)
        row.tap()
        let placement = app.descendants(matching: .any)["attachment-placement"].firstMatch
        waitForHittable(placement, in: app)
        placement.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        let clip = app.buttons["notebook-page-attachment"].firstMatch
        waitForHittable(clip, in: app)
        clip.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'playing'"), object: clip)], timeout: 4), .completed)
        let y = clip.frame.midY
        let start = clip.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        start.press(forDuration: 0.12, thenDragTo: start.withOffset(CGVector(dx: 15, dy: 75)))
        XCTAssertGreaterThan(clip.frame.midY, y + 30)
        showTools(in: app)
        tapButton("Next page", in: app)
        tapButton("Previous page", in: app)
        waitForHittable(clip, in: app)
        XCTAssertGreaterThan(clip.frame.midY, y + 30)
    }

    private func waitForMicrophone(in app: XCUIApplication) {
        // On a newly booted simulator the system alert can arrive well after
        // the first two seconds. Do not miss it or wait for it on later takes.
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let disc = app.buttons["Recording disc"].firstMatch
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if disc.exists { return }
            if prompt.exists {
                let allow = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK"])).firstMatch
                if allow.waitForExistence(timeout: 5) { allow.tap(); break }
            }
            Thread.sleep(forTimeInterval: 0.35)
        }
        XCTAssertTrue(disc.waitForExistence(timeout: 60))
    }

    func testSongKeepsPartsWhenRewindingAndChangingViews() throws {
        let app = launch(posture: "closed")
        tapButton("sticky-voice-note", in: app)
        waitForHittable(app.buttons["Open a song"], in: app)
        waitForHittable(app.buttons["Add audio"], in: app)
        tapButton("Record", in: app)
        waitForMicrophone(in: app)
        Thread.sleep(forTimeInterval: 2)
        tapButton("Stop and save", in: app)
        waitForHittable(app.buttons["song-part-1"], in: app)
        tapButton("Back to start", in: app)
        tapButton("Record another part", in: app)
        waitForHittable(app.buttons["Stop and save"], in: app)
        Thread.sleep(forTimeInterval: 1)
        let take = XCTAttachment(screenshot: app.screenshot())
        take.name = "Song recording"
        take.lifetime = .keepAlways
        add(take)
        tapButton("Stop and save", in: app)
        waitForHittable(app.buttons["song-part-2"], in: app)
        XCTAssertTrue(app.buttons["song-part-1"].exists)
        tapButton("Mute part 2", in: app)
        waitForHittable(app.buttons["Unmute part 2"], in: app)
        tapButton("song-part-2", in: app)
        waitForHittable(app.buttons["Beat & timing"], in: app)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Song parts"
        proof.lifetime = .keepAlways
        add(proof)
        tapButton("Reel", in: app)
        let lcd = app.descendants(matching: .any)["Recorder display"].firstMatch
        waitForHittable(lcd, in: app)
        XCTAssertTrue((lcd.value as? String)?.contains("MIX 2 TRK") == true)
        tapButton("Song", in: app)
        waitForHittable(app.buttons["Unmute part 2"], in: app)
        tapButton("All songs and new recording", in: app)
        tapButton("continue-song", in: app)
        waitForHittable(app.buttons["Unmute part 2"], in: app)
    }

    func testGuitarCountInAndArrange() throws {
        let app = launch(posture: "closed")
        tapButton("sticky-voice-note", in: app)
        tapButton("Reel", in: app)
        tapButton("Practice", in: app)
        func toggle(_ title: String) {
            let item = app.switches[title].firstMatch
            waitForHittable(item, in: app)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.50)).tap()
        }
        toggle("Count in four beats")
        toggle("Metronome")
        tapButton("Done", in: app)
        tapButton("Record", in: app)
        waitForMicrophone(in: app)
        let disc = app.buttons["Recording disc"].firstMatch
        XCTAssertTrue(disc.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 4)
        tapButton("Stop", in: app)
        waitForHittable(app.buttons["Play"], in: app)
        let lcd = app.descendants(matching: .any)["Recorder display"].firstMatch
        lcd.tap()
        tapButton("Arrange", in: app)
        toggle("Make a beat")
        tapButton("Step 2", in: app)
        XCTAssertEqual(app.buttons["Step 2"].value as? String, "On")
        tapButton("Preview mix", in: app)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "16-step preview"
        proof.lifetime = .keepAlways
        add(proof)
        tapButton("Save", in: app)
        waitForHittable(app.buttons["mix-track-1"].firstMatch, in: app)
        tapButton("Record", in: app)
        XCTAssertTrue(disc.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 4)
        tapButton("Stop", in: app)
        waitForHittable(app.buttons["Play"], in: app)
        XCTAssertTrue((lcd.value as? String)?.contains("MIX 2 TRK") == true)
        tapButton("Recordings", in: app)
        waitForHittable(app.buttons["Import audio"], in: app)
        tapButton("New recording", in: app)
        waitForHittable(app.buttons["Record"], in: app)
        XCTAssertFalse(app.buttons["Play"].isEnabled)
    }

    func testOverdubWithThreeHoldsAndMixFromBothDesks() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        for posture in ["closed", "flat"] {
            let app = launch(posture: posture)
            tapButton(posture == "closed" ? "sticky-voice-note" : "library-voice-note", in: app)
            tapButton("Reel", in: app)
            tapButton("Record", in: app)
            waitForMicrophone(in: app)
            let disc = app.buttons["Recording disc"].firstMatch
            let lcd = app.descendants(matching: .any)["Recorder display"].firstMatch
            XCTAssertTrue(disc.waitForExistence(timeout: 60))
            Thread.sleep(forTimeInterval: 4)
            tapButton("Stop", in: app)
            waitForHittable(app.buttons["Play"], in: app)
            let middle = CGVector(dx: 0.5, dy: 0.5)
            app.descendants(matching: .any)["Fast forward"].firstMatch.coordinate(withNormalizedOffset: middle).press(forDuration: 0.08)
            lcd.tap()
            // First tap opens the actual mixer without a tutorial or a practice session.
            waitForHittable(app.buttons["mix-track-1"].firstMatch, in: app)
            tapButton("Add track", in: app)
            tapButton("Record a take", in: app)
            XCTAssertTrue((lcd.value as? String)?.contains("ARMED 2") == true)
            tapButton("Record", in: app)
            XCTAssertTrue(disc.waitForExistence(timeout: 60))
            for _ in 0..<3 {
                Thread.sleep(forTimeInterval: 0.45)
                disc.coordinate(withNormalizedOffset: middle).press(forDuration: 0.75)
                XCTAssertEqual(disc.value as? String, "Recording")
            }
            tapButton("Stop", in: app)
            waitForHittable(app.buttons["Play"], in: app)
            XCTAssertTrue((lcd.value as? String)?.contains("MIX 2 TRK") == true)
            lcd.tap()
            let row = app.buttons["mix-track-2"].firstMatch
            waitForHittable(row, in: app)
            row.tap()
            let reel = app.descendants(matching: .any)["Track level"].firstMatch
            waitForHittable(reel, in: app)
            let right = reel.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5))
            let top = reel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.13))
            right.press(forDuration: 0.15, thenDragTo: top)
            let adjusted = try XCTUnwrap(Int(reel.value as? String ?? ""))
            XCTAssertLessThan(adjusted, 100)
            XCTAssertGreaterThan(adjusted, 0)
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                XCUIDevice.shared.orientation = orientation
                waitForHittable(row, in: app)
                XCTAssertEqual(reel.value as? String, String(adjusted))
                tapButton("Mute", in: app)
                XCTAssertTrue((row.value as? String)?.contains("muted") == true)
                tapButton("Solo", in: app)
                XCTAssertTrue((row.value as? String)?.contains("solo") == true)
                tapButton("Solo", in: app)
                let proof = XCTAttachment(screenshot: app.screenshot())
                proof.name = "Mixer \(posture) \(orientation.rawValue)"
                proof.lifetime = .keepAlways
                add(proof)
            }
            tapButton("Done", in: app)
            tapButton("Play", in: app)
            waitForHittable(app.buttons["Pause"], in: app)
            tapButton("Stop", in: app)
            // At zero, Record alone must add another take and retain the mix.
            tapButton("Record", in: app)
            XCTAssertTrue(disc.waitForExistence(timeout: 60))
            Thread.sleep(forTimeInterval: 1)
            tapButton("Stop", in: app)
            waitForHittable(app.buttons["Play"], in: app)
            XCTAssertTrue((lcd.value as? String)?.contains("MIX 3 TRK") == true)
            lcd.tap()
            waitForHittable(app.buttons["mix-track-3"].firstMatch, in: app)
            XCTAssertTrue(app.buttons["mix-track-1"].firstMatch.exists)
            XCTAssertTrue(row.exists)
            tapButton("Arrange", in: app)
            XCTAssertTrue(app.switches["Make a beat"].firstMatch.waitForExistence(timeout: 5))
            tapButton("Cancel", in: app)
            app.terminate()
        }
    }

    func testHoldingRecordingDiscExcludesHeldTimeFromSavedTake() throws {
        let app = launch(posture: "closed")
        tapButton("sticky-voice-note", in: app)
        tapButton("Reel", in: app)
        tapButton("Record", in: app)
        waitForMicrophone(in: app)
        let disc = app.buttons["Recording disc"].firstMatch
        XCTAssertTrue(disc.waitForExistence(timeout: 60))
        let display = app.descendants(matching: .any)["Recorder display"].firstMatch
        func seconds() throws -> Int {
            let fields = try XCTUnwrap(display.value as? String).components(separatedBy: ", ")
            let clock = try XCTUnwrap(fields.dropFirst().first)
            let numbers = clock.split(separator: ":").compactMap { Int($0) }
            return try XCTUnwrap(numbers.first) * 60 + (try XCTUnwrap(numbers.last))
        }
        // Bracket each counter read. UI automation may spend seconds waiting
        // for controls after Stop, which is not part of the recorded take.
        func sample() throws -> (seconds: Int, start: TimeInterval, end: TimeInterval) {
            let start = ProcessInfo.processInfo.systemUptime
            let value = try seconds()
            return (value, start, ProcessInfo.processInfo.systemUptime)
        }
        let before = try sample()
        disc.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 4)
        XCTAssertEqual(disc.value as? String, "Recording")
        disc.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.53)).press(forDuration: 3)
        XCTAssertEqual(disc.value as? String, "Recording")
        let resumed = try seconds()
        let running = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? seconds()).map { $0 > resumed } ?? false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [running], timeout: 5), .completed)
        let after = try sample()
        let recorded = Double(after.seconds - before.seconds)
        let omitted = 7.0
        // The readout reports whole seconds and the synthesized touch events
        // land between display refreshes.
        XCTAssertGreaterThanOrEqual(recorded, after.start - before.end - omitted - 1.25)
        XCTAssertLessThanOrEqual(recorded, after.end - before.start - omitted + 1.25)
        let stop = app.buttons["Stop"]
        // Stop must cut off the take on contact, even if the user keeps
        // the key depressed. A release-only action adds four seconds.
        let stopHold = 4.0
        stop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: stopHold)
        let stoppedBy = ProcessInfo.processInfo.systemUptime
        waitForHittable(app.buttons["Play"], in: app)
        let duration = try seconds()
        XCTAssertGreaterThan(duration, before.seconds)
        XCTAssertGreaterThanOrEqual(duration, after.seconds - 1)
        // Use real touches on each end rather than the VoiceOver skip action.
        let forward = app.descendants(matching: .any)["Fast forward"].firstMatch
        let backward = app.descendants(matching: .any)["Rewind"].firstMatch
        XCTAssertTrue(forward.waitForExistence(timeout: 5))
        XCTAssertTrue(backward.exists)
        let middle = CGVector(dx: 0.5, dy: 0.5)
        forward.coordinate(withNormalizedOffset: middle).press(forDuration: 0.12)
        let advanced = try seconds()
        XCTAssertGreaterThan(advanced, 0)
        XCTAssertLessThanOrEqual(advanced, duration)
        XCTAssertTrue((display.value as? String)?.hasPrefix("PAUSED") == true)
        backward.coordinate(withNormalizedOffset: middle).press(forDuration: 0.12)
        XCTAssertLessThan(try seconds(), advanced)
        XCTAssertTrue(app.buttons["Play"].isEnabled)
        // Check the file over the entire measured interval, including both holds.
        // The last UI counter sample can lag the audio clock during a busy frame.
        XCTAssertLessThanOrEqual(Double(duration - before.seconds), stoppedBy - before.start - omitted - stopHold + 1.25)
    }

    func testDoubleTapPageNameAndNotebookName() throws {
        continueAfterFailure = false
        let editor = launchNotebookApp()
        tapButton("Page overview", in: editor)
        let page = editor.descendants(matching: .any)["page-title-2"].firstMatch
        waitForHittable(page, in: editor)
        page.doubleTap()
        let rename = editor.alerts["Rename page"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        let field = rename.textFields.firstMatch
        field.tap()
        field.typeText("Planning")
        rename.buttons["Save"].tap()
        XCTAssertTrue(rename.waitForNonExistence(timeout: 15))
        // The sheet recreates its title during save. Resolve the new button
        // by both identifier and updated label, then actually open that page.
        let savedTitle = editor.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "page-title-2", "Planning")).firstMatch
        XCTAssertTrue(savedTitle.waitForExistence(timeout: 15), editor.debugDescription)
        XCTAssertEqual(savedTitle.label, "Planning")
        XCTAssertEqual(editor.descendants(matching: .any)["page-title-1"].firstMatch.label, "Page 1")
        savedTitle.tap()
        XCTAssertTrue(savedTitle.waitForNonExistence(timeout: 12))
        showTools(in: editor)
        XCTAssertEqual(editor.buttons["Page overview"].firstMatch.value as? String, "Page 2 of 2")
        editor.terminate()

        let library = launch(posture: "flat")
        let title = library.descendants(matching: .any)["notebook-title-Index"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        // A title behind the safe-area toolbar can still report isHittable.
        let toolbarTop = library.buttons["New notebook"].frame.minY - 12
        if !title.isHittable || title.frame.maxY > toolbarTop {
            library.swipeUp()
        }
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            title.isHittable && title.frame.maxY <= toolbarTop
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed)
        waitForHittable(title, in: library)
        title.doubleTap()
        let prompt = library.alerts["Rename notebook"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        let name = prompt.textFields.firstMatch
        name.tap()
        name.typeText(" notes")
        let expected = try XCTUnwrap(name.value as? String)
        XCTAssertNotEqual(expected, "Index")
        prompt.buttons["Save"].tap()
        let renamed = library.buttons["Open " + expected].firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))
        if !renamed.isHittable { library.swipeUp() }
        renamed.tap()
        showTools(in: library)
    }

    func testVoiceRecorderFromBothDesks() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for posture in ["flat", "closed"] {
            let app = launch(posture: posture)
            let entry = posture == "closed" ? "sticky-voice-note" : "library-voice-note"
            tapButton(entry, in: app)
            waitForHittable(app.buttons["Add audio"], in: app)
            let homeProof = XCTAttachment(screenshot: app.screenshot())
            homeProof.name = "Song home " + posture
            homeProof.lifetime = .keepAlways
            add(homeProof)
            tapButton("Reel", in: app)
            waitForHittable(app.buttons["Record"], in: app)
            let practice = app.buttons["Practice"].firstMatch
            let display = app.descendants(matching: .any)["Recorder display"].firstMatch
            XCTAssertFalse(practice.frame.intersects(display.frame))
            if posture == "closed", app.frame.height > app.frame.width {
                XCTAssertGreaterThanOrEqual(practice.frame.minY, 53)
                XCTAssertGreaterThanOrEqual(app.buttons["Reel"].frame.minY, 53)
                XCTAssertGreaterThanOrEqual(app.buttons["Back and save"].frame.minY, 53)
            }
            XCTAssertTrue(app.buttons["Back and save"].isHittable)
            let knob = app.descendants(matching: .any)["Playback volume"].firstMatch
            XCTAssertTrue(knob.waitForExistence(timeout: 5))
            XCTAssertFalse(knob.frame.intersects(app.buttons["Record"].frame))
            if posture == "closed", app.frame.height > app.frame.width {
                XCTAssertLessThanOrEqual(knob.frame.maxX, app.buttons["Record"].frame.minX + 1)
            }
            let proof = XCTAttachment(screenshot: app.screenshot())
            proof.name = "Voice \(posture) launch"
            proof.lifetime = .keepAlways
            add(proof)
            // Layout at all four sizes is exercised by testRecorderAtAllFourDuoSizes.
            let rocker = app.descendants(matching: .any)["Fast forward"].firstMatch
            XCTAssertTrue(rocker.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.contains(rocker.frame))
            XCTAssertFalse(rocker.frame.intersects(app.buttons["Record"].frame))
            let rewind = app.descendants(matching: .any)["Rewind"].firstMatch
            XCTAssertTrue(app.frame.contains(rewind.frame))
            XCTAssertLessThan(rocker.frame.midY, rewind.frame.midY)
            if posture == "closed" && app.frame.height > app.frame.width {
                XCTAssertGreaterThan(rocker.frame.minX, app.frame.midX)
                XCTAssertGreaterThan(rewind.frame.minX, app.frame.midX)
            } else {
                XCTAssertLessThan(rocker.frame.maxX, app.frame.midX)
                XCTAssertLessThan(rewind.frame.maxX, app.frame.midX)
            }
            tapButton("Back and save", in: app)
            waitForHittable(app.buttons[entry], in: app)
            app.terminate()
        }
    }

    func testClosedColdLaunchOpensHandwritingDirectlyAndCanReturnToLibrary() {
        let app = launch(posture: "closed")
        let root = app.descendants(matching: .any)["launch-closed-cover"].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 15), app.debugDescription)
        let card = app.descendants(matching: .any)["closed-sticky-top"].firstMatch
        XCTAssertEqual(card.value as? String, "Groceries")
        XCTAssertFalse(app.buttons["New notebook"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Cold launch directly into closed sticky note"
        attachment.lifetime = .keepAlways
        add(attachment)
        if !app.buttons["Back to notebooks"].isHittable { tapButton("Show tools", in: app) }
        tapButton("Back to notebooks", in: app)
        let newNotebook = app.buttons["New notebook"]
        waitForHittable(newNotebook, in: app)
        newNotebook.tap()
        XCTAssertTrue(app.navigationBars["New notebook"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card.exists, "Returning to the library while closed triggered the same fold again")
    }

    func testPaperPadsOpenFromLibraryAndReturnInOneTap() {
        let app = launch(posture: "flat")
        tapButton("library-sticky-pad", in: app)
        for format in ["list", "wide", "square"] {
            tapButton("sticky-pad-" + format, in: app)
            XCTAssertTrue(app.staticTexts["Recent"].exists)
        }
        if !app.buttons["Back to notebooks"].isHittable { tapButton("Show tools", in: app) }
        tapButton("Back to notebooks", in: app)
        waitForHittable(app.buttons["New notebook"], in: app)
    }

    func testOpenStickyDeskToolsCanMoveToPaperOptions() {
        let app = launch(posture: "flat")
        tapButton("library-sticky-pad", in: app)
        let tools = app.buttons["Show tools"]
        let wide = app.buttons["sticky-pad-wide"]
        waitForHittable(tools, in: app)
        waitForHittable(wide, in: app)
        let center = CGVector(dx: 0.5, dy: 0.5)
        tools.coordinate(withNormalizedOffset: center).press(forDuration: 0.25, thenDragTo: wide.coordinate(withNormalizedOffset: center))
        XCTAssertTrue(wide.frame.contains(CGPoint(x: tools.frame.midX, y: tools.frame.midY)))
        tools.tap()
        waitForHittable(app.buttons["editor-pens"], in: app)
    }

    func testQuickActionsAndSavedStickyNoteOpenPaperDesk() {
        let app = launch(posture: "flat")
        tapButton("Import and quick actions", in: app)
        tapButton("Sticky notes", in: app)
        tapButton("sticky-pad-wide", in: app)
        if !app.buttons["Back to notebooks"].isHittable { tapButton("Show tools", in: app) }
        tapButton("Back to notebooks", in: app)
        tapButton("Open Sticky Notes folder", in: app)
        tapButton("Open Quick note 1", in: app)
        XCTAssertTrue(app.buttons["sticky-pad-list"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recent"].exists)
    }

    func testLibraryHeadingAndInstalledVersion() throws {
        let app = launch(posture: "flat")
        let title = app.staticTexts["Notebooks"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertLessThan(title.frame.height, 60, "The library title should fit on one line")
        for button in ["open-bookshelf", "library-shredder", "Settings"] {
            XCTAssertTrue(app.buttons[button].isHittable)
            XCTAssertFalse(title.frame.intersects(app.buttons[button].frame))
        }
        tapButton("Settings", in: app)
        let metadata = Bundle(for: Self.self)
        let version = try XCTUnwrap(metadata.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let build = try XCTUnwrap(metadata.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let versionLabel = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value == %@", "\(version) (Build \(build))", "\(version) (Build \(build))")
        ).firstMatch
        for _ in 0..<10 {
            if versionLabel.exists && versionLabel.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(versionLabel.exists && versionLabel.isHittable)
    }

    func testTapBackupInFilesRestoresToLibrary() {
        let app = launch(posture: "flat", backupPicker: true, seedFiles: true)
        tapFilesElement(app.buttons["DOCPicker.actionButton"].firstMatch, in: app)
        // The setup export can leave its provider progress panel on screen.
        // Start the actual first-import journey from a fresh launch.
        let exported = app.collectionViews.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH[c] %@", "Picker book")
        ).firstMatch
        let exportedOrClosed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            exported.exists || app.buttons["Import and quick actions"].isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [exportedOrClosed], timeout: 30), .completed)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--seed-files-provider" }
        app.launch()
        tapButton("Import and quick actions", in: app)
        tapButton("Restore notebook backup", in: app)
        tapButton("Browse Files", in: app)
        pickFileOnce("Picker test", in: app)
        let done = app.alerts["Notebook restore"].buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.buttons["Open Picker restored"].waitForExistence(timeout: 10))
        tapButton("open-bookshelf", in: app)
        XCTAssertFalse(app.buttons["First selection from Files"].exists)
        tapButton("Add books", in: app)
        tapButton("Browse Files", in: app)
        pickFileOnce("Picker book", in: app)
        XCTAssertTrue(app.buttons["First selection from Files"].waitForExistence(timeout: 20), app.debugDescription)
    }

    private func pickFileOnce(_ name: String, in app: XCUIApplication) {
        let file = app.collectionViews.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH[c] %@", name)
        ).firstMatch
        if !file.waitForExistence(timeout: 3) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists && browse.isHittable { browse.tap() }
            let local = app.cells.containing(NSPredicate(format: "label CONTAINS[c] %@", "On My iPhone")).firstMatch
            if local.exists && local.isHittable { local.tap() }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 20), app.debugDescription)
        tapFilesElement(file, in: app)
        let open = app.buttons["Open"].firstMatch
        if open.exists && open.isHittable { open.tap() }
    }

    private func tapFilesElement(_ element: XCUIElement, in app: XCUIApplication) {
        // The Duo's remote Files view exposes screen-space frames even when XCTest
        // cannot calculate an accessibility hit point for its controls.
        XCTAssertTrue(element.waitForExistence(timeout: 20), app.debugDescription)
        let frame = element.frame
        XCTAssertTrue(app.frame.intersects(frame))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }

    func testBookAndBackupCopiedFromFilesImportWithOneTap() {
        let app = launch(posture: "flat", backupPicker: true)
        tapButton("Import and quick actions", in: app)
        tapButton("Restore notebook backup", in: app)
        tapButton("local-import-Picker test.stillbackup", in: app)
        let done = app.alerts["Notebook restore"].buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.buttons["Open Picker restored"].exists)
        tapButton("open-bookshelf", in: app)
        tapButton("Add books", in: app)
        tapButton("local-import-Picker book.epub", in: app)
        let title = app.buttons["Landscape Test"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)
    }

    func testOpenColdLaunchShowsLibrary() {
        let start = ProcessInfo.processInfo.systemUptime
        let app = launch(posture: "flat")
        waitForHittable(app.buttons["folder-root"], in: app)
        tapButton("collection-all", in: app)
        XCTAssertFalse(app.buttons["folder-root"].exists)
        tapButton("Open Index", in: app)
        waitForHittable(app.buttons["Show tools"], in: app)
        print(String(format: "STILL_LAUNCH_TO_OPEN_EDITOR_SECONDS %.3f (includes XCTest launch and tap)", ProcessInfo.processInfo.systemUptime - start))
    }
    func testUnavailableHingeDoesNotBlockLibrary() { assertLibrary(posture: "unavailable") }

    func testOnlyNotebookWithPINPromptsAfterReturningToStill() {
        let app = launch(posture: "flat", protectProject: true)
        waitForHittable(app.buttons["Open Index"], in: app)
        XCUIDevice.shared.press(.home)
        app.activate()
        tapButton("Open Index", in: app)
        waitForHittable(app.buttons["Show tools"], in: app)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        tapButton("Show tools", in: app)
        tapButton("Back to notebooks", in: app)
        tapButton("Open Project notes", in: app)
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 8))
    }

    private func assertLibrary(posture: String) {
        let app = launch(posture: posture)
        waitForHittable(app.buttons["New notebook"], in: app)
        XCTAssertFalse(app.descendants(matching: .any)["launch-closed-cover"].firstMatch.exists)
    }

    func testDoubleTapConvertedWordAfterMovingIt() {
        let app = launch(posture: "flat", textBlock: true)
        tapButton("Open Index", in: app)
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "converted-word-")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        let initial = item.frame
        let start = item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.tap()
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 32, dy: 42)))
        XCTAssertGreaterThan(item.frame.midY, initial.midY + 25)
        let moved = item.frame
        let scaleHandle = app.descendants(matching: .any)["text-scale-handle-3"].firstMatch
        XCTAssertTrue(scaleHandle.waitForExistence(timeout: 6), app.debugDescription)
        let edge = scaleHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        edge.press(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: 24, dy: 8)))
        XCTAssertGreaterThan(item.frame.width, moved.width + 16)
        let scaled = item.frame
        let knob = app.descendants(matching: .any)["text-rotation-handle"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let right = item.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 14, dy: 0))
        knob.press(forDuration: 0.15, thenDragTo: right)
        XCTAssertGreaterThan(item.frame.height, scaled.height + 16)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        let editor = app.textViews["Text on page"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap(); editor.typeText(" today")
        app.buttons["Done"].tap()
        XCTAssertTrue(item.label.contains("today"))
    }

    private func launch(posture: String, textBlock: Bool = false, protectProject: Bool = false, backupPicker: Bool = false, seedFiles: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--focused-notebook-tests", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if backupPicker {
            app.launchArguments.append("--focused-backup-picker")
            if seedFiles { app.launchArguments.append("--seed-files-provider") }
            if let url = Bundle(for: Self.self).url(forResource: seedFiles ? "Provider" : "Landscape", withExtension: "epub"),
               let data = try? Data(contentsOf: url) {
                app.launchEnvironment["STILL_PICKER_TEST_EPUB"] = data.base64EncodedString()
            }
        }
        if textBlock { app.launchArguments.append("--focused-text-block") }
        if protectProject { app.launchArguments.append("--focused-locked-notebook") }
        app.launchEnvironment["STILL_FOCUSED_RUN"] = UUID().uuidString
        app.launchEnvironment["STILL_FOCUSED_LAUNCH_POSTURE"] = posture
        app.launch()
        return app
    }
}
