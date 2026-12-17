import PencilKit
import SwiftUI
import XCTest
@testable import Still

@MainActor final class RecentClosedNotesTests: XCTestCase {
    private var root: URL!
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testTearCommitsDownwardAndAllowsAReachableReleaseNearThePhysicalBottom() {
        XCTAssertTrue(StickyPeelPolicy.shouldFile(progress: 0.20, velocity: 0, cancelled: false))
        XCTAssertTrue(StickyPeelPolicy.shouldFile(progress: 0.07, velocity: 1.4, cancelled: false))
        XCTAssertTrue(StickyPeelPolicy.shouldFile(progress: 0.08, velocity: 0, cancelled: false, availableBelow: 0.11))
        XCTAssertFalse(StickyPeelPolicy.shouldFile(progress: 0.08, velocity: 0, cancelled: false))
        XCTAssertFalse(StickyPeelPolicy.shouldFile(progress: -0.42, velocity: -1.8, cancelled: false))
        XCTAssertFalse(StickyPeelPolicy.shouldFile(progress: 0.04, velocity: 2.5, cancelled: false))
        XCTAssertTrue(StickyPeelPolicy.shouldFile(progress: 0.43, velocity: -1.0, cancelled: false))
        XCTAssertTrue(StickyPeelPolicy.shouldFile(progress: 0.14, velocity: -1.0, cancelled: false, peak: 0.20))
        XCTAssertFalse(StickyPeelPolicy.shouldFile(progress: 0.03, velocity: -1.0, cancelled: false, peak: 0.20))
        XCTAssertFalse(StickyPeelPolicy.shouldFile(progress: 0.88, velocity: 0, cancelled: true))
    }

    func testClosedPaperStartsOnlyADownwardPullAndNotebookTurnsStayHorizontal() {
        let start = CGPoint(x: 160, y: 120)
        func intent(_ dx: CGFloat, _ dy: CGFloat, _ motion: FingerPageTurn.Interaction) -> UIGestureRecognizer.State {
            FingerPageTurn.initialState(from: start, to: CGPoint(x: start.x + dx, y: start.y + dy),
                                        width: 360, requiresInwardEdgeDrag: motion == .pageTurn, interaction: motion)
        }
        XCTAssertEqual(intent(1, 2, .stickyTear), .possible)
        XCTAssertEqual(intent(4, 14, .stickyTear), .began)
        XCTAssertEqual(intent(-6, 13, .stickyTear), .began)
        XCTAssertEqual(intent(1, -9, .stickyTear), .failed)
        XCTAssertEqual(intent(13, 1, .stickyTear), .failed)
        XCTAssertEqual(intent(-13, 1, .stickyTear), .failed)
        XCTAssertEqual(intent(12, 1, .pageTurn), .began)
        XCTAssertEqual(intent(1, 12, .pageTurn), .failed)
    }

    func testMinorCoverInsetsPreserveTheDragButRotationCancelsIt() {
        let portraitCard = CGSize(width: 427, height: 405)
        XCTAssertFalse(StickyPeelPolicy.resized(from: portraitCard, to: CGSize(width: 425, height: 409)))
        XCTAssertTrue(StickyPeelPolicy.resized(from: portraitCard, to: CGSize(width: 271, height: 310)))
        XCTAssertTrue(StickyPeelPolicy.resized(from: portraitCard, to: CGSize(width: 339, height: 399)))
    }

    func testRecentRendersTheSameBlackWhiteAndRedInkInDarkAppearance() throws {
        var page = NotePage(stickyColor: "#FFAEBD", paper: .blank, geometry: .init(width: 300, height: 300))
        let colors: [UIColor] = [UIColor(hex: "#292B27"), UIColor(hex: "#FFFFFF"), UIColor(hex: "#BA382B")]
        let strokes = try colors.enumerated().map { index, color in
            let y = CGFloat(65 + index * 75)
            var pen = BallpointStroke(width: 27, color: color, startTime: 0)
            for step in 0...10 {
                pen.append(at: CGPoint(x: CGFloat(40 + step * 20), y: y), time: Double(step) / 35,
                           pressure: 0.7, azimuth: 0, altitude: .pi / 2)
            }
            return try XCTUnwrap(pen.stroke())
        }
        page.layers[0].setDrawing(PKDrawing(strokes: strokes))
        let request = LibraryCoverRequest(stickyPage: page, stock: "#FFAEBD", assets: root, warm: true)
        var dark: UIImage?
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent { dark = request.render() }

        func containsInk(_ y: Int, where check: (UInt8, UInt8, UInt8) -> Bool) throws {
            let image = try XCTUnwrap(dark?.cgImage)
            let crop = try XCTUnwrap(image.cropping(to: CGRect(x: 90, y: y - 10, width: 120, height: 20)))
            let pixels = try XCTUnwrap(CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            pixels.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            let bytes = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
            let matching = stride(from: 0, to: crop.width * crop.height * 4, by: 4).filter {
                check(bytes[$0], bytes[$0 + 1], bytes[$0 + 2])
            }.count
            XCTAssertGreaterThan(matching, 30, "Incorrect stored ink color at height \(y)")
        }

        try containsInk(65) { r, g, b in r < 90 && g < 90 && b < 90 }
        try containsInk(140) { r, g, b in r > 242 && g > 242 && b > 242 }
        try containsInk(215) { r, g, b in r > 125 && r < 215 && g < 100 && b < 100 }
        XCTAssertEqual(NotebookCanvasHost(frame: .zero).canvas.overrideUserInterfaceStyle, .light)
    }

    func testThumbnailFitsPageAndShowsPencilFinelinerAndHighlightAtTheirPageCoordinates() async throws {
        var page = NotePage(stickyColor: "#FFFFFF", paper: .blank)
        let pencilPath = [CGPoint(x: 82, y: 140), CGPoint(x: 305, y: 140)]
        let stroke = try XCTUnwrap(HeldPencilInk.stroke(pencilPath, ink: PKInk(.pen, color: .black), diameter: 18))
        page.layers[0].setDrawing(PKDrawing(strokes: [stroke]))
        let pen = ReferenceFineliner.Stroke(points: [CGPoint(x: 480, y: 502), CGPoint(x: 704, y: 502)],
                                            width: 18, color: .init(red: 0.05, green: 0.1, blue: 0.9))
        let marker = HighlighterStroke(points: [CGPoint(x: 455, y: 887), CGPoint(x: 690, y: 887)],
                                       width: 34, color: .init(red: 245, green: 60, blue: 65))
        page.layers.append(InkLayer(fineliners: [pen]))
        page.layers.append(InkLayer(highlights: [marker]))

        // UIHostingController exercises the same proposed card size and clipping as the cover.
        // The cached portrait bitmap is 225 x 300 pt, much larger than either shelf card.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.frame = scene.coordinateSpace.bounds
        window.isHidden = false
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        for size in [CGSize(width: 110, height: 123), CGSize(width: 98, height: 76)] {
            let bounds = CGRect(origin: .zero, size: size)
            let preview = ClosedStickyThumbnail(page: page, stock: "#FFFFFF", assets: root, warm: false)
                    .frame(width: size.width, height: size.height).clipped()
            let host = UIHostingController(rootView: preview)
            host.safeAreaRegions = []
            parent.addChild(host)
            host.view.frame = bounds
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            func mountedThumbnail(in view: UIView) -> ClosedStickyThumbnail.Thumbnail? {
                if let thumbnail = view as? ClosedStickyThumbnail.Thumbnail { return thumbnail }
                for child in view.subviews {
                    if let thumbnail = mountedThumbnail(in: child) { return thumbnail }
                }
                return nil
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while mountedThumbnail(in: host.view) == nil, ContinuousClock.now < deadline {
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let thumbnail = try XCTUnwrap(mountedThumbnail(in: host.view), "SwiftUI did not mount the shelf card at \(size)")
            let load = try XCTUnwrap(thumbnail.load, "The mounted shelf card never requested its ink")
            await load.value
            _ = try XCTUnwrap(thumbnail.imageView.image, "The shelf card did not receive its rasterized ink")
            XCTAssertEqual(thumbnail.bounds.size, size)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
                host.view.layer.render(in: renderer.cgContext)
            }
            let image = try XCTUnwrap(rendered.cgImage)
            let scale = min(size.width / 768, size.height / 1024)
            let pad = CGPoint(x: (size.width - 768 * scale) / 2, y: (size.height - 1024 * scale) / 2)
            func verifyInk(x: CGFloat, y: CGFloat, matches: (UInt8, UInt8, UInt8) -> Bool) throws {
                let center = CGPoint(x: (pad.x + x * scale) * 2, y: (pad.y + y * scale) * 2)
                let region = CGRect(x: center.x - 12, y: center.y - 5, width: 24, height: 10).integral
                let cropped = try XCTUnwrap(image.cropping(to: region))
                let context = try XCTUnwrap(CGContext(data: nil, width: cropped.width, height: cropped.height,
                    bitsPerComponent: 8, bytesPerRow: cropped.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
                let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                let count = stride(from: 0, to: cropped.width * cropped.height * 4, by: 4).filter {
                    bytes[$0 + 3] > 180 && matches(bytes[$0], bytes[$0 + 1], bytes[$0 + 2])
                }.count
                XCTAssertGreaterThan(count, 8, "Ink missing near (\(x), \(y)) at card size \(size)")
            }
            try verifyInk(x: 180, y: 140) { r, g, b in r < 145 && g < 145 && b < 145 }
            try verifyInk(x: 580, y: 502) { r, g, b in Int(b) > Int(r) + 35 && Int(b) > Int(g) + 25 }
            try verifyInk(x: 568, y: 887) { r, g, b in Int(r) > Int(g) + 20 && Int(r) > Int(b) + 20 }
        }
    }

    func testFirstFoldFilingAndReopeningUseTheOriginalNotesAfterRelaunch() throws {
        let store = NotebookStore(root: root, seed: false)
        let original = try store.resumeClosedCapture()
        XCTAssertEqual(try store.resumeClosedCapture(), original)
        XCTAssertEqual(store.library.notebooks.count, 1)
        XCTAssertNil(store.library.closedStickySlots?.bottom)
        XCTAssertTrue(store.recentClosedNotes.isEmpty)
        let pageID = try XCTUnwrap(store.notebook(original)?.pages.first?.id)
        store.editPage(original, pageID) {
            $0.text = "Pick up the keys"
            $0.geometry = PageGeometry(width: 768, height: 590)
        }
        let originalPages = try XCTUnwrap(store.notebook(original)?.pages)
        let nextColor = store.nextClosedStickyColor(in: .top)
        let next = try store.advanceClosedSticky(.top, expected: original)
        XCTAssertNotEqual(store.notebook(original)?.pages.first?.stickyColor, nextColor)
        XCTAssertEqual(store.notebook(next)?.pages.first?.stickyColor, nextColor)
        XCTAssertThrowsError(try store.advanceClosedSticky(.top, expected: original))
        XCTAssertEqual(store.recentClosedNotes.map(\.id), [original])
        let newPage = try XCTUnwrap(store.notebook(next)?.pages.first?.id)
        store.editPage(next, newPage) { $0.text = "Unflushed writing" }
        try store.openRecentClosedNote(original)
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(try reopened.resumeClosedCapture(), original)
        XCTAssertEqual(reopened.notebook(original)?.pages, originalPages)
        XCTAssertEqual(reopened.recentClosedNotes.map(\.id), [next])
        XCTAssertEqual(reopened.pageContent(bookID: next, pageID: newPage)?.text, "Unflushed writing")
        XCTAssertEqual(reopened.library.notebooks.count, 2)
    }

    func testOldLowerCardBecomesFirstRecentWithoutRewritingEitherPage() throws {
        let store = NotebookStore(root: root, seed: false)
        let top = store.createQuickNote(), bottom = store.createQuickNote(), newer = store.createQuickNote()
        for id in [top, bottom, newer] {
            store.edit(id) {
                $0.pages[0].text = id.uuidString
                $0.pages[0].geometry = PageGeometry(width: 768, height: id == top ? 530 : 610)
            }
        }
        let old = store.library.notebooks
        store.library.closedStickySlots = ClosedStickySlots(top: top, bottom: bottom)
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(try reopened.resumeClosedCapture(), top)
        XCTAssertNil(reopened.library.closedStickySlots?.bottom)
        XCTAssertEqual(reopened.recentClosedNotes.map(\.id), [bottom, newer])
        XCTAssertEqual(reopened.library.notebooks, old)
        let reloaded = NotebookStore(root: root, seed: false)
        XCTAssertEqual(reloaded.recentClosedNotes.map(\.id), [bottom, newer])
        XCTAssertThrowsError(try reloaded.advanceClosedSticky(.bottom, expected: bottom))
        try reloaded.openRecentClosedNote(bottom)
        XCTAssertEqual(reloaded.library.closedStickySlots?.top, bottom)
        XCTAssertEqual(reloaded.recentClosedNotes.first?.id, top)
        XCTAssertEqual(reloaded.notebook(bottom)?.pages, old.first { $0.id == bottom }?.pages)
    }

    func testLegacyNotesAcquireStockOnActivationAndOnlyEmptyPaperIsBlanked() throws {
        let store = NotebookStore(root: root, seed: false)
        let empty = store.createQuickNote(), written = store.createQuickNote()
        for id in [empty, written] {
            store.edit(id) {
                $0.pages[0].paper = .grid
                $0.pages[0].stickyColor = nil
                $0.pages[0].geometry = PageGeometry(width: 680, height: 460)
            }
        }
        store.edit(written) { $0.pages[0].text = "Use the existing grid" }
        store.library.closedStickySlots = ClosedStickySlots(top: empty, bottom: written)
        let before = try XCTUnwrap(store.notebook(written)?.pages.first)
        _ = try store.resumeClosedCapture()
        XCTAssertEqual(store.notebook(empty)?.pages.first?.paper, .blank)
        XCTAssertNotNil(store.notebook(empty)?.pages.first?.stickyColor)
        XCTAssertEqual(store.notebook(written)?.pages.first, before)
        try store.openRecentClosedNote(written)
        var expected = before
        expected.stickyColor = store.notebook(written)?.color
        XCTAssertEqual(store.notebook(written)?.pages.first, expected)
    }

    func testRecentPaperMatchesEachSavedCanvasOnBothDesks() async throws {
        let store = NotebookStore(root: root, seed: false)
        let active = UUID()
        FocusedNotebookFixture.seedStickyNotes(store, activeID: active)
        store.edit(active) { $0.pages[0].geometry = StickyPadFormat.square.geometry }
        let pads: [String: StickyPadFormat] = ["Trail sketch": .square, "Call at three": .list, "Paper plane": .wide]
        var expected: [UUID: CGFloat] = [:]
        for note in store.recentClosedNotes {
            let pad = try XCTUnwrap(pads[note.title])
            store.edit(note.id) { $0.pages[0].geometry = pad.geometry }
            expected[note.pages[0].id] = pad.size.width / pad.size.height
        }
        XCTAssertEqual(expected.count, 3)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        func previews(_ view: UIView) -> [ClosedStickyThumbnail.Thumbnail] {
            if let thumbnail = view as? ClosedStickyThumbnail.Thumbnail { return [thumbnail] }
            return view.subviews.flatMap { previews($0) }
        }
        for closed in [true, false] {
            let posture: NotebookFoldIntent.Status = closed ? .closed : .flat
            let host = UIHostingController(rootView: ClosedStickyStack(store: store, returnsOnUnfold: false, initialPosture: posture)
                .environment(\.simulatedNotebookPosture, posture))
            host.safeAreaRegions = []
            parent.addChild(host)
            parent.view.addSubview(host.view)
            host.didMove(toParent: parent)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            let short: CGFloat = closed ? 466 : 660
            let long: CGFloat = closed ? 678 : 852
            for landscape in [false, true] {
                let size = CGSize(width: landscape ? long : short, height: landscape ? short : long)
                host.view.frame = CGRect(origin: .zero, size: size)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(350))
                let sheets = previews(host.view)
                XCTAssertEqual(Set(sheets.compactMap { $0.request?.page.id }), Set(expected.keys))
                for sheet in sheets {
                    let request = try XCTUnwrap(sheet.request)
                    let ratio = try XCTUnwrap(expected[request.page.id])
                    await sheet.load?.value
                    XCTAssertNotNil(sheet.imageView.image)
                    let frame = sheet.convert(sheet.bounds, to: host.view)
                    XCTAssertTrue(host.view.bounds.insetBy(dx: -1, dy: -1).contains(frame))
                    XCTAssertGreaterThan(min(frame.width, frame.height), 30)
                    XCTAssertEqual(frame.width, frame.height * ratio, accuracy: 1.5, "Recent at \(size)")
                }
                let image = UIGraphicsImageRenderer(size: size).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                let proof = XCTAttachment(image: image)
                proof.name = "Recent \(closed ? "closed" : "open") \(landscape ? "landscape" : "portrait")"
                proof.lifetime = .keepAlways
                add(proof)
            }
        }
    }

    func testOpenPadWritesOnTheSameCanvasInPortraitAndLandscape() async throws {
        let store = NotebookStore(root: root, seed: false)
        let active = UUID()
        FocusedNotebookFixture.seedStickyNotes(store, activeID: active)
        store.edit(active) { book in
            book.color = "#DBA5AD"
            book.pages[0].stickyColor = book.color
            book.pages[0].geometry = StickyPadFormat.square.geometry
        }
        let ink = try XCTUnwrap(store.notebook(active)?.pages.first?.layers.first?.data)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: ClosedStickyStack(store: store, returnsOnUnfold: false, initialPosture: .flat)
            .environment(\.simulatedNotebookPosture, .flat))
        host.safeAreaRegions = []
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        func canvas(in view: UIView) -> PKCanvasView? {
            if let pen = view as? PKCanvasView { return pen }
            for child in view.subviews { if let pen = canvas(in: child) { return pen } }
            return nil
        }
        var original: PKCanvasView?
        for size in [CGSize(width: 650, height: 840), CGSize(width: 840, height: 650)] {
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let visible = try XCTUnwrap(canvas(in: host.view))
            if let original { XCTAssertTrue(original === visible) } else { original = visible }
            XCTAssertEqual(store.library.closedStickySlots?.top, active)
            XCTAssertEqual(store.notebook(active)?.pages.first?.layers.first?.data, ink)
            let picture = UIGraphicsImageRenderer(size: size).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            // The peach Wide pad is unique to the open desk. A cover screenshot
            // with only the active note and Recent must fail this check.
            let bitmap = try XCTUnwrap(picture.cgImage)
            let area = CGRect(x: CGFloat(bitmap.width) * 0.53, y: 0, width: CGFloat(bitmap.width) * 0.46,
                              height: CGFloat(bitmap.height) * 0.75)
            let crop = try XCTUnwrap(bitmap.cropping(to: area))
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                               bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            let rgba = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            let peach = stride(from: 0, to: 64 * 64 * 4, by: 4).filter {
                Int(rgba[$0]) - Int(rgba[$0 + 1]) > 24 && Int(rgba[$0 + 1]) - Int(rgba[$0 + 2]) > 20 &&
                    rgba[$0] > 180 && rgba[$0 + 2] < 180
            }
            XCTAssertGreaterThan(peach.count, 50, "Expected Wide paper in the upper-right tray")
            let attachment = XCTAttachment(image: picture)
            attachment.name = size.width > size.height ? "Open sticky desk landscape" : "Open sticky desk portrait"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testOpenDeskKeepsPaperAndInkAcrossRotationFilingAndReopen() throws {
        let store = NotebookStore(root: root, seed: false)
        let first = try store.resumeClosedCapture()
        var id = try store.takeStickyPad(.list, expected: first)
        XCTAssertEqual(first, id)
        let page = try XCTUnwrap(store.notebook(id)?.pages.first)
        let stroke = try XCTUnwrap(HeldPencilInk.stroke([CGPoint(x: 40, y: 50), CGPoint(x: 110, y: 125)],
                                                        ink: PKInk(.pen, color: .black), diameter: 3))
        store.editPage(id, page.id) { $0.layers[0].setDrawing(PKDrawing(strokes: [stroke])) }
        let written = try XCTUnwrap(store.notebook(id)?.pages.first)
        let wide = try store.takeStickyPad(.wide, expected: id)
        XCTAssertNotEqual(wide, id)
        XCTAssertEqual(store.recentClosedNotes.first?.id, id)
        XCTAssertEqual(store.notebook(id)?.pages.first, written)
        XCTAssertEqual(store.notebook(wide)?.pages.first?.geometry, StickyPadFormat.wide.geometry)
        XCTAssertThrowsError(try store.takeStickyPad(.square, expected: id))
        for size in [CGSize(width: 840, height: 650), CGSize(width: 650, height: 840)] {
            let desk = OpenStickyDeskLayout(size: size, labelHeight: 21)
            XCTAssertEqual(desk.landscape, size.width > size.height)
            XCTAssertGreaterThan(size.width - desk.margin * 2 - desk.gap - desk.writingColumn, 140)
            XCTAssertGreaterThan(desk.shelfHeight, 100)
            for pad in StickyPadFormat.allCases {
                let fitted = StickyPaper.writingSize(ratio: pad.geometry.aspectRatio,
                                                     available: CGSize(width: desk.writingColumn, height: desk.topHeight))
                XCTAssertEqual(fitted.width, pad.size.width, accuracy: 0.01)
                XCTAssertEqual(fitted.height, pad.size.height, accuracy: 0.01)
            }
        }
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(try reopened.resumeClosedCapture(), wide)
        try reopened.openRecentClosedNote(first)
        XCTAssertEqual(reopened.notebook(first)?.pages.first, written)
        id = try reopened.advanceClosedSticky(.top, expected: first)
        XCTAssertEqual(reopened.notebook(id)?.pages.first?.geometry, StickyPadFormat.list.geometry)
    }

    func testShelfFiltersBlanksAndRevalidatesPrivacyAtSelection() throws {
        let store = NotebookStore(root: root, seed: false)
        let top = try store.resumeClosedCapture()
        let blank = store.createQuickNote(), locked = store.createQuickNote(), trashed = store.createQuickNote()
        store.edit(blank) { $0.pages[0].layers[0].setDrawing(PKDrawing()) }
        for id in [locked, trashed] { store.edit(id) { $0.pages[0].text = "Saved note" } }
        XCTAssertEqual(Set(store.recentClosedNotes.map(\.id)), Set([locked, trashed]))
        try NotebookPIN.set("4628", confirmation: "4628", current: "", for: locked)
        defer { try? NotebookPIN.remove(current: "4628", for: locked) }
        store.edit(trashed) { $0.deletedAt = Date() }
        XCTAssertTrue(store.recentClosedNotes.isEmpty)
        for id in [blank, locked, trashed] { XCTAssertThrowsError(try store.openRecentClosedNote(id)) }
        XCTAssertEqual(store.library.closedStickySlots?.top, top)
        XCTAssertEqual(store.library.notebooks.count, 4)
    }
}
