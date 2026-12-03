import SwiftUI
import WebKit

struct FlowBookPages: UIViewControllerRepresentable {
    let shelf: Bookshelf
    let book: ReadingBook
    let options: ReadingOptions
    let command: ReadingCommand?
    let syncRefresh: UUID
    let positionChanged: (ReadingPosition, Double) -> Void
    let toggleControls: () -> Void
    var readingGesture: () -> Void = {}
    let outlineChanged: ([ReadingChapter]) -> Void
    let searchAvailable: (BookSearchSource) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> FlowBookController { FlowBookController(self) }
    func updateUIViewController(_ controller: FlowBookController, context: Context) { controller.update(self) }
    static func dismantleUIViewController(_ controller: FlowBookController, coordinator: ()) { controller.stop() }
}

@MainActor
final class FlowBookController: UIViewController, UIGestureRecognizerDelegate {
    private struct Page: Decodable {
        let page: Int
        let pageCount: Int
        let offset: Int
        let fraction: Double
        let fixed: Bool?
        let panAxes: ReadingPanAxes
    }

    private var input: FlowBookPages
    private let archive = BookArchive()
    private var marks: [ReadingTextMark] = []
    private var marksNeedSync = false
    private var position: ReadingPosition
    private var page: Page?
    private var viewport = CGSize.zero
    private var layoutSize = CGSize.zero
    private var layoutOptions: ReadingOptions?
    private var tool: ReadingTool?
    private var received: UUID?
    private var pending: ReadingCommand.Action?
    private var task: Task<Void, Never>?
    private var opened = false
    private var stopped = false
    private var panAxes = ReadingPanAxes(horizontal: false, vertical: false)
    private var failedToOpen = false
    private var fold: PaperFoldView?
    private var foldTask: Task<Void, Error>?
    private var foldStart: ReadingPosition?
    private var foldPage: Page?
    private var foldViewport: [String: Any]?
    private var syncTask: Task<Void, Never>?
    private var syncFingerprint: String?
    private var syncState: ReadingSyncState
    private var syncDestination: (expected: ReadingPosition, target: ReadingPosition)?

    init(_ input: FlowBookPages) {
        self.input = input
        position = input.book.position
        syncState = .load(book: input.book.id, pairedCode: ReadingSyncService.code)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic reader") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = input.options.theme.background
        archive.web.backgroundColor = input.options.theme.background
        archive.web.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(archive.web)
        archive.web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        archive.web.frame = view.bounds
        archive.web.configuration.userContentController.add(ReadingMessageHandler(self), name: "stillBook")
        let drag = FingerPageTurn(target: self, action: #selector(dragged(_:)))
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        drag.accepts = { [weak self] point in
            guard let self else { return false }
            return self.opened && !self.stopped && self.task == nil && self.fold == nil && self.pending == nil
                && self.panAxes.allowsHorizontalTurn(at: point.x, width: self.view.bounds.width)
        }
        view.addGestureRecognizer(drag)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.delegate = self
        tap.require(toFail: drag)
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panFixed(_:)))
        pan.minimumNumberOfTouches = 1; pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.delegate = self
        pan.require(toFail: drag)
        view.addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoomFixed(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        schedule()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        viewport = archive.web.bounds.size
        schedule()
    }

    func update(_ current: FlowBookPages) {
        let refreshSync = input.syncRefresh != current.syncRefresh
        input = current
        if let command = current.command, received != command.id {
            received = command.id
            pending = command.action
        }
        schedule()
        if refreshSync { requestReadingSync() }
    }

    func stop() {
        stopped = true
        archive.web.configuration.userContentController.removeScriptMessageHandler(forName: "stillBook")
        task?.cancel()
        // Let a locally saved page turn finish uploading during a quick handoff.
        if syncState.pending == nil { syncTask?.cancel() }
        foldTask?.cancel(); fold?.removeFromSuperview(); fold = nil
    }

    private var reflow: Bool {
        guard let old = layoutOptions else { return true }
        let now = input.options
        return layoutSize != viewport || old.theme != now.theme || old.font != now.font
            || old.fontSize != now.fontSize || old.lineHeight != now.lineHeight || old.margin != now.margin || old.pageFit != now.pageFit
    }

    private func schedule() {
        guard fold == nil, task == nil, isViewLoaded, !stopped, !failedToOpen, viewport.width > 1, viewport.height > 1,
              !opened || pending != nil || syncDestination != nil || reflow || marksNeedSync || tool != input.options.tool else { return }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if !self.opened { try await self.open() }
                try await self.refresh()
                self.task = nil
                self.schedule()
            } catch is CancellationError {
                self.task = nil
            } catch {
                self.task = nil
                self.pending = nil
                self.failedToOpen = self.page == nil
                self.input.onError(error.localizedDescription)
            }
        }
    }

    private func open() async throws {
        let format = input.book.format
        try await archive.load(input.shelf.source(input.book), format: format)
        if format == .txt {
            let url = input.shelf.source(input.book)
            let text = try await Task.detached { try Bookshelf.text(at: url) }.value
            _ = try await archive.execute("StillBook.setText(text)", ["text": text])
        } else {
            let chapters: [ReadingChapter] = try await archive.decode("return StillBook.contents()")
            input.outlineChanged(chapters)
        }
        marks = input.shelf.textMarks(input.book.id)
        _ = try await archive.execute("StillBook.prepare(true)")
        opened = true
        input.searchAvailable(BookSearchSource { [weak self] query in
            guard let self else { throw CancellationError() }
            return try await self.find(query)
        })
    }

    private func find(_ query: String) async throws -> ReadingSearchResults {
        var matches: [ReadingSearchHit] = []
        for section in 0..<input.book.pageCount {
            guard !stopped else { throw CancellationError() }
            let batch: [ReadingSearchHit] = try await archive.decode("return StillBook.search(section, query, limit)", [
                "section": section, "query": query, "limit": ReadingSearchResults.limit + 1 - matches.count
            ])
            matches.append(contentsOf: batch)
            if matches.count > ReadingSearchResults.limit { break }
        }
        return ReadingSearchResults(matches)
    }

    private func refresh() async throws {
        let config = input.options
        if tool != config.tool || marksNeedSync {
            marksNeedSync = false
            let data = try JSONEncoder().encode(marks)
            _ = try await archive.execute("StillBook.setMarks(values, tool)", [
                "values": try JSONSerialization.jsonObject(with: data), "tool": config.tool.rawValue
            ])
            tool = config.tool
        }
        if reflow {
            let size = viewport
            let anchored = position
            view.backgroundColor = config.theme.background
            archive.web.backgroundColor = config.theme.background
            try await layout(anchored, options: config, viewport: size)
            position.offset = anchored.offset
            layoutSize = size
            layoutOptions = config
            publish()
            requestReadingSync()
        }
        if let action = pending {
            pending = nil
            switch action {
            case .turn(let delta): try await turn(delta)
            case .jump(let target, let anchor):
                try await layout(target, anchor: anchor, options: input.options, viewport: viewport)
                if anchor == nil { position.offset = target.offset }
                publish(userMoved: true)
            }
        }
        if let synced = syncDestination {
            syncDestination = nil
            if position == synced.expected, syncState.pending == nil {
                try await layout(synced.target, options: input.options, viewport: viewport)
                position = synced.target
                publish()
            }
        }
    }

    private func layout(_ destination: ReadingPosition, anchor: String? = nil, options: ReadingOptions, viewport: CGSize) async throws {
        let section = min(input.book.pageCount - 1, max(0, destination.section))
        let settings: [String: Any] = [
            "viewportWidth": viewport.width, "viewportHeight": viewport.height,
            "theme": options.theme.webValue, "size": options.fontSize, "font": options.font.webValue,
            "lineHeight": options.lineHeight, "margin": options.margin, "verticalMargin": max(16, Int(view.safeAreaInsets.top)),
            "fill": options.pageFit == .fill, "offset": destination.offset, "anchor": anchor ?? ""
        ]
        let result: Page = try await archive.decode("return await StillBook.layout(section, settings)", [
            "section": section, "settings": settings
        ])
        position = ReadingPosition(section: section, offset: result.offset)
        panAxes = result.panAxes
        page = result
    }

    private func turn(_ delta: Int, interactive: Bool = false) async throws {
        guard let page else { return }
        let index = page.page + delta
        let section = position.section + delta
        let staysInSection = (0..<page.pageCount).contains(index)
        guard staysInSection || (0..<input.book.pageCount).contains(section) else { return }
        let previous = interactive || UIAccessibility.isReduceMotionEnabled ? nil : try? await snapshot()
        let cover = previous.map { UIImageView(image: $0) }
        if let cover {
            cover.frame = archive.web.frame
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.accessibilityElementsHidden = true
            view.addSubview(cover)
        }
        defer { cover?.removeFromSuperview() }
        if staysInSection {
            let next: Page = try await archive.decode("return await StillBook.present(index)", ["index": index])
            self.page = next
            position.offset = next.offset
        } else {
            try await layout(ReadingPosition(section: section, offset: delta < 0 ? -1 : 0), options: input.options, viewport: viewport)
        }
        if let previous, let next = try? await snapshot() {
            await animate(from: previous, to: next, forward: (delta > 0) != input.book.rightToLeft)
        }
        if !interactive { publish(userMoved: true) }
    }

    private func snapshot() async throws -> UIImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = archive.web.bounds
        configuration.afterScreenUpdates = true
        return try await archive.web.takeSnapshot(configuration: configuration)
    }

    private func animate(from previous: UIImage, to next: UIImage, forward: Bool) async {
        guard !stopped else { return }
        let curl = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                       options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
        func sheet(_ image: UIImage) -> UIViewController {
            let page = UIViewController()
            let photo = UIImageView(image: image)
            photo.contentMode = .scaleToFill
            photo.frame = page.view.bounds
            photo.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            page.view.addSubview(photo)
            return page
        }
        addChild(curl)
        curl.view.frame = archive.web.frame
        curl.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curl.setViewControllers([sheet(previous)], direction: .forward, animated: false)
        view.addSubview(curl.view)
        curl.didMove(toParent: self)
        await withCheckedContinuation { continuation in
            curl.setViewControllers([sheet(next)], direction: forward ? .forward : .reverse, animated: true) { _ in
                continuation.resume()
            }
        }
        curl.willMove(toParent: nil)
        curl.view.removeFromSuperview()
        curl.removeFromParent()
    }

    private func publish(userMoved: Bool = false) {
        if let page { input.positionChanged(position, page.fraction) }
        guard userMoved, page?.fixed == false, input.book.format == .epub, !ReadingSyncService.code.isEmpty else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let changedAt = max(now, max(syncState.lastSync, syncState.pending?.changedAt ?? 0) + 1)
        syncState.pending = .init(position: position, changedAt: changedAt)
        syncState.save(book: input.book.id)
        requestReadingSync()
    }

    private func requestReadingSync() {
        guard let pairing = ReadingSyncService.pairing, input.book.format == .epub, page?.fixed == false, syncTask == nil,
              !stopped || syncState.pending != nil else { return }
        let queued = syncState.pending
        let local = position
        syncTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.syncTask = nil
                if let next = self.syncState.pending, next != queued { self.requestReadingSync() }
            }
            do {
                let id: String
                if let existing = self.syncFingerprint { id = existing }
                else {
                    id = try await ReadingSyncService.fingerprint(self.input.shelf.source(self.input.book))
                    self.syncFingerprint = id
                }
                let source = queued?.position ?? local
                let anchor: ReadingSyncService.Envelope<ReadingSyncAnchor> = try await self.archive.decode(
                    "return StillBook.syncAnchor(section, offset)", ["section": source.section, "offset": source.offset]
                )
                guard let anchor = anchor.value else { return }
                let proposed = ReadingSyncBookmark(anchor: anchor, changedAt: queued?.changedAt ?? 0)
                let remote = try await ReadingSyncService.exchange(id: id, pairing: pairing, bookmark: proposed)
                try Task.checkCancellation()
                guard ReadingSyncService.pairing == pairing, self.syncState.pending == queued,
                      remote.changedAt >= self.syncState.lastSync, remote.length == anchor.length,
                      remote.signature == anchor.signature else { return }
                let acceptedLocal = remote.changedAt == proposed.changedAt && remote.offset == proposed.offset
                var destination: ReadingPosition?
                if !acceptedLocal {
                    guard !self.stopped else { return }
                    let result: ReadingSyncService.Envelope<ReadingPosition> = try await self.archive.decode(
                        "return StillBook.syncPosition(anchor)", ["anchor": remote.arguments]
                    )
                    guard let target = result.value, !self.stopped, self.syncState.pending == queued else { return }
                    destination = target
                }
                let persisted = ReadingSyncState.load(book: self.input.book.id, pairedCode: pairing.code)
                guard persisted.pending == queued, persisted.lastSync <= remote.changedAt else { return }
                if let destination, self.position == local, destination != local {
                    self.syncDestination = (local, destination)
                }
                self.syncState.lastSync = remote.changedAt
                self.syncState.pending = nil
                self.syncState.save(book: self.input.book.id)
                self.schedule()
            } catch {
                // The bookshelf already saved the page. Retry the queued move on the next refresh.
            }
        }
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer is UIPinchGestureRecognizer { return page?.fixed == true && fold == nil }
        if let pan = recognizer as? UIPanGestureRecognizer {
            guard page?.fixed == true, fold == nil else { return false }
            let translation = pan.translation(in: view)
            let startX = pan.location(in: view).x - translation.x
            return panAxes.shouldPan(translation: translation, startX: startX, viewportWidth: view.bounds.width)
        }
        return true
    }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer is UITapGestureRecognizer && !(other is FingerPageTurn)
    }
    @objc private func zoomFixed(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .changed, page?.fixed == true else { return }
        let point = pinch.location(in: view)
        let scale = pinch.scale
        pinch.scale = 1
        let arguments: [String: Any] = ["factor": scale, "x": point.x / max(1, view.bounds.width), "y": point.y / max(1, view.bounds.height)]
        let section = position.section
        archive.web.callAsyncJavaScript("StillBook.zoomFixed(factor,x,y); return StillBook.fixedPanAxes()", arguments: arguments,
                                        in: nil, in: .page) { [weak self] result in
            guard let self, self.position.section == section, case .success(let value) = result,
                  let axes = value as? [String: Bool], let horizontal = axes["horizontal"], let vertical = axes["vertical"] else { return }
            self.panAxes = ReadingPanAxes(horizontal: horizontal, vertical: vertical)
        }
    }

    @objc private func panFixed(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .changed else { return }
        let delta = pan.translation(in: view)
        pan.setTranslation(.zero, in: view)
        archive.web.callAsyncJavaScript("StillBook.panFixed(dx,dy)", arguments: ["dx": delta.x, "dy": delta.y], in: nil, in: .page, completionHandler: nil)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: archive.web)
        let x = point.x / max(1, archive.web.bounds.width)
        let y = point.y / max(1, archive.web.bounds.height)
        guard opened, fold == nil else { return }
        Task {
            let result = try? await archive.execute("return StillBook.linkAt(x,y)", ["x": x, "y": y])
            if let link = result as? [String: Any], let section = link["section"] as? Int {
                pending = .jump(ReadingPosition(section: section), anchor: link["anchor"] as? String)
                schedule()
            } else if x >= 0.25 && x <= 0.75 { input.toggleControls() }
            else { acceptEdge(x < 0.25 ? -1 : 1) }
        }
    }

    @objc private func dragged(_ drag: FingerPageTurn) {
        switch drag.state {
        case .began:
            let sign: CGFloat = drag.travel < 0 ? -1 : 1
            let delta = (sign < 0) != input.book.rightToLeft ? 1 : -1
            guard let page, (0..<page.pageCount).contains(page.page + delta) ||
                (0..<input.book.pageCount).contains(position.section + delta) else { return }
            guard let sheet = PaperFoldView(surface: archive.web, sign: sign, color: input.options.theme.background, contact: drag.start) else { return }
            input.readingGesture()
            foldStart = position; foldPage = page; foldViewport = nil; fold = sheet
            view.addSubview(sheet)
            sheet.follow(drag.current)
            foldTask = Task {
                if page.fixed == true {
                    let viewport = try await archive.execute("return StillBook.captureFixedViewport()")
                    guard fold === sheet, !stopped else { throw CancellationError() }
                    foldViewport = viewport as? [String: Any]
                }
                try Task.checkCancellation()
                try await turn(delta, interactive: true)
            }
        case .changed:
            fold?.follow(drag.current)
        case .ended, .cancelled:
            guard let sheet = fold, let origin = foldStart, let originalPage = foldPage else { return }
            sheet.follow(drag.current)
            let completed = drag.state == .ended && sheet.shouldComplete(drag)
            let loading = foldTask
            Task { [weak self] in
                await self?.finishFold(sheet, completed: completed, origin: origin, originalPage: originalPage, loading: loading)
            }
        default: break
        }
    }

    private func finishFold(_ sheet: PaperFoldView, completed: Bool, origin: ReadingPosition,
                            originalPage: Page, loading: Task<Void, Error>?) async {
        guard fold === sheet, !stopped else { return }
        func settle(_ finish: Bool) async {
            await withCheckedContinuation { continuation in
                sheet.settle(finish) { continuation.resume() }
            }
        }
        // Unfold immediately on release. Keep the destination underneath until the
        // fully opaque original sheet covers any WebKit navigation back to it.
        if !completed { await settle(false) }
        var failure: Error?
        do { try await loading?.value } catch { failure = error }
        guard fold === sheet, !stopped else { return }
        if completed && failure == nil {
            await settle(true)
        } else {
            if completed { await settle(false) }
            guard fold === sheet, !stopped else { return }
            do {
                if failure == nil, position.section == origin.section {
                    let restored: Page = try await archive.decode("return await StillBook.present(index)", ["index": originalPage.page])
                    page = restored
                    panAxes = restored.panAxes
                } else {
                    try await layout(origin, options: input.options, viewport: viewport)
                }
                if let foldViewport, fold === sheet, !stopped {
                    panAxes = try await archive.decode("return StillBook.restoreFixedViewport(state)", ["state": foldViewport])
                }
            } catch {
                failure = error
                page = originalPage
                panAxes = originalPage.panAxes
                layoutSize = .zero
            }
            position = origin
        }
        guard fold === sheet, !stopped else { return }
        sheet.removeFromSuperview()
        fold = nil
        foldTask = nil
        foldStart = nil
        foldPage = nil
        foldViewport = nil
        if let failure { input.onError(failure.localizedDescription) }
        else if completed { publish(userMoved: true) }
        schedule()
    }

    private func acceptEdge(_ edge: Int) {
        guard opened, fold == nil, task == nil, pending == nil else { return }
        if edge == 0 { input.toggleControls() }
        else {
            pending = .turn(input.book.rightToLeft ? -edge : edge)
            schedule()
        }
    }

    fileprivate func receive(_ body: Any) {
        guard !stopped, let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "tap":
            if let edge = message["value"] as? Int { acceptEdge(edge) }
        case "mark", "removeMark":
            guard let value = message["value"], let data = try? JSONSerialization.data(withJSONObject: value),
                  let mark = try? JSONDecoder().decode(ReadingTextMark.self, from: data),
                  (0..<input.book.pageCount).contains(mark.section), mark.start >= 0, mark.end > mark.start,
                  mark.tool == .highlight || mark.tool == .underline else { return }
            var next = marks
            if type == "removeMark" {
                guard let index = next.firstIndex(of: mark) else { return }
                next.remove(at: index)
            } else {
                guard !next.contains(mark) else { return }
                next.append(mark)
            }
            do {
                try input.shelf.saveTextMarks(next, bookID: input.book.id)
                marks = next
            } catch {
                marksNeedSync = true
                input.onError(error.localizedDescription)
                schedule()
            }
        case "link":
            guard let value = message["value"] as? [String: Any], let section = value["section"] as? Int,
                  let anchor = value["anchor"] as? String else { return }
            pending = .jump(ReadingPosition(section: section), anchor: anchor)
            schedule()
        default: break
        }
    }
}

@MainActor
private final class ReadingMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: FlowBookController?
    init(_ owner: FlowBookController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        owner?.receive(message.body)
    }
}
