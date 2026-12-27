import SwiftUI
import PencilKit
import UniformTypeIdentifiers

private extension Paper {
    static let previewIDs = Dictionary(uniqueKeysWithValues: allCases.map { ($0, UUID()) })
    var previewID: UUID { Self.previewIDs[self]! }
}

enum NotebookEraserMode: String, CaseIterable, Identifiable {
    case standard, area

    var id: Self { self }
    var title: String { self == .area ? "Erase area" : "Standard eraser" }
    var symbol: String { self == .area ? "eraser.line.dashed" : "eraser" }
}

enum NotebookToolbarTool: Equatable {
    case pens, eraser

    static func active(for tool: InkTool, readOnly: Bool) -> Self? {
        guard !readOnly else { return nil }
        if tool == .eraser { return .eraser }
        return tool.isShape || tool == .lasso ? nil : .pens
    }

    func paletteAfterTap(active: Self?, open: Self?) -> Self? {
        active == self && open != self ? self : nil
    }
}

@MainActor struct EditorView: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let stickyPeel: ((StickyPeelEvent) -> Void)?
    let closeToLibrary: (() -> Void)?
    let stickySlot: ClosedStickySlot?
    let startInReadingMode: Bool
    let initialPageID: UUID?
    let navigationSequence: Int
    let followLink: ((PageLinkRequest, Bool) -> Void)?
    let returnFromLink: (() -> Void)?
    @StateObject private var session = WritingSession()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlockedNotebook = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.automaticCaptureAllowed) private var automaticCaptureAllowed
    @ScaledMetric(relativeTo: .caption2) private var toolRowHeight: CGFloat = 52
    @State private var toolsHidden = true
    @State private var toolPalette: NotebookToolbarTool?
    @AppStorage("still.lastWritingPen") private var lastWritingPen = InkTool.pen.rawValue
    private var rememberedPen: InkTool {
        if stickySlot != nil, let pen = store.library.preferences.stickyTools?.writingInk?.pen { return pen }
        if let pen = store.library.preferences.lastNotebookPen?.pen { return pen }
        return InkTool(rawValue: lastWritingPen).flatMap { $0.isWritingPen ? $0 : nil } ?? .pen
    }
    private var activeToolbarTool: NotebookToolbarTool? {
        NotebookToolbarTool.active(for: session.tool, readOnly: session.readOnly)
    }

    private func resumePen() {
        session.areaErasing = false
        session.tool = rememberedPen
        session.readOnly = false
    }
    @AppStorage("still.notebookEraserMode") private var eraserMode = NotebookEraserMode.standard
    @AppStorage("still.toolButtonX") private var toolButtonX = 0.0
    @AppStorage("still.toolButtonY") private var toolButtonY = 0.0
    @Environment(\.stickyDeskSize) private var stickyDeskSize
    @GestureState private var toolDrag = CGSize.zero
    @State private var index = 0
    @State private var spreadNavigation = SpreadNavigation()
    @State private var foldIntent = NotebookFoldIntent()
    @State private var pendingSpread: Bool?
    @State private var captureFlow = ClosedCaptureFlow(returnsWhenOpened: false)
    @State private var captureDestination: NotebookDestination?
    @State private var layerStackOpen = false
    @State private var nextLayerPanel: Panel?
    @State private var panel: Panel?
    @State private var share: SharedFile?
    @State private var exporting = false
    @State private var remarkableSource: RemarkableImportRequest?
    @State private var recognizing = false
    @State private var showShredder = false
    @State private var recognitionTask: Task<Void, Never>?
    @State private var recognitionID: UUID?
    @State private var conversion: HandwritingDraft?
    @State private var copiedConversion = false
    @State private var rename = false
    @State private var title = ""
    @State private var tags = ""
    @State private var attachmentPicker: NotebookImportKind?
    @State private var attachmentPageID: UUID?
    @State private var attachmentRequest: UUID?
    @State private var importingImage = false
    @State private var imageTarget: UUID?
    @State private var pageQuery = ""
    @State private var pageSearch: NotebookSearch.Results = .empty
    @State private var completedPageQuery = ""
    @State private var initialized = false
    @State private var lastTurn = Date.distantPast
    @State private var pendingDestination: NotebookDestination?
    @State private var openedDestination: NotebookDestination?
    @State private var placedNoteTarget: PlacedNoteTarget?
    @State private var editingStickyLayer: PlacedNoteTarget?
    @State private var deletingStickyLayer: PlacedNoteTarget?
    enum Panel: String, Identifiable { case tools, paper, layers, pages, text, details, contents, search, bookmarks, conversion, quickNotes, placeQuickNote, pageLinks, rain, transcript, voiceClips; var id: String { rawValue } }
    private var book: Notebook? { store.notebook(bookID) }
    private var pageIDs: [UUID] { book?.pages.map(\.id) ?? [] }
    private var page: NotePage? { guard let b = book, b.pages.indices.contains(index) else { return nil }; return b.pages[index] }

    init(store: NotebookStore, bookID: UUID, initialPageID: UUID? = nil, startInReadingMode: Bool = false,
         navigationSequence: Int = 0, followLink: ((PageLinkRequest, Bool) -> Void)? = nil,
         returnFromLink: (() -> Void)? = nil, stickySlot: ClosedStickySlot? = nil, stickyPeel: ((StickyPeelEvent) -> Void)? = nil,
         closeToLibrary: (() -> Void)? = nil) {
        self.store = store; self.bookID = bookID; self.startInReadingMode = startInReadingMode
        self.initialPageID = initialPageID
        self.navigationSequence = navigationSequence
        self.followLink = followLink
        self.returnFromLink = returnFromLink
        self.stickySlot = stickySlot
        if stickySlot != nil {
            let legacy = UserDefaults.standard.string(forKey: "still.lastWritingPen") ?? ""
            _session = StateObject(wrappedValue: WritingSession(stickyPad: store, fallback: InkTool(rawValue: legacy) ?? .pen))
        }
        self.stickyPeel = stickyPeel
        self.closeToLibrary = closeToLibrary
        let book = store.notebook(bookID)
        let target = initialPageID.flatMap { id in book?.pages.firstIndex(where: { $0.id == id }) } ?? book?.lastPage ?? 0
        _index = State(initialValue: min(max(0, target), max(0, (book?.pages.count ?? 1) - 1)))
    }

    var body: some View {
        let locked = NotebookPIN.isLocked(bookID)
        Group {
            if locked && !unlockedNotebook {
                NotebookPINPrompt(title: book?.title ?? "Notebook", notebookID: bookID, cancel: returnFromLink) { unlockedNotebook = true }
            } else {
                editor
            }
        }
        .overlay {
            if locked, scenePhase != .active, unlockedNotebook {
                Palette.paper.ignoresSafeArea().overlay { Image(systemName: "lock").foregroundStyle(Palette.muted) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { unlockedNotebook = false }
        }
    }

    private var editorCanvas: some View {
        GeometryReader { geo in
            let desk = stickySlot == nil ? nil : stickyDeskSize
            let size = desk ?? geo.size
            let layout = EditorToolsLayout(size: size, x: toolButtonX, y: toolButtonY,
                                           drag: toolDrag, paletteHeight: toolRowHeight + 60)
            let paperOrigin = desk == nil ? CGPoint.zero : geo.frame(in: .named("sticky-desk")).origin
            let controls = (toolsHidden ? [layout.toggle] : [layout.toggle, layout.palette]).map {
                $0.offsetBy(dx: -paperOrigin.x, dy: -paperOrigin.y)
            }
            ZStack(alignment: .topLeading) {
                CurlBook(store: store, session: session, bookID: bookID, index: $index, animated: store.library.preferences.pageCurl && !reduceMotion,
                         spread: stickySlot == nil && spreadNavigation.isSpread,
                         spreadAnchor: book?.pages.firstIndex(where: { $0.id == spreadNavigation.anchor }) ?? index,
                         divisions: divisionFrames(geo), addPartner: addSpreadPartner, turnPage: turn, stickyPeel: stickyPeel,
                         stickyInputEnabled: automaticCaptureAllowed && !navigationBusy && toolPalette == nil,
                         stickyControlFrames: controls,
                         stickyToolbarVisible: !toolsHidden)
                    .ignoresSafeArea(.container, edges: stickySlot == nil ? .all : [])
                    .allowsHitTesting(!recognizing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PaperDisplayOverlay().ignoresSafeArea(.container)
                if desk == nil { floatingTools(size: size, layout: layout) }
                if session.stickyShelf.isOpen {
                    StickyShelf(store: store, session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                if session.placingOnPage {
                    HStack {
                        Image(systemName: session.pendingAttachment != nil ? "paperclip" : session.transcriptPlacement == nil ? "link" : "waveform")
                        Text(session.pendingAttachment != nil ? "Tap the page to place the file" : session.transcriptPlacement == nil ? "Tap the page to place the link" : "Tap to place the transcript")
                        Button("Cancel") { session.pendingAttachment = nil; session.pageLinkPlacement = nil; session.transcriptPlacement = nil }
                    }
                    .font(.callout).padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 8)
                }
                if recognizing {
                    VStack { ProgressView("Reading your writing…"); Button("Cancel") { cancelRecognition() } }
                        .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                if exporting {
                    ProgressView("Preparing export…").padding(16)
                        .background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .preference(key: StickyDeskToolsKey.self,
                        value: desk == nil ? nil : AnyView(floatingTools(size: size, layout: layout)))
        }
        .background(Palette.paper).foregroundStyle(Palette.ink)
        .overlay(alignment: .bottomLeading) {
            if let returnFromLink, !session.stickyShelf.isOpen && !session.placingOnPage && toolPalette == nil {
                Button(action: returnFromLink) {
                    Label("Back", systemImage: "chevron.backward").font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                }
                .padding(10)
                .accessibilityLabel("Back to previous page")
                .accessibilityIdentifier("linked-page-back")
                .disabled(session.isWriting || session.isTurning)
            }
        }
        .statusBarHidden()
    }

    private var navigationRequests: some View {
        editorCanvas
        .onChange(of: navigationSequence) { _, _ in
            if let initialPageID { openPage(initialPageID) }
            session.readOnly = startInReadingMode
        }
        .onChange(of: session.requestedNotebookDestination) { _, request in
            guard let request else { return }
            session.finishPageLinkRequest()
            followLink?(request, session.readOnly)
        }
        .onChange(of: session.stickyShelf) { _, shelf in
            if !shelf.isOpen { applyCaptureTransition(); applyPendingSpread() }
        }
        .onChange(of: session.selectionRecognition?.id) { _, _ in
            guard let request = session.selectionRecognition else { return }
            session.selectionRecognition = nil
            recognize(request)
        }
        .onChange(of: session.tool) { _, pen in
            if stickySlot == nil && pen.isWritingPen { lastWritingPen = pen.rawValue }
        }
    }

    private var editorLifecycle: some View {
        navigationRequests
        .onAppear {
            if !initialized {
                if stickySlot == nil {
                    session.connectToolSettings(store)
                    session.restoreTool(fallback: rememberedPen)
                } else if session.tool == .eraser {
                    session.areaErasing = eraserMode == .area
                }
                session.readOnly = startInReadingMode
                store.recordNotebookOpened(bookID)
                initialized = true
            }
            session.activePageID = page?.id; store.rememberPage(bookID, index: index)
            spreadNavigation.reconcile(current: page?.id, pages: pageIDs)
        }
        .task(id: bookID) {
            do {
                let layers = try await store.recoverOriginalInkIfAvailable(bookID)
                if let page, let layer = layers[page.id] { session.rememberRecoveredLayer(layer, pageID: page.id) }
            } catch is CancellationError { }
            catch { store.error = error.localizedDescription }
        }
        .onDisappear { attachmentRequest = nil; cancelRecognition(); store.flushNavigationEdits() }
        .onChange(of: store.library.preferences.toolWidths) { _, values in session.refreshToolSettings(values) }
        .onChange(of: store.library.preferences.toolWidthPresets) { _, values in session.refreshWidthPresets(values) }
        .onChange(of: store.library.preferences.toolDensities) { _, values in session.refreshDensitySettings(values) }
    }

    private var pageObservers: some View {
        editorLifecycle
        .onChange(of: index) { _, value in
            if let placement = session.pageLinkPlacement, placement.sourcePageID != page?.id { session.pageLinkPlacement = nil }
            attachmentRequest = nil
            if session.pendingAttachment?.pageID != page?.id { session.pendingAttachment = nil }
            if let placement = session.transcriptPlacement, placement.sourcePageID != page?.id { session.transcriptPlacement = nil }
            spreadNavigation.reconcile(current: page?.id, pages: pageIDs)
            store.rememberPage(bookID, index: value)
        }
        .onChange(of: session.activePageID) { _, id in
            if let id, let position = book?.pages.firstIndex(where: { $0.id == id }), position != index { index = position }
        }
        .onChange(of: book?.pages.map(\.id)) { _, _ in
            // Page actions already update index to their intended destination.
            // The active canvas may still be the old page until its curl ends.
            spreadNavigation.reconcile(current: page?.id ?? session.activePageID, pages: pageIDs)
            if let active = spreadNavigation.active, let position = book?.pages.firstIndex(where: { $0.id == active }) { index = position }
        }
    }

    private var observedEditor: some View {
        pageObservers
        .onChange(of: session.isWriting) { _, _ in applyPendingSpread() }
        .onChange(of: session.isTurning) { _, _ in applyPendingSpread() }
        .onChange(of: session.readOnly) { _, reading in if reading { toolPalette = nil } }
        .onChange(of: recognizing) { _, _ in applyPendingSpread() }
        .onChange(of: panel) { _, value in
            if value != nil { toolsHidden = true; toolPalette = nil }
            applyPendingSpread()
        }
        .onChange(of: navigationBusy) { _, _ in applyCaptureTransition(); applyPendingSpread() }
        .onChange(of: automaticCaptureAllowed) { _, _ in applyCaptureTransition(); applyPendingSpread() }
        .preference(key: StickyEditorBusyKey.self, value: stickySlot != nil && navigationBusy)
        .modifier(NotebookHingeObserver(enabled: stickySlot == nil) { status, degrees in
            captureFlow.receive(status); applyCaptureTransition()
            if let requested = foldIntent.update(status: status, degrees: degrees) { requestSpread(requested) }
        })
        .onChange(of: session.requestedPageID) { _, value in
            if let value, let target = book?.pages.firstIndex(where: { $0.id == value }) { index = target }
            session.requestedPageID = nil
        }
    }

    private var editor: some View {
        observedEditor
        .modifier(NotebookImportSheet(kind: $attachmentPicker) { _, urls in
            if let url = urls.first, let id = attachmentPageID { prepareAttachment(url, on: id) }
        })
        .overlay(alignment: .top) {
            if attachmentRequest != nil { ProgressView("Preparing attachment").padding().background(.regularMaterial, in: Capsule()) }
        }
        .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
        .sheet(item: $remarkableSource) { RemarkableSourceView(request: $0) }
        .onChange(of: session.requestedQuickNoteID) { _, value in
            if !session.readOnly, let value, let page { placedNoteTarget = PlacedNoteTarget(id: value, pageID: page.id) }
            session.requestedQuickNoteID = nil
        }
        .sheet(item: $placedNoteTarget) { target in
            NavigationStack {
                PlacedQuickNoteEditor(store: store, bookID: bookID, pageID: target.pageID, noteID: target.id)
            }
        }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                guard !session.readOnly, let target = imageTarget else { return }
                try store.setImageBackground(url, bookID: bookID, pageID: target)
            } catch { store.error = error.localizedDescription }
            imageTarget = nil
        }
        .fullScreenCover(item: $openedDestination) { target in
            LinkedNotebookView(store: store, bookID: target.id, pageID: target.pageID)
        }
        .fullScreenCover(isPresented: $showShredder, onDismiss: {
            guard let current = book, current.deletedAt == nil, !current.pages.isEmpty else { dismiss(); return }
            if index >= current.pages.count { index = current.pages.count - 1 }
        }) { ShredderScreen(store: store) }
        .fullScreenCover(item: $captureDestination, onDismiss: { store.flushNavigationEdits() }) { _ in
            ClosedStickyStack(store: store, returnPosture: { status, degrees in
                captureFlow.receive(status)
                if let value = foldIntent.update(status: status, degrees: degrees) { requestSpread(value) }
            })
        }
        .sheet(item: $panel, onDismiss: {
            editingStickyLayer = nil; deletingStickyLayer = nil
            if let target = pendingDestination { pendingDestination = nil; openedDestination = target }
        }) { item in
            NavigationStack {
                panelContent(item)
                    .navigationTitle(panelTitle(item)).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } } }
            }.presentationDetents([.tools, .layers, .pages, .text, .conversion, .quickNotes, .placeQuickNote, .pageLinks, .transcript, .voiceClips].contains(item) ? [.large] : [.medium, .large]).presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder private func panelContent(_ item: Panel) -> some View {
        switch item {
        case .rain:
            NotebookRainSettings()
        case .voiceClips:
            if let page {
                PageVoicePicker { clip in
                    panel = nil
                    prepareAttachment(clip.url, on: page.id, title: clip.name, voice: true)
                }
            }
        case .transcript:
            if let page {
                VoiceTranscript(haptics: store.library.preferences.haptics) { text in
                    session.transcriptPlacement = TranscriptPlacement(sourcePageID: page.id, text: text)
                    panel = nil
                }.disabled(session.readOnly)
            }
        case .pageLinks:
            if let page {
                PageLinkPicker(store: store, sourceBookID: bookID, sourcePageID: page.id) { placement in
                    session.pageLinkPlacement = placement
                    panel = nil
                }.disabled(session.readOnly)
            }
        case .quickNotes:
            if let page { QuickNotesOnPageView(store: store, bookID: bookID, pageID: page.id).disabled(session.readOnly) }
        case .placeQuickNote:
            if let page {
                QuickNoteDestinationView(store: store, sourceID: bookID, sourcePageID: page.id) { target in
                    pendingDestination = target; panel = nil
                }.disabled(session.readOnly)
            }
        case .conversion:
            VStack(alignment: .leading, spacing: 18) {
                Text("Review text").font(.system(size: 28, design: .serif))
                if let source = conversion?.pageID, let position = book?.pages.firstIndex(where: { $0.id == source }) {
                    Text("FROM PAGE \(position + 1)").font(.caption.monospaced()).foregroundStyle(Palette.muted)
                }
                Text("Review the text before saving.").font(.subheadline).foregroundStyle(Palette.muted)
                TextEditor(text: Binding(get: { conversion?.text ?? "" }, set: { conversion?.text = $0; copiedConversion = false }))
                    .font(.system(size: 20, design: .serif)).scrollContentBackground(.hidden)
                    .padding(12).background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Recognized handwriting")
                Button(copiedConversion ? "Copied" : "Copy text", systemImage: copiedConversion ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = conversion?.text; copiedConversion = true
                }.disabled(conversion?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if !session.readOnly {
                    if conversion?.selection?.supportsReplacement == true {
                        Button("Replace selected handwriting", action: replaceHandwriting)
                            .buttonStyle(.borderedProminent).tint(Palette.accent)
                            .disabled(conversion?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    }
                    Button { keepConversion(.newPage) } label: { Label("Save to new page", systemImage: "doc.badge.plus").frame(maxWidth: .infinity).padding(8) }.buttonStyle(.borderedProminent).tint(Palette.accent).disabled(conversion?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    if conversion?.selection == nil { Button("Append to original page") { keepConversion(.append) }.frame(maxWidth: .infinity).disabled(conversion?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    }
                } else { Text("Return to writing mode to keep this text in your notebook.").font(.caption).foregroundStyle(Palette.muted) }
            }.padding(24).background(Palette.paper)
        case .search:
            let found = completedPageQuery == pageQuery ? pageSearch : .empty
            List {
                if pageQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Search notebook", systemImage: "magnifyingglass")
                } else if found.hits.isEmpty {
                    ContentUnavailableView("No matching pages", systemImage: "magnifyingglass", description: Text("Try another word or phrase."))
                }
                ForEach(found.hits) { hit in
                    Button { openPage(hit.pageID); panel = nil } label: { SearchHitRow(hit: hit) }.buttonStyle(.plain)
                }
                if found.total > found.hits.count { Text("Showing \(found.hits.count) of \(found.total) pages. Narrow your search to find more.").font(.caption).foregroundStyle(.secondary) }
            }.searchable(text: $pageQuery, prompt: "Search page text")
                .task(id: pageQuery, priority: .userInitiated) {
                    let query = pageQuery
                    let books = book.map { [$0] } ?? []
                    if !query.isEmpty {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    }
                    let worker = Task.detached(priority: .userInitiated) {
                        NotebookSearch.pages(in: books, query: query)
                    }
                    let found = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    guard !Task.isCancelled else { return }
                    pageSearch = found
                    completedPageQuery = query
                }
        case .bookmarks:
            let marked = Array((book?.pages ?? []).enumerated()).filter { $0.element.bookmarked }
            List {
                if marked.isEmpty { ContentUnavailableView("No bookmarks", systemImage: "bookmark") }
                ForEach(marked, id: \.element.id) { position, page in
                    PageNameRow(store: store, bookID: bookID, page: page, index: position,
                                canRename: !session.readOnly, bookmarkList: true) {
                        openPage(page.id); panel = nil
                    }
                }
            }
        case .contents:
            List(book?.outline ?? []) { entry in
                Button {
                    if let target = book?.pages.firstIndex(where: { $0.id == entry.pageID }) { index = target }
                    panel = nil
                } label: {
                    HStack {
                        Text(entry.title).font(.system(size: 18, design: .serif)).padding(.leading, CGFloat(entry.depth) * 14)
                        Spacer()
                        if let target = book?.pages.firstIndex(where: { $0.id == entry.pageID }) { Text("\(target + 1)").font(.caption.monospaced()).foregroundStyle(.secondary) }
                    }.padding(.vertical, 5)
                }.buttonStyle(.plain)
            }
        case .tools:
            Form {
                if session.tool != .lasso {
                    Section(session.tool == .eraser ? "Eraser size" : "Stroke size") { ToolWidthControl(session: session) }
                }
                Section("Writing instrument") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], spacing: 14) {
                        ForEach(InkTool.allCases.filter { ![.eraser, .lasso].contains($0) }) { tool in
                            Button { session.tool = tool } label: { VStack(spacing: 9) { tool.nibIcon(size: 27); Text(tool.title).font(.caption) }.frame(maxWidth: .infinity).padding(12).background(session.tool == tool ? Palette.accent.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain).accessibilityIdentifier("ink-tool-\(tool.rawValue)")
                        }
                    }
                }
                Section("Ink") { HStack { ForEach(Palette.colors, id: \.self) { color in Button { session.color = color } label: { Circle().fill(Color(hex: color)).frame(width: 27, height: 27).overlay(Circle().stroke(.gray.opacity(0.3))).overlay { if session.color == color { Image(systemName: "checkmark").font(.caption).foregroundStyle(color == "#FFFFFF" ? .black : .white) } } }.buttonStyle(.plain).accessibilityLabel("Ink \(color)") } } }
            }
        case .paper:
            ScrollView { VStack(alignment: .leading, spacing: 20) {
                ForEach(Paper.categories, id: \.self) { category in
                    Text(category.uppercased()).font(.caption.monospaced()).foregroundStyle(Palette.muted)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: 18) {
                ForEach(Paper.allCases.filter { $0.category == category }) { paper in
                    Button {
                        updatePage { $0.paper = paper; $0.imageBackground = nil; $0.background = nil; $0.pdf = nil; $0.originalTemplateVisible = nil; $0.referenceArtwork?.showsPaper = false; $0.links = nil; $0.sourceText = nil }; panel = nil
                    } label: {
                        VStack { LibraryPageThumbnail(bookID: bookID, page: NotePage(id: paper.previewID, paper: paper, layers: [], geometry: page?.geometry, sizing: page?.sizing), assets: store.assets, warm: store.library.preferences.warmPaper).aspectRatio(page?.canvas.aspectRatio ?? 0.75, contentMode: .fit).overlay(RoundedRectangle(cornerRadius: 4).stroke(page?.paper == paper ? Palette.accent : Palette.muted.opacity(0.2), lineWidth: page?.paper == paper ? 2 : 1)); Text(paper.title).font(.caption) }
                    }.buttonStyle(.plain)
                }
                    }
                }
            }.padding(24) }.background(Palette.desk)
        case .layers:
            List {
                if page?.referenceArtwork != nil || page?.originalTemplateVisible != nil {
                    Section("Preserved page artwork") {
                        if page?.referenceArtwork != nil {
                            Toggle("Original ink", isOn: Binding(get: { page?.referenceArtwork?.showsInk ?? true }, set: { value in updatePage { $0.referenceArtwork?.showsInk = value } }))
                            Toggle("Original template", isOn: Binding(get: { page?.referenceArtwork?.showsPaper ?? true }, set: { value in updatePage { $0.referenceArtwork?.showsPaper = value } })).accessibilityIdentifier("original-template-visibility")
                            Text("The original ink keeps its appearance. Individual stroke editing is available only on pages with translated handwriting.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Toggle("Original template", isOn: Binding(get: { page?.originalTemplateVisible ?? true }, set: { value in updatePage { $0.originalTemplateVisible = value } })).accessibilityIdentifier("original-template-visibility")
                        }
                    }
                }
                Section("Top layers appear above lower layers") {
                    ForEach((page?.layers ?? []).reversed()) { layer in
                        VStack(alignment: .leading) {
                            HStack {
                                Button { session.select(layer) } label: { Image(systemName: page.flatMap { session.selectedLayer(in: $0)?.id } == layer.id ? "pencil.circle.fill" : "circle") }.buttonStyle(.plain).accessibilityLabel("Select \(layer.name)")
                                TextField("Layer name", text: Binding(get: { page?.layers.first(where: { $0.id == layer.id })?.name ?? "" }, set: { name in updateLayer(layer.id) { $0.name = name } }))
                                Spacer()
                                Button { updateLayer(layer.id) { $0.locked.toggle() } } label: { Image(systemName: layer.locked ? "lock.fill" : "lock.open") }.buttonStyle(.borderless).accessibilityLabel("\(layer.locked ? "Unlock" : "Lock") layer: \(layer.name)").accessibilityValue(layer.locked ? "Locked" : "Unlocked")
                                Button { updateLayer(layer.id) { $0.visible.toggle() } } label: { Image(systemName: layer.visible ? "eye" : "eye.slash") }.buttonStyle(.borderless).accessibilityLabel("\(layer.visible ? "Hide" : "Show") layer: \(layer.name)").accessibilityValue(layer.visible ? "Visible" : "Hidden")
                            }
                            Slider(value: Binding(get: { page?.layers.first(where: { $0.id == layer.id })?.opacity ?? 1 }, set: { value in updateLayer(layer.id) { $0.opacity = value } }), in: 0...1)
                            if layer.isFineliner { Text("Fineliner · Stroke eraser · Lasso to move. Long press for more actions.").font(.caption).foregroundStyle(.secondary) }
                            if layer.isHighlighter { Text("Highlight strength · Stroke eraser · Lasso to move. Long press for more actions.").font(.caption).foregroundStyle(.secondary) }
                        }.swipeActions { Button("Delete", role: .destructive) {
                            guard (page?.layers.count ?? 0) > 1 else { return }
                            updatePage { $0.layers.removeAll { $0.id == layer.id } }; session.layerID = nil
                        }.disabled((page?.layers.count ?? 0) <= 1) }
                    }
                    .onMove { from, to in
                        updatePage { p in
                            var topFirst = Array(p.layers.reversed())
                            topFirst.move(fromOffsets: from, toOffset: to)
                            p.layers = Array(topFirst.reversed())
                        }
                    }
                }
                if let page {
                    ForEach((page.quickNotes ?? []).reversed()) { note in
                        let target = PlacedNoteTarget(id: note.id, pageID: page.id)
                        StickyNoteLayers(store: store, bookID: bookID, pageID: page.id, note: note,
                                         editWriting: { editingStickyLayer = target },
                                         delete: { deletingStickyLayer = target }).disabled(session.readOnly)
                    }
                }
                Button("Add ink layer", systemImage: "plus", action: addInkLayer)
                    .disabled(session.readOnly || (page?.layers.count ?? 0) >= 100)
                Text("Select ink with the lasso, then tap the selection to cut, copy, duplicate or move it. Edits affect the active layer.").font(.caption).foregroundStyle(.secondary)
            }.toolbar { EditButton() }
            .navigationDestination(item: $editingStickyLayer) { target in
                PlacedQuickNoteEditor(store: store, bookID: bookID, pageID: target.pageID, noteID: target.id)
            }
            .onChange(of: editingStickyLayer) { previous, current in
                guard current == nil, let target = previous,
                      store.pageContent(bookID: bookID, pageID: target.pageID)?.quickNotes?
                        .first(where: { $0.id == target.id })?.crop != nil else { return }
                store.fitPlacementToWriting(bookID: bookID, pageID: target.pageID, noteID: target.id)
            }
            .confirmationDialog("Delete this sticky note from the page?",
                isPresented: Binding(get: { deletingStickyLayer != nil }, set: { if !$0 { deletingStickyLayer = nil } }),
                titleVisibility: .visible, presenting: deletingStickyLayer) { target in
                Button("Delete from page", role: .destructive) {
                    store.removePlacedNote(bookID: bookID, pageID: target.pageID, noteID: target.id)
                    store.flushNavigationEdits()
                }
            }
        case .pages:
            List {
                ForEach(Array((book?.pages ?? []).enumerated()), id: \.element.id) { position, p in
                    PageNameRow(store: store, bookID: bookID, page: p, index: position,
                                canRename: !session.readOnly, current: position == index) {
                        openPage(p.id); panel = nil
                    }
                    .contextMenu { ShredMarkButton(store: store, bookID: bookID, pageID: p.id) }
                    .swipeActions(edge: .leading) { Button("Duplicate") { duplicatePage(position) }.tint(Palette.accent) }
                    .swipeActions { Button("Delete", role: .destructive) { deletePage(position) }.disabled((book?.pages.count ?? 1) <= 1) }
                }
                .onMove { from, to in
                    guard !session.readOnly else { return }
                    let activeID = page?.id
                    store.edit(bookID) { $0.pages.move(fromOffsets: from, toOffset: to) }
                    if let id = activeID, let location = book?.pages.firstIndex(where: { $0.id == id }) { index = location }
                }
                Button("Add page", systemImage: "plus") { addPage(); panel = nil }
            }.toolbar { EditButton() }
        case .text:
            VStack(alignment: .leading, spacing: 12) {
                Text("Typed notes").font(.system(size: 24, design: .serif))
                TextEditor(text: Binding(get: { page?.text ?? "" }, set: { text in updatePage { $0.text = text } })).font(.system(size: 19, design: .serif)).scrollContentBackground(.hidden).accessibilityIdentifier("typed-notes")
                if let recognized = page?.recognizedText, !recognized.isEmpty {
                    Text("RECOGNIZED WRITING").font(.caption.monospaced()).foregroundStyle(.secondary)
                    ScrollView { Text(recognized).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
                    Button("Review conversion") { if let page { conversion = HandwritingDraft(pageID: page.id, inkRevision: page.inkRevision, text: recognized); copiedConversion = false; panel = .conversion } }
                }
            }.padding(24).background(Palette.paper)
        case .details:
            Form {
                TextField("Notebook name", text: $title).onChange(of: title) { _, value in
                    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { store.edit(bookID) { $0.title = name } }
                }
                if let book {
                    EditNotebookCover(store: store, book: book)
                }
                TextField("Tags, separated by commas", text: $tags).onChange(of: tags) { _, value in store.edit(bookID) { $0.tags = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
                Picker("Folder", selection: Binding<UUID?>(get: { book?.folderID }, set: { store.moveNotebook(bookID, to: $0) })) {
                    Text("No folder").tag(nil as UUID?)
                    ForEach(store.library.orderedFolders) { folder in Text(store.library.folderLabel(folder.id)).tag(Optional(folder.id)) }
                }
                NotebookPINSettings(notebookID: bookID) { unlockedNotebook = true }
                Toggle("Favorite", isOn: Binding(get: { book?.favorite ?? false }, set: { value in store.edit(bookID) { $0.favorite = value } }))
            }
        }
    }

    private func toolbarLabel(_ symbol: String, _ title: String, pen: InkTool? = nil, active: Bool = false) -> some View {
        VStack(spacing: 5) {
            if let pen { pen.nibIcon(size: 23) }
            else { Image(systemName: symbol).font(.system(size: 19)) }
            Text(title).font(.caption2).lineLimit(1)
        }
        .frame(minWidth: 46, minHeight: toolRowHeight)
        .padding(.horizontal, 2)
        .foregroundStyle(active ? Palette.paper : Palette.ink)
        .background(active ? Palette.ink : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }
    private func toolbarAction(_ symbol: String, _ title: String, accessibility: String? = nil,
                               active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolbarLabel(symbol, title, active: active) }
            .buttonStyle(.plain).accessibilityLabel(accessibility ?? title)
            .accessibilityValue(active ? "Selected" : "")
    }
    private var eraserButton: some View {
        let selected = activeToolbarTool == .eraser
        return Button { tapToolbarTool(.eraser) } label: {
            toolbarLabel(eraserMode.symbol, "Erase", active: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Eraser")
        .accessibilityValue(eraserMode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Choose an eraser mode" : "Use your last eraser")
        .accessibilityIdentifier("editor-eraser")
        .contextMenu {
            ForEach(NotebookEraserMode.allCases) { mode in
                Button { useEraser(mode); toolPalette = nil } label: {
                    Label(mode.title, systemImage: mode == eraserMode ? "checkmark" : mode.symbol)
                }
            }
        }
        .accessibilityAction(named: Text("Use standard eraser")) { useEraser(.standard); toolPalette = nil }
        .accessibilityAction(named: Text("Erase area")) { useEraser(.area); toolPalette = nil }
    }

    private func useEraser(_ mode: NotebookEraserMode) {
        eraserMode = mode
        session.areaErasing = mode == .area
        session.tool = .eraser
        session.readOnly = false
    }

    private func tapToolbarTool(_ tool: NotebookToolbarTool) {
        let active = activeToolbarTool
        toolPalette = tool.paletteAfterTap(active: active, open: toolPalette)
        guard active != tool else { return }
        switch tool {
        case .pens: resumePen()
        case .eraser: useEraser(eraserMode)
        }
    }

    private func floatingTools(size: CGSize, layout: EditorToolsLayout) -> some View {
        ZStack(alignment: .topLeading) {
            if toolPalette != nil {
                Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { toolPalette = nil }
                    .accessibilityHidden(true)
            }
            if !toolsHidden {
                editorToolbar(width: layout.palette.width)
                .offset(x: layout.palette.minX, y: layout.palette.minY)
                .disabled(session.isWriting || session.isTurning || recognizing)
            }
            Button { toolPalette = nil; toolsHidden.toggle() } label: {
                Image(systemName: toolsHidden ? "pencil.tip" : "xmark").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel(toolsHidden ? "Show tools" : "Hide tools")
            .accessibilityValue(session.inputAccessibilityValue)
            .accessibilityHint("Drag to move the tools button")
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($toolDrag) { value, drag, _ in drag = value.translation }
                .onEnded { value in
                    toolButtonX = min(1, max(0, toolButtonX + value.translation.width / layout.travel.width))
                    toolButtonY = min(1, max(0, toolButtonY + value.translation.height / layout.travel.height))
                })
            .position(x: layout.button.x, y: layout.button.y)
            .disabled(session.isWriting || session.isTurning || recognizing)
            .opacity(session.stickyShelf.isOpen || session.placingOnPage ? 0 : 1)
            .allowsHitTesting(!session.stickyShelf.isOpen && !session.placingOnPage)
            .accessibilityHidden(session.stickyShelf.isOpen || session.placingOnPage)
            if toolPalette == .pens {
                let compact = size.height < 440
                PenPalette(session: session, compact: compact, close: { toolPalette = nil }) {
                    toolPalette = nil
                    panel = .tools
                }
                .frame(width: min(size.width - 16, compact ? 490 : 306))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 7)
                .position(x: size.width / 2, y: size.height / 2)
            }
            if toolPalette == .eraser {
                VStack(spacing: 0) {
                    ForEach(NotebookEraserMode.allCases) { mode in
                        Button {
                            useEraser(mode)
                            toolPalette = nil
                        } label: {
                            HStack {
                                Label(mode.title, systemImage: mode.symbol)
                                Spacer()
                                if mode == eraserMode { Image(systemName: "checkmark") }
                            }
                            .padding(.horizontal, 14).frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(mode.title)
                        .accessibilityAddTraits(mode == eraserMode ? .isSelected : [])
                        .accessibilityIdentifier("eraser-mode-" + mode.rawValue)
                    }
                }
                .frame(width: min(228, size.width - 16))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).shadow(radius: 7)
                .position(x: size.width / 2, y: size.height / 2)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .foregroundStyle(Palette.ink)
    }

    private func editorToolbar(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    Button { tapToolbarTool(.pens) } label: {
                        toolbarLabel(rememberedPen.symbol, "Pens", pen: rememberedPen, active: activeToolbarTool == .pens)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pens").accessibilityIdentifier("editor-pens")
                    .accessibilityValue(rememberedPen.title)
                    .accessibilityAddTraits(activeToolbarTool == .pens ? .isSelected : [])
                    .accessibilityHint(activeToolbarTool == .pens ? "Choose a pen, width or color" : "Use your last pen")
                    .accessibilityAction(named: "Choose pen") { resumePen(); toolPalette = .pens }
                    if stickySlot != nil {
                        CoverPenWidthControl(preset: session.coverWidthPreset) { preset in
                            toolPalette = nil
                            resumePen()
                            session.chooseCoverWidth(preset)
                        }
                    }
                    eraserButton
                    toolbarAction("lasso", "Select", accessibility: "Select, move, cut and copy", active: session.tool == .lasso && !session.readOnly) {
                        toolPalette = nil; session.areaErasing = false; session.tool = .lasso; session.readOnly = false
                    }
                    toolbarAction("arrow.uturn.backward", "Undo") { session.undo() }
                        .disabled(!session.canUndo).opacity(session.canUndo ? 1 : 0.35)
                    toolbarAction("arrow.uturn.forward", "Redo") { session.redo() }
                        .disabled(!session.canRedo).opacity(session.canRedo ? 1 : 0.35)
                    notebookOptions
                    layerSwitcher
                }.padding(.horizontal, 8).padding(.vertical, 6)
            }
            Divider().padding(.horizontal, 10)
            HStack(spacing: 4) {
                Button {
                    if let closeToLibrary { closeToLibrary() } else { dismiss() }
                } label: { notebookShortcut("Library", "books.vertical", width: width) }
                    .accessibilityLabel("Back to notebooks").padding(.leading, 12)
                if book?.kind != .quickNote && !session.readOnly {
                    Button {
                        toolPalette = nil
                        toolsHidden = true
                        session.stickyShelf = .browsing
                    } label: {
                        notebookShortcut("Sticky notes", "note", width: width)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Sticky notes")
                    .accessibilityIdentifier("editor-sticky-shelf")
                    Button {
                        toolPalette = nil
                        panel = .voiceClips
                    } label: { notebookShortcut("Voice note", "waveform", width: width) }
                    .accessibilityLabel("Voice note")
                    .accessibilityIdentifier("editor-voice-note")
                }
                Spacer(minLength: 2)
                Button { turn(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous page").disabled(index == 0)
                Button { panel = .pages } label: {
                    Text("\(index + 1) / \(book?.pages.count ?? 1)").font(.caption.monospacedDigit()).frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("Page overview").accessibilityValue("Page \(index + 1) of \(book?.pages.count ?? 1)")
                Button { turn(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next page").padding(.trailing, 4)
            }.buttonStyle(.plain)
        }
        .frame(width: width, height: toolRowHeight + 60)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.ink.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
    }
    @ViewBuilder private func notebookShortcut(_ name: String, _ symbol: String, width: CGFloat) -> some View {
        if width < 420 {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                Text(name).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
            }.frame(minHeight: 44)
        } else {
            Label(name, systemImage: symbol).font(.caption).fixedSize().frame(minHeight: 44)
        }
    }
    private var layerSwitcher: some View {
        Button {
            toolPalette = nil
            layerStackOpen = true
        } label: { toolbarLabel("square.3.layers.3d", "Layers", active: layerStackOpen) }
        .buttonStyle(.plain)
        .accessibilityLabel("Layers")
        .accessibilityValue(page.flatMap { session.selectedLayer(in: $0)?.name } ?? "")
        .accessibilityIdentifier("editor-layers")
        .popover(isPresented: $layerStackOpen) {
            if let page {
                NotebookLayerStack(page: page, bookID: bookID, assets: store.assets,
                                   warm: store.library.preferences.warmPaper,
                                   selectedID: session.selectedLayer(in: page)?.id, readOnly: session.readOnly,
                                   select: { session.select($0); layerStackOpen = false },
                                   toggleVisibility: { layer in updateLayer(layer.id) { $0.visible.toggle() } },
                                   add: addInkLayer,
                                   manage: { nextLayerPanel = .layers; layerStackOpen = false },
                                   choosePaper: { nextLayerPanel = .paper; layerStackOpen = false })
                    .presentationCompactAdaptation(.popover)
                    .onDisappear {
                        if let nextLayerPanel {
                            self.nextLayerPanel = nil
                            panel = nextLayerPanel
                        }
                    }
            }
        }
    }

    private func addInkLayer() {
        guard !session.readOnly, let page, page.layers.count < 100 else { return }
        let names = Set(page.layers.map(\.name))
        var number = page.layers.count + 1
        while names.contains("Ink \(number)") { number += 1 }
        let layer = InkLayer(name: "Ink \(number)")
        updatePage { $0.layers.append(layer) }
        session.select(layer)
    }

    private var notebookOptions: some View {
        Menu {
            Section("Page") {
                Menu("Shredder", systemImage: "scissors") {
                    if let page { ShredMarkButton(store: store, bookID: bookID, pageID: page.id) }
                    ShredMarkButton(store: store, bookID: bookID)
                    Button("Open shredder", systemImage: "scissors") { showShredder = true }
                        .accessibilityIdentifier("editor-open-shredder")
                }
                .accessibilityIdentifier("editor-shredder-menu")
                if book?.kind != .quickNote {
                    Button("Import file", systemImage: "paperclip") {
                        attachmentPageID = page?.id
                        attachmentPicker = .files
                    }.disabled(session.readOnly || attachmentRequest != nil)
                    Button("Insert voice note as text", systemImage: "waveform") { panel = .transcript }
                        .disabled(session.readOnly)
                    Button("Page links", systemImage: "link") { panel = .pageLinks }
                        .accessibilityIdentifier("editor-page-links").disabled(session.readOnly)
                }
                Button("Edit typed notes", systemImage: "textformat") { panel = .text }.disabled(session.readOnly)
                Button("Layers", systemImage: "square.3.layers.3d") { panel = .layers }
                Button("Paper templates", systemImage: "doc.text") { panel = .paper }.disabled(session.readOnly)
                Button("Convert page to text", systemImage: "text.viewfinder") { recognize() }.disabled(recognizing)
                Button(page?.bookmarked == true ? "Remove bookmark" : "Bookmark page", systemImage: "bookmark") {
                    if let p = page { store.editPage(bookID, p.id) { $0.bookmarked.toggle() } }
                }.accessibilityLabel("Bookmark page")
                Button("Add page", systemImage: "plus") { addPage() }.disabled(session.readOnly)
            }
            Section("Notebook") {
                Button("Rain", systemImage: "cloud.rain") { panel = .rain }
                    .accessibilityIdentifier("notebook-rain-settings")
                Button("Page overview", systemImage: "square.grid.2x2") { panel = .pages }
                if stickySlot == nil {
                    Button(spreadNavigation.isSpread ? "Show one page" : "Show two pages", systemImage: "book.pages") {
                        requestSpread(!spreadNavigation.isSpread)
                    }
                }
                Button(session.readOnly ? "Return to writing" : "Read and turn pages", systemImage: session.readOnly ? "pencil" : "book") { session.readOnly.toggle() }
                Button("Notebook details", systemImage: "book.closed") { title = book?.title ?? ""; tags = book?.tags.joined(separator: ", ") ?? ""; panel = .details }
                if let name = book?.sourceArchive {
                    if name.hasSuffix(".stillremarkable") {
                        Button("Preserved reMarkable files", systemImage: "archivebox") {
                            do { remarkableSource = try RemarkableImportRequest.read(store.assets.appendingPathComponent(name)) }
                            catch { store.error = error.localizedDescription }
                        }
                    } else {
                        Button("Export original \(URL(fileURLWithPath: name).pathExtension.uppercased())", systemImage: "book.closed") { share = SharedFile(url: store.assets.appendingPathComponent(name)) }
                    }
                }
                Button("Find in this notebook", systemImage: "magnifyingglass") { panel = .search }
                Button("Bookmarked pages", systemImage: "bookmark") { panel = .bookmarks }
                Button("Table of contents", systemImage: "list.bullet.indent") { panel = .contents }.disabled(book?.outline?.isEmpty ?? true)
                if book?.kind == .quickNote {
                    Button("Place in notebook", systemImage: "square.on.square") { panel = .placeQuickNote }.disabled(session.readOnly)
                } else {
                    Button("Quick notes on this page", systemImage: "note.text") { panel = .quickNotes }.disabled(session.readOnly)
                }
            }
            Section("Background and export") {
                Button("Image background", systemImage: "photo.on.rectangle") { imageTarget = page?.id; importingImage = true }
                    .disabled(session.readOnly).accessibilityIdentifier("set-image-background")
                if let page, book?.hasRemovableBackground(on: page) == true {
                    Button("Remove background", systemImage: "photo.badge.minus") {
                        store.removeImageBackground(bookID: bookID, pageID: page.id)
                    }.disabled(session.readOnly).accessibilityIdentifier("remove-image-background")
                }
                Button("Export notebook PDF", systemImage: "square.and.arrow.up") { export() }.disabled(exporting)
                Button("Export page PNG", systemImage: "photo") { exportImage() }.disabled(exporting)
                Button("Export page SVG", systemImage: "scribble.variable") {
                    guard let page else { return }
                    prepareExport { assets, warm in try SVGExport.write(page: page, assets: assets, warm: warm) }
                }.disabled(exporting)

            }
        } label: { toolbarLabel("ellipsis", "More") }
        .accessibilityLabel("Notebook options").accessibilityIdentifier("editor-more")
    }
    private func panelTitle(_ panel: Panel) -> String {
        switch panel {
        case .rain: return "Rain"
        case .tools: return "Pen settings"
        case .paper: return "Paper templates"
        case .layers: return "Layers"
        case .pages: return "Pages"
        case .text: return "Typed notes"
        case .details: return "Notebook details"
        case .contents: return "Contents"
        case .search: return "Search notebook"
        case .bookmarks: return "Bookmarks"
        case .conversion: return "Convert handwriting"
        case .quickNotes: return "Quick notes on this page"
        case .placeQuickNote: return "Place quick note"
        case .pageLinks: return "Page links"
        case .voiceClips: return "Voice note"
        case .transcript: return "Insert voice note as text"
        }
    }
    private func prepareAttachment(_ url: URL, on pageID: UUID, title: String? = nil, voice: Bool = false) {
        guard page?.id == pageID, !session.readOnly else { return }
        let request = UUID()
        attachmentRequest = request
        toolsHidden = true
        toolPalette = nil
        Task {
            defer { if attachmentRequest == request { attachmentRequest = nil } }
            do {
                let draft = try await Task.detached(priority: .userInitiated) {
                    let source = voice ? try await DeckMix.snapshot(url) : url
                    defer { if source != url { try? FileManager.default.removeItem(at: source) } }
                    return try PendingPageAttachment.prepare(from: source, for: pageID, title: title)
                }.value
                guard attachmentRequest == request, page?.id == pageID, !session.readOnly else { return }
                session.pendingAttachment = draft
            } catch { if attachmentRequest == request { store.error = error.localizedDescription } }
        }
    }

    private func openPage(_ pageID: UUID) { if let target = book?.pages.firstIndex(where: { $0.id == pageID }) { index = target } }
    private func divisionFrames(_ proxy: GeometryProxy) -> [CGRect] {
        if #available(iOS 27.1, *) {
            return proxy.reservedRegions(kind: .division, options: .includeInactive, layoutDirectionBehavior: .fixed).map(\.frame)
        }
        return []
    }
    private func requestSpread(_ value: Bool) {
        guard book?.kind != .quickNote else { return }
        guard value != spreadNavigation.isSpread else { pendingSpread = nil; return }
        pendingSpread = value; applyPendingSpread()
    }
    private func applyPendingSpread() {
        guard let value = pendingSpread, !navigationBusy, automaticCaptureAllowed else { return }
        store.flushNavigationEdits()
        spreadNavigation.setSpread(value, current: page?.id, pages: pageIDs)
        pendingSpread = nil
    }
    private var navigationBusy: Bool {
        session.isWriting || session.isTurning || recognizing || showShredder || panel != nil || share != nil
            || remarkableSource != nil || importingImage || openedDestination != nil
            || placedNoteTarget != nil || captureDestination != nil || session.stickyShelf.isOpen || session.placingOnPage
    }
    private func applyCaptureTransition() {
        guard stickySlot == nil, automaticCaptureAllowed, !navigationBusy, captureFlow.pending == .capture else { return }
        do {
            let id = try store.resumeClosedCapture()
            guard let note = store.notebook(id), !note.pages.isEmpty else { return }
            let pageID = note.pages[min(max(0, note.lastPage), note.pages.count-1)].id
            captureFlow.finish(); captureDestination = NotebookDestination(id: id, pageID: pageID)
        } catch { captureFlow.finish(); store.error = error.localizedDescription }
    }
    private func addSpreadPartner() {
        guard !session.readOnly, !session.isWriting, !session.isTurning, let book,
              let anchor = book.pages.firstIndex(where: { $0.id == spreadNavigation.anchor }), anchor == book.pages.count - 1 else { return }
        guard store.insertDevicePage(bookID: bookID, after: book.pages[anchor].id) != nil else { return }
        index = anchor + 1
    }
    private func updatePage(_ change: (inout NotePage) -> Void) {
        guard !session.readOnly, let current = page else { return }
        var changedInk = false
        store.editPage(bookID, current.id) { page in
            let before = page.layers, originalInk = page.referenceArtwork?.ink
            let originalInkVisible = page.referenceArtwork?.showsInk
            change(&page)
            if before != page.layers || originalInk != page.referenceArtwork?.ink || originalInkVisible != page.referenceArtwork?.showsInk {
                changedInk = true; page.inkRevision += 1; page.recognizedText = ""
            }
        }
        if changedInk { store.scheduleRecognition(bookID: bookID, pageID: current.id) }
    }
    private func updateLayer(_ id: UUID, _ change: (inout InkLayer) -> Void) { updatePage { p in if let i = p.layers.firstIndex(where: { $0.id == id }) { change(&p.layers[i]) } } }
    private func turn(_ direction: Int) {
        guard !session.isWriting, !session.isTurning, Date().timeIntervalSince(lastTurn) > 0.65 else { return }
        lastTurn = Date()
        if spreadNavigation.isSpread {
            if let destination = spreadNavigation.destination(direction, pages: pageIDs) { openPage(destination) }
            return
        }
        if direction > 0 && index == (book?.pages.count ?? 1) - 1 { addPage() }
        else { index = min(max(0, index + direction), max(0, (book?.pages.count ?? 1) - 1)) }
        if store.library.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
    }
    private func addPage() {
        guard !session.readOnly, let page,
              store.insertDevicePage(bookID: bookID, after: page.id) != nil else { return }
        index += 1
    }
    private func duplicatePage(_ position: Int) {
        guard !session.readOnly, var p = book?.pages[position] else { return }
        let oldID = p.id
        p.id = UUID(); p.layers = p.layers.map { var l = $0; l.id = UUID(); return l }
        p.renewQuickNoteIdentities()
        p.renewPageLinkIDs()
        p.remapPageLinks([bookID: NotebookCopyIDs(notebookID: bookID, pages: [oldID: p.id])])
        p.links = p.links?.map { old in var link = old; link.id = UUID(); if link.targetPageID == oldID { link.targetPageID = p.id }; return link }
        store.edit(bookID) { $0.pages.insert(p, at: position + 1) }; if position < index { index += 1 }
    }
    private func deletePage(_ position: Int) {
        guard !session.readOnly, (book?.pages.count ?? 0) > 1 else { return }
        store.edit(bookID) { $0.lastPage = index; $0.removePage(at: position) }
        index = book?.lastPage ?? 0
        session.layerID = nil; session.activePageID = page?.id
    }
    private func recognize(_ selection: SelectionRecognitionRequest? = nil) {
        guard !recognizing, let target = selection.flatMap({ request in book?.pages.first { $0.id == request.pageID } }) ?? page else { return }
        if let selection, target.id != selection.pageID { return }
        let revision = target.inkRevision
        let source = selection?.recognitionPage ?? target
        let scope = selection.map { RecognitionScope.area($0.polygon) } ?? .visiblePage
        let requestID = UUID(); recognitionID = requestID; recognizing = true
        recognitionTask = Task {
            defer { if recognitionID == requestID { recognizing = false; recognitionID = nil; recognitionTask = nil } }
            do {
                let text = try await store.handwritingRecognition.text(page: source, assets: store.assets, scope: scope)
                guard !Task.isCancelled, recognitionID == requestID else { return }
                guard store.notebook(bookID)?.pages.first(where: { $0.id == target.id })?.inkRevision == revision else { throw HandwritingConversionError.changedInk }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { store.error = "No readable text was found."; return }
                conversion = HandwritingDraft(pageID: target.id, inkRevision: revision, text: text, selection: selection); copiedConversion = false
                panel = .conversion
            } catch { if !Task.isCancelled && recognitionID == requestID { store.error = error.localizedDescription } }
        }
    }
    private func cancelRecognition() { recognitionTask?.cancel(); recognitionTask = nil; recognitionID = nil; recognizing = false }
    private func replaceHandwriting() {
        guard !session.readOnly, let draft = conversion, let selection = draft.selection,
              let original = selection.original else { return }
        do {
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HandwritingConversionError.emptyText }
            let replacement = try selection.replacement(text: text)
            guard session.commitInk(pageID: selection.source.id, before: original, after: replacement, save: {
                [weak store, bookID] old, new in
                store?.commitSelection(bookID: bookID, pageID: selection.pageID, placementID: selection.placementID,
                                       original: old, replacement: new) ?? false
            }) else { throw HandwritingConversionError.changedInk }
            panel = nil
            conversion = nil
        } catch { store.error = error.localizedDescription }
    }
    private func keepConversion(_ destination: HandwritingDestination) {
        guard !session.readOnly, let conversion, var candidate = book else { return }
        do {
            let target = try candidate.convertHandwriting(conversion, destination: destination)
            store.edit(bookID) { $0 = candidate }
            openPage(target); panel = nil; self.conversion = nil
        } catch { store.error = error.localizedDescription }
    }
    private func export() {
        guard let b = book else { return }
        prepareExport { assets, warm in try PageRenderer.pdf(book: b, assets: assets, warm: warm) }
    }
    private func exportImage() {
        guard let p = page else { return }
        prepareExport { assets, warm in
            try PageRenderer.validateAssets(page: p, assets: assets)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Still-page-\(UUID().uuidString).png")
            guard let data = PageRenderer.image(page: p, assets: assets, warm: warm).pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url)
            return url
        }
    }

    private func prepareExport(_ write: @escaping @Sendable (URL, Bool) throws -> URL) {
        guard !exporting else { return }
        let assets = store.assets, warm = store.library.preferences.warmPaper
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try write(assets, warm) }.value
                share = SharedFile(url: url)
            } catch { store.error = error.localizedDescription }
        }
    }
}
