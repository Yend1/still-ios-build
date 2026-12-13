import XCTest
import UIKit
import SwiftUI
import AVFoundation
@testable import Still

final class LibraryCoverThumbnailTests: XCTestCase {
    func testPageNamesSurviveMoveSaveAndSearchWithoutRenamingNotebook() throws {
        var book = Notebook(title: "Index", pages: [NotePage(), NotePage()])
        let legacy = try JSONEncoder().encode(book)
        book = try JSONDecoder().decode(Notebook.self, from: legacy)
        XCTAssertEqual(book.pages.first?.displayName(at: 0), "Page 1")
        let id = book.pages[0].id
        book.pages[0].rename("  Caf\u{e9} visit  ")
        book.pages.swapAt(0, 1)
        let data = try JSONEncoder().encode(book)
        var decoded = try JSONDecoder().decode(Notebook.self, from: data)
        XCTAssertEqual(decoded.title, "Index")
        XCTAssertEqual(decoded.pages[0].displayName(at: 0), "Page 1")
        XCTAssertEqual(decoded.pages[1].displayName(at: 1), "Caf\u{e9} visit")
        let search = NotebookSearch.scan(.init(query: "Cafe", books: [decoded], locked: []))
        XCTAssertEqual(search.pages.hits.first?.pageID, id)
        XCTAssertTrue(search.matchingIDs.contains(decoded.id))
        let hidden = NotebookSearch.scan(.init(query: "Cafe", books: [decoded], locked: [decoded.id]))
        XCTAssertTrue(hidden.matchingIDs.isEmpty)
        decoded.pages[1].rename("")
        XCTAssertEqual(decoded.pages[1].displayName(at: 1), "Page 2")
    }

    @MainActor func testRecorderAtAllFourDuoSizes() async throws {
        // Hosting the actual UIKit scroll view is important. ImageRenderer
        // omits its contents, and the folded simulator can ignore rotation.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        func capture<V: View>(_ view: V, size: CGSize, name: String) async throws {
            let host = UIHostingController(rootView: view)
            host.safeAreaRegions = []
            parent.addChild(host)
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let proof = XCTAttachment(image: image)
            proof.name = name
            proof.lifetime = .keepAlways
            add(proof)
            XCTAssertEqual(image.size.width, size.width, accuracy: 0.1)
            XCTAssertEqual(image.size.height, size.height, accuracy: 0.1)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pulse = try XCTUnwrap(Bundle(for: LibraryCoverThumbnailTests.self).url(forResource: "Pulse", withExtension: "mp3"))
        let song = try DeckMusic.create([pulse, pulse], in: root)
        let deck = VoiceDeck()
        defer { deck.closeControls() }
        deck.select(DeckFile(url: song, date: Date()))
        var beat = deck.mix
        beat.tracks[0].steps = 0x1111
        beat.tracks[1].steps = 0x1010
        beat.tracks[0].name = "Rhythm"
        beat.tracks[1].name = "Backbeat"
        try deck.applyArrangement(beat)
        for closed in [true, false] {
            for wide in [false, true] {
                let narrow: CGFloat = closed ? 466 : 660
                let long: CGFloat = closed ? 678 : 852
                let size = CGSize(width: wide ? long : narrow, height: wide ? narrow : long)
                let label = "\(closed ? "closed" : "open") \(wide ? "landscape" : "portrait")"
                for reel in [true, false] {
                    let view = VoiceNotes(initiallyClosed: closed, showReel: reel)
                        .environment(\.simulatedNotebookPosture, closed ? .closed : .flat)
                    try await capture(view, size: size, name: (reel ? "Deck " : "Song ") + label)
                }
                let limited = CGSize(width: size.width - (closed ? (wide ? 108 : 84) : 0),
                                     height: size.height - (closed ? 146 : 92))
                let room = SongRoom(deck: deck, open: {}, capture: {}).background(Color(uiColor: .systemGroupedBackground))
                try await capture(room, size: limited, name: "Song mix " + label)
            }
        }
    }

    func testPageAttachmentSurvivesSourceRemovalAndBackupRemap() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let source = temp.appendingPathComponent("Sample.custom")
        let bytes = Data([2, 8, 19])
        try bytes.write(to: source)
        var page = NotePage()
        let draft = try PendingPageAttachment.prepare(from: source, for: page.id)
        try FileManager.default.removeItem(at: source)
        var item = draft.item
        XCTAssertTrue(item.valid)
        XCTAssertFalse(item.audio)
        item.center = item.clamped(CGPoint(x: 1, y: -0.5), canvas: page.canvas.size)
        let rect = item.frame(on: page.canvas.size)
        XCTAssertEqual(rect.maxX, page.canvas.size.width, accuracy: 0.001)
        XCTAssertEqual(rect.minY, 0, accuracy: 0.001)
        let staged = draft.temporary.appendingPathComponent(item.name)
        let restored = UUID().uuidString + ".stillattachment"
        try FileManager.default.moveItem(at: staged, to: temp.appendingPathComponent(restored))
        page.attachments = [item]
        var copy = try JSONDecoder().decode(NotePage.self, from: JSONEncoder().encode(page))
        XCTAssertTrue(copy.assetNames.contains(item.asset))
        try copy.remapAssets([item.asset: restored])
        let attached = try XCTUnwrap(copy.attachments?.first)
        let opened = try OpenPageAttachment(attached, assets: temp)
        XCTAssertEqual(opened.file.lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: opened.file), bytes)
        XCTAssertEqual(attached.center, item.center)
    }

    @MainActor func testImportFilePlaceMoveAndRestoreWholeNotebook() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let source = temp.appendingPathComponent("Work.dat")
        let bytes = Data([24, 15, 36])
        try bytes.write(to: source)
        let store = NotebookStore(root: temp.appendingPathComponent("first"), seed: false)
        let bookID = store.create(title: "Attachment test")
        let page = try XCTUnwrap(store.notebook(bookID)?.pages.first)
        let draft = try PendingPageAttachment.prepare(from: source, for: page.id)
        try store.placeAttachment(draft, in: bookID, on: page.id, at: CGPoint(x: 0.5, y: 0.4), canvas: page.canvas.size)
        let target = CGPoint(x: 0.55, y: 0.73)
        store.editPage(bookID, page.id) { $0.attachments?[0].center = target }
        try FileManager.default.removeItem(at: source)
        let backup = try store.backup()
        defer { try? FileManager.default.removeItem(at: backup) }
        let restored = NotebookStore(root: temp.appendingPathComponent("restored"), seed: false)
        try restored.restore(backup)
        let item = try XCTUnwrap(restored.library.notebooks.first(where: { $0.title == "Attachment test" })?.pages.first?.attachments?.first)
        XCTAssertEqual(item.center, target)
        XCTAssertNotEqual(item.asset, draft.item.asset)
        let opened = try OpenPageAttachment(item, assets: restored.assets)
        XCTAssertEqual(try Data(contentsOf: opened.file), bytes)
    }

    func testFilterWritesOnlyPaddedAudioAndLeavesSourceIntact() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("test.caf")
        let trimmed = dir.appendingPathComponent("filtered.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        do {
            let writer = try AVAudioFile(forWriting: original, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
            buffer.frameLength = 480
            for i in 0..<160 {
                let level: Float = (20..<30).contains(i) || (120..<130).contains(i) ? 0.17 : 0
                for n in 0..<480 { buffer.floatChannelData?[0][n] = level }
                try writer.write(from: buffer)
            }
        }
        let draft = try PendingPageAttachment.prepare(from: original, for: UUID())
        XCTAssertTrue(draft.item.valid)
        XCTAssertTrue(draft.item.audio)
        XCTAssertGreaterThan(draft.item.waveform?.max() ?? 0, 0)
        let before = try Data(contentsOf: original)
        let url = try XCTUnwrap(VoiceActivity.prepare(original, temporary: trimmed))
        XCTAssertEqual(url, trimmed)
        XCTAssertEqual(try AVAudioFile(forReading: trimmed).length, 60 * 480)
        XCTAssertEqual(try Data(contentsOf: original), before)
    }


    func testFlexPauseFiltering() {
        var levels = Array(repeating: 120.0, count: 150)
        XCTAssertTrue(VoiceActivity.regions(levels).isEmpty)
        levels[17] = 3000
        XCTAssertTrue(VoiceActivity.regions(levels).isEmpty)
        for i in 30..<35 { levels[i] = 950 }
        for i in 100..<107 { levels[i] = 750 }
        XCTAssertEqual(VoiceActivity.regions(levels), [20..<45, 90..<117])
        for i in 65..<69 { levels[i] = 600 }
        XCTAssertEqual(VoiceActivity.regions(levels), [20..<117])
        XCTAssertEqual(VoiceActivity.regions(Array(repeating: 900, count: 80)), [])
    }

    func testTranscriptStaysOnPageAndRemainsEditable() {
        let item = TranscriptPlacement(sourcePageID: UUID(), text: "One more thing")
        let page = CGSize(width: 740, height: 960)
        var block = item.block(at: CGPoint(x: 0.94, y: 0.99), canvas: page)
        XCTAssertTrue(block.valid)
        XCTAssertLessThanOrEqual(block.frame.maxX, page.width + 0.1)
        XCTAssertLessThanOrEqual(block.frame.maxY, page.height + 0.1)
        block.edit("A corrected transcript.")
        XCTAssertEqual(block.text, "A corrected transcript.")
    }

    func testReelAndDial() {
        XCTAssertEqual(DeckMotion.delta(.pi - 0.1, -.pi + 0.1), 0.2, accuracy: 0.0001)
        XCTAssertEqual(DeckMotion.step(6.55, current: 6), 6)
        XCTAssertEqual(DeckMotion.step(6.61, current: 6), 7)
        XCTAssertEqual(DeckMotion.step(6.47, current: 7), 7)
        XCTAssertEqual(DeckMotion.step(11, current: 8), 10)
        XCTAssertEqual(DeckMotion.step(-3, current: 5), 0)
        XCTAssertEqual(DeckMotion.time(75.99), "01:15")
    }

    func testFileImportCollisionAndRename() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data([1, 2, 3]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let first = try DeckFiles.add(tmp)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try DeckFiles.add(tmp)
        defer { try? FileManager.default.removeItem(at: second) }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: second), Data([1, 2, 3]))
        XCTAssertThrowsError(try DeckFiles.destination(in: tmp.deletingLastPathComponent(), name: "../file", ext: "pdf"))
    }

    func testPersonalCoverRoundTripPreservesPageAndFallback() throws {
        var book = Notebook(title: "Journal", lastPage: 2, pages: [NotePage(), NotePage(), NotePage()], coverPage: .firstPage)
        let legacy = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
        XCTAssertFalse(legacy.usesCustomCover)
        book.coverDesign = NotebookCoverDesign(enabled: true, inscription: "Field notes", paperLabel: true, photo: "abc.jpg")
        var restored = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
        XCTAssertTrue(restored.usesCustomCover)
        XCTAssertEqual(restored.coverDesign?.displayTitle(restored.title), "Field notes")
        XCTAssertThrowsError(try restored.remapCover([:]))
        try restored.remapCover(["abc.jpg": "def.jpg"])
        XCTAssertEqual(restored.coverDesign?.photo, "def.jpg")
        restored.coverDesign?.enabled = false
        XCTAssertEqual(restored.coverPageIndex, 0)
        XCTAssertEqual(restored.lastPage, 2)
        XCTAssertEqual(restored.pages, book.pages)
        XCTAssertFalse(NotebookCoverDesign.validPhotoName("../secret.jpg"))
    }

    func testCoverPhotoIsIncludedAndRequiredByBackup() throws {
        let design = NotebookCoverDesign(enabled: true, photo: "abc.jpg")
        var library = Library()
        library.notebooks = [Notebook(coverDesign: design)]
        XCTAssertEqual(library.referencedAssetNames, Set(["abc.jpg"]))
        XCTAssertThrowsError(try NotebookStore.validatedBackupLibrary(PortableBackup(library: library, assets: [:])))
        let original = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1000)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 1000))
        }
        let data = try CoverDraft.prepare(XCTUnwrap(original.pngData()))
        let backup = PortableBackup(library: library, assets: ["abc.jpg": data])
        XCTAssertEqual(try NotebookStore.validatedBackupLibrary(backup).notebooks.first?.coverDesign, design)
    }

    func testMenuAndNavigationReuseTheSameCoverWhileVisualEditsRerenderOffMain() async throws {
        let renderer = LibraryCoverThumbnailRenderer { _ in
            XCTAssertFalse(Thread.isMainThread)
            return UIImage()
        }
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID(), size = CGSize(width: 150, height: 200)
        var page = NotePage(paper: .blank)
        func request(_ current: NotePage, root: URL, width: CGFloat) throws -> LibraryCoverRequest {
            try XCTUnwrap(LibraryCoverRequest(bookID: id, page: current, assets: root,
                                              viewport: CGSize(width: width, height: size.height), displayScale: 2))
        }
        let initial = try request(page, root: assets, width: size.width)
        let before = await renderer.image(for: initial)
        let reopened = await renderer.image(for: initial)
        XCTAssertNotNil(before)
        XCTAssertTrue(before === reopened)
        page.text = "New page content"
        let changed = await renderer.image(for: try request(page, root: assets, width: size.width))
        let resized = await renderer.image(for: try request(page, root: assets, width: 70))
        let otherLibrary = await renderer.image(for: try request(page, root: assets.appendingPathComponent("other"), width: 70))
        XCTAssertFalse(before === changed)
        XCTAssertFalse(changed === resized)
        XCTAssertFalse(resized === otherLibrary)
        await renderer.clear()
        let refreshed = await renderer.image(for: initial)
        XCTAssertFalse(before === refreshed)
    }

    func testStickyColorsThemeAndAssetRootBelongToTheThumbnailRequest() {
        let page = NotePage(), root = FileManager.default.temporaryDirectory
        let yellow = LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root, warm: false)
        XCTAssertEqual(yellow.page.stickyColor, "#FFEB8A")
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FF8899", assets: root, warm: false))
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root, warm: true))
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root.appendingPathComponent("another"), warm: false))
    }

    func testFileSizeSortCountsAnAssetReferencedByTwoPagesOnlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = "paper.png", bytes = Data(repeating: 0x42, count: 123)
        try bytes.write(to: root.appendingPathComponent(file))
        var page = NotePage()
        page.background = file
        var other = page
        other.id = UUID()
        let book = Notebook(title: "Shared paper", pages: [page, other])
        let sizes = await LibraryFileSizes.measure([book], assets: root)
        XCTAssertEqual(sizes[book.id], try JSONEncoder().encode(book).count + bytes.count)
    }
}
