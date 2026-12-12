import SwiftUI
import UniformTypeIdentifiers

struct SharedFile: Identifiable { var id = UUID(); var url: URL }

private enum NotebookSort: String, CaseIterable, Identifiable {
    case modified = "Last modified"
    case opened = "Last opened"
    case created = "Date created"
    case ascending = "Alphabetical (A–Z)"
    case descending = "Alphabetical (Z–A)"
    case size = "File size"
    case pages = "Page count"
    var id: Self { self }
}

private enum LibraryLayout: String, CaseIterable, Identifiable {
    case large = "Large grid"
    case medium = "Medium grid"
    case small = "Small grid"
    case list = "List"
    var id: Self { self }

    var icon: String {
        switch self {
        case .large: return "square.grid.2x2"
        case .medium: return "square.grid.3x3"
        case .small: return "circle.grid.3x3"
        case .list: return "list.bullet"
        }
    }

    var columns: [GridItem] {
        switch self {
        case .large: return [GridItem(.adaptive(minimum: 158, maximum: 250), spacing: 16)]
        case .medium: return [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 12)]
        case .small: return [GridItem(.adaptive(minimum: 72, maximum: 110), spacing: 10)]
        case .list: return [GridItem(.flexible())]
        }
    }
}

struct LibraryView: View {
    @ObservedObject var store: NotebookStore
    @Environment(\.automaticCaptureAllowed) private var automaticCaptureAllowed
    @State private var captureFlow = ClosedCaptureFlow(returnsWhenOpened: false)
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var section = LibraryCollection.folders(nil)
    @AppStorage("still.librarySort") private var sort = NotebookSort.modified
    @AppStorage("still.libraryLayout") private var layout = LibraryLayout.large
    @State private var showsLibraryOptions = false
    @State private var showCreate = false
    @State private var showSettings = false
    @State private var showBooks = false
    @State private var showShredder = false
    @State private var showVoice = false
    @Binding var pendingBackups: [URL]
    @State private var backupToConfirm: URL?
    @Binding var pendingBookFiles: [URL]
    @State private var importKind: NotebookImportKind?
    @State private var restoringBackup = false
    @State private var restoredNotebooks: Int?
    @State private var folderName = ""
    @State private var addingFolder = false
    @State private var renamingFolder: UUID?
    @State private var renamedFolder = ""
    @State private var opened: UUID?
    @State private var openedPageID: UUID?
    private enum StickyEntry { case library, fold }
    @State private var stickyEntry: StickyEntry?
    let didChooseStickyNotes: () -> Void
    @State private var openedForReading = false
    @State private var share: SharedFile?
    @State private var exporting = false
    @State private var epubRequest: EPUBImportRequest?
    @State private var remarkableRequest: RemarkableImportRequest?
    @State private var originalLayerRecovery: Notebook?
    @State private var choosingRecoveryFiles = false
    @State private var showingRecoveryFiles = false
    @State private var recoveryFiles: [URL] = []
    @Environment(\.scenePhase) private var scenePhase

    init(store: NotebookStore, pendingBookFiles: Binding<[URL]>, pendingBackups: Binding<[URL]>, initialPosture: NotebookFoldIntent.Status? = nil, didChooseStickyNotes: @escaping () -> Void = {}) {
        self.didChooseStickyNotes = didChooseStickyNotes
        self.store = store
        _pendingBookFiles = pendingBookFiles
        _pendingBackups = pendingBackups
        var flow = ClosedCaptureFlow(returnsWhenOpened: false)
        if let initialPosture { flow.receive(initialPosture); flow.finish() }
        _captureFlow = State(initialValue: flow)
    }
    private let thumbnailRenderer = LibraryCoverThumbnailRenderer.shared
    @State private var fileSizes: [UUID: Int] = [:]


    @State private var searchResult: NotebookSearch.LibraryResult?
    @State private var coveredBooks: [Notebook]?
    @State private var coveredHits: NotebookSearch.Results?
    @State private var coveredLocks: Set<UUID>?
    @State private var verifiedLocks: Set<UUID>?
    @State private var lockRefresh = 0

    private func sortedBooks(_ books: [Notebook]) -> [Notebook] {
        books.sorted { first, second in
            switch sort {
            case .modified where first.modifiedAt != second.modifiedAt: return first.modifiedAt > second.modifiedAt
            case .opened where first.lastOpenedAt != second.lastOpenedAt:
                return (first.lastOpenedAt ?? .distantPast) > (second.lastOpenedAt ?? .distantPast)
            case .created where first.createdAt != second.createdAt: return first.createdAt > second.createdAt
            case .size where fileSizes[first.id] != fileSizes[second.id]:
                return fileSizes[first.id, default: 0] > fileSizes[second.id, default: 0]
            case .pages where first.pages.count != second.pages.count: return first.pages.count > second.pages.count
            default: break
            }
            let order = first.title.localizedStandardCompare(second.title)
            if order == .orderedSame { return first.id.uuidString < second.id.uuidString }
            return sort == .descending ? order == .orderedDescending : order == .orderedAscending
        }
    }

    private var captureBusy: Bool {
        opened != nil || showCreate || showSettings || showBooks || showShredder || importKind != nil || restoringBackup || backupToConfirm != nil || restoredNotebooks != nil
            || share != nil || exporting || epubRequest != nil || remarkableRequest != nil || originalLayerRecovery != nil
            || addingFolder || renamingFolder != nil
            || choosingRecoveryFiles || showingRecoveryFiles || showVoice
    }
    private func openAutomaticCapture() {
        guard automaticCaptureAllowed, !captureBusy, pendingBookFiles.isEmpty, pendingBackups.isEmpty, captureFlow.pending == .capture else { return }
        openStickyNotes(.fold)
    }
    private func openStickyNotes(_ entry: StickyEntry, selecting noteID: UUID? = nil) {
        guard !captureBusy, !store.isLoading else { return }
        do {
            let id = try store.resumeClosedCapture(selecting: noteID)
            if entry == .library { didChooseStickyNotes() }
            captureFlow.finish()
            stickyEntry = entry
            openedPageID = nil
            openedForReading = false
            opened = id
        } catch { captureFlow.finish(); store.error = error.localizedDescription }
    }
    private func openLibraryItem(_ book: Notebook, pageID: UUID? = nil) {
        guard book.deletedAt == nil else { return }
        if book.kind == .quickNote, book.pages.count == 1, !NotebookPIN.isLocked(book.id) {
            openStickyNotes(.library, selecting: book.id)
        } else {
            openedPageID = pageID
            openedForReading = pageID != nil
            opened = book.id
        }
    }

    private func restoreBackup(_ url: URL) {
        restoringBackup = true
        Task {
            defer { restoringBackup = false }
            do { restoredNotebooks = try await store.restoreNotebookBackup(from: url) }
            catch { store.error = error.localizedDescription }
        }
    }

    private var canShowPendingBooks: Bool {
        automaticCaptureAllowed && !captureBusy && !pendingBookFiles.isEmpty && store.error == nil
    }
    private var currentFolderID: UUID? { if case .folders(let id) = section { return id }; return nil }
    private var browsingFolders: Bool { if case .folders = section { return true }; return false }
    private func notebookCountCaption(_ count: Int) -> String {
        let title = browsingFolders && search.isEmpty
            ? (currentFolderID == nil ? "Unfiled" : "In this folder")
            : section.title(in: store.library)
        return "\(title) · \(count)"
    }
    private var childFolders: [NotebookFolder] { browsingFolders ? store.library.childFolders(of: currentFolderID) : [] }
    private var collections: [LibraryCollection] {
        [.all, .favorites, .quickNotes, .folders(nil)] + Array(Set(store.library.notebooks.flatMap(\.tags))).sorted().map { .tag($0) } + [.trash]
    }
    var body: some View {
        let locked = verifiedLocks
        let candidates = coveredBooks == nil ? store.library.notebooks.filter {
            section.includes($0, in: store.library, searching: !search.isEmpty)
        } : []
        let input = search.isEmpty || coveredBooks != nil ? nil :
            NotebookSearch.LibraryInput(query: search, books: candidates, locked: locked)
        let matches = searchResult?.input == input ? searchResult : nil
        let books = coveredBooks ?? sortedBooks(search.isEmpty ? candidates : candidates.filter { matches?.matchingIDs.contains($0.id) == true })
        let found = scenePhase == .active ? ((coveredLocks == locked ? coveredHits : nil) ?? matches?.pages ?? .empty) : .empty
        let sizeInputs = sort == .size && opened == nil ? store.library.notebooks : []
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    libraryHeader
                    HStack {
                        Image(systemName: "magnifyingglass")
                        TextField("Search notebooks and pages", text: $search)
                            .textInputAutocapitalization(.never)
                            .focused($searchFocused)
                            .submitLabel(.search)
                            .onSubmit { searchFocused = false }
                            .accessibilityIdentifier("library-search")
                    }.padding(14).background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(Palette.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(collections) { collection in
                                let selected = section == collection || (collection == .folders(nil) && browsingFolders)
                                Button { section = collection } label: { Text(collection.title(in: store.library)).font(.system(size: 12, weight: selected ? .semibold : .regular)).padding(.horizontal, 16).padding(.vertical, 10).background(selected ? Palette.ink : .clear, in: Capsule()).foregroundStyle(selected ? .white : Palette.muted) }
                                    .accessibilityIdentifier("collection-" + collection.id)
                            }
                        }
                    }.accessibilityIdentifier("library-collections")
                    if section == .all && search.isEmpty && store.library.notebooks.contains(where: { $0.kind == .quickNote && $0.deletedAt == nil }) {
                        Button { section = .quickNotes } label: {
                            Label("Sticky Notes", systemImage: "folder").frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }.buttonStyle(.plain).background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("Open Sticky Notes folder")
                    }
                    if browsingFolders { folderNavigation }
                    HStack {
                        Text(notebookCountCaption(books.count)).font(.caption).foregroundStyle(Palette.muted)
                            .opacity(store.isLoading ? 0 : 1)
                        Spacer()
                        Button { showsLibraryOptions = true } label: {
                            Label("Sort by", systemImage: "arrow.up.arrow.down")
                                .font(.caption).frame(minHeight: 44)
                        }
                        .popover(isPresented: $showsLibraryOptions, arrowEdge: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Sort by").font(.headline).padding(.bottom, 4)
                                ForEach(NotebookSort.allCases) { option in
                                    Button { sort = option; showsLibraryOptions = false } label: {
                                        HStack {
                                            Text(option.rawValue)
                                            Spacer()
                                            if sort == option { Image(systemName: "checkmark") }
                                        }.frame(minHeight: 36).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    .accessibilityAddTraits(sort == option ? .isSelected : [])
                                }
                                Divider().padding(.vertical, 4)
                                Text(layout.rawValue).font(.caption).foregroundStyle(Palette.muted)
                                HStack {
                                    ForEach(LibraryLayout.allCases) { option in
                                        Button { layout = option; showsLibraryOptions = false } label: {
                                            Image(systemName: option.icon).frame(width: 42, height: 42)
                                                .background(layout == option ? Palette.accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                        }.buttonStyle(.plain).accessibilityLabel(option.rawValue)
                                        .accessibilityAddTraits(layout == option ? .isSelected : [])
                                    }
                                }
                            }.padding(16).frame(width: 230)
                                .presentationCompactAdaptation(.popover)
                        }
                    }
                    if !store.isLoading && books.isEmpty && childFolders.isEmpty {
                        if search.isEmpty {
                            ContentUnavailableView("No notebooks", systemImage: "book.closed")
                        } else {
                            ContentUnavailableView("No results", systemImage: "magnifyingglass",
                                                   description: Text("Try a notebook title, tag, or page text."))
                        }
                    }
                    if !found.hits.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Matching pages · \(found.total)").font(.caption).foregroundStyle(Palette.muted)
                            ForEach(found.hits) { hit in
                                Button {
                                    if let book = store.notebook(hit.bookID) { openLibraryItem(book, pageID: hit.pageID) }
                                } label: { SearchHitRow(hit: hit).padding(.horizontal, 16).background(.white.opacity(0.4), in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain).accessibilityLabel("Open page \(hit.pageIndex + 1) in \(hit.title)")
                            }
                            if found.total > found.hits.count { Text("Showing the first 20 pages. Narrow your search to find more.").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    LazyVGrid(columns: layout.columns, spacing: 24) {
                        ForEach(books) { book in
                            libraryItem(book, locked: locked?.contains(book.id)).contextMenu {
                                if book.deletedAt != nil {
                                    Button("Restore", systemImage: "arrow.uturn.backward") { store.edit(book.id) { $0.deletedAt = nil } }
                                } else {
                                    Button(book.favorite ? "Remove favorite" : "Favorite", systemImage: "star") { store.edit(book.id) { $0.favorite.toggle() } }
                                    if locked?.contains(book.id) == false {
                                        Button("Duplicate", systemImage: "doc.on.doc") { if !NotebookPIN.isLocked(book.id) { store.duplicate(book.id) } }
                                    }
                                    Menu("Move to folder") {
                                        Button("No folder") { store.moveNotebook(book.id, to: nil) }
                                        ForEach(store.library.orderedFolders) { folder in Button(store.library.folderLabel(folder.id)) { store.moveNotebook(book.id, to: folder.id) } }
                                    }
                                    if locked?.contains(book.id) == false {
                                        Button("Export PDF", systemImage: "square.and.arrow.up") { if !NotebookPIN.isLocked(book.id) { export(book) } }
                                            .disabled(exporting)
                                        ShredMarkButton(store: store, bookID: book.id)
                                    }
                                    Button("Move to trash", systemImage: "trash", role: .destructive) { store.edit(book.id) { $0.deletedAt = Date() } }
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if book.hasOriginalLayersToRecover {
                                    Button { originalLayerRecovery = book } label: {
                                        Image(systemName: "square.3.layers.3d")
                                            .font(.system(size: 15, weight: .medium))
                                            .frame(width: 32, height: 32)
                                            .background(.regularMaterial, in: Circle())
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Recover original layers for \(book.title)")
                                    .accessibilityIdentifier("remarkable-upgrade-open-\(book.id)")
                                }
                            }
                        }
                    }
                }.padding(24).frame(maxWidth: 1000).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.desk)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 4) {
                    Menu {
                        Button("Import notebook or document", systemImage: "square.and.arrow.down") { importKind = .document }
                        Button("Restore notebook backup", systemImage: "externaldrive.badge.plus") { importKind = .backup }
                        if store.library.notebooks.contains(where: \.hasOriginalLayersToRecover) {
                            Button("Recover original layers", systemImage: "square.3.layers.3d") {
                                choosingRecoveryFiles = true
                            }
                        }
                        Button("New folder", systemImage: "folder.badge.plus") { addingFolder = true }
                        Button("Sticky notes", systemImage: "note.text") { openStickyNotes(.library) }
                    } label: { Image(systemName: "plus").frame(width: 48, height: 48).background(.white, in: Circle()) }.accessibilityLabel("Import and quick actions")
                    Spacer()
                    Button { openStickyNotes(.library) } label: { VStack(spacing: 3) { Image(systemName: "note.text"); Text("Sticky notes").font(.caption2) }.frame(minWidth: 48, minHeight: 48) }.accessibilityLabel("Open sticky pad").accessibilityIdentifier("library-sticky-pad")
                    Spacer()
                    Button { showVoice = true } label: {
                        VStack(spacing: 3) { Image(systemName: "mic"); Text("Voice note").font(.caption2) }
                            .frame(minWidth: 48, minHeight: 48)
                    }.accessibilityIdentifier("library-voice-note")
                    Spacer()
                    Button { showCreate = true } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("New notebook", systemImage: "plus").fixedSize()
                            Label("New", systemImage: "plus").fixedSize()
                            Image(systemName: "plus")
                        }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 16).padding(.vertical, 16)
                            .background(Palette.ink, in: Capsule()).foregroundStyle(.white)
                    }.accessibilityLabel("New notebook")
                }.lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal, 14).padding(.vertical, 12).background(Palette.desk.opacity(0.95))
            }
            .toolbar(.hidden, for: .navigationBar)
            .disabled(restoringBackup)
            .overlay {
                if restoringBackup {
                    ProgressView("Restoring notebooks…").padding(16).background(.regularMaterial, in: Capsule())
                } else if exporting {
                    ProgressView("Preparing PDF…").padding(16)
                        .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                }
            }
            .onChange(of: opened) { _, value in
                if value != nil {
                    searchFocused = false
                    coveredBooks = books
                    coveredHits = found
                    coveredLocks = locked
                } else {
                    coveredBooks = nil
                    coveredHits = nil
                    coveredLocks = nil
                    // A PIN may have changed while the notebook was open.
                    verifiedLocks = NotebookPIN.lockedNotebookIDs()
                    if verifiedLocks == nil { lockRefresh += 1 }
                }
            }
            .sheet(isPresented: $showCreate) { CreateNotebookView(store: store) { id in
                if browsingFolders { store.moveNotebook(id, to: currentFolderID) }
                opened = id
            } }
            .sheet(isPresented: $showSettings) { SettingsView(store: store) }
            .fullScreenCover(isPresented: $showBooks) { BookshelfView(pendingFiles: $pendingBookFiles) }
            .fullScreenCover(isPresented: $showShredder) { ShredderScreen(store: store) }
            .fullScreenCover(isPresented: $showVoice) {
                VoiceNotes(initiallyClosed: captureFlow.lastStatus == .closed, haptics: store.library.preferences.haptics)
            }
            .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
            .sheet(item: $originalLayerRecovery) { book in
                NotebookLayerRecoverySheet(store: store, book: book)
            }
            .sheet(isPresented: $showingRecoveryFiles, onDismiss: { recoveryFiles = [] }) {
                RemarkableLayerFilesView(store: store, files: recoveryFiles)
            }
            .sheet(item: $remarkableRequest) { request in
                RemarkableImportView(store: store, request: request) { id in
                    remarkableRequest = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { opened = id }
                }
            }
            .sheet(item: $epubRequest) { request in
                EPUBImportView(store: store, url: request.url) { result in
                    epubRequest = nil
                    switch result {
                    case .success(let id): DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { opened = id }
                    case .failure(let error): if !(error is CancellationError) { store.error = error.localizedDescription }
                    }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { opened != nil }, set: { if !$0 { closeLibraryDestination() } })) {
                if let id = opened {
                    if stickyEntry != nil {
                        ClosedStickyStack(store: store, returnsOnUnfold: false, closeToLibrary: closeLibraryDestination,
                                         initialPosture: captureFlow.lastStatus)
                    } else {
                        LinkedNotebookView(store: store, bookID: id, pageID: openedPageID, reading: openedForReading)
                    }
                }
            }
            .alert("New folder", isPresented: $addingFolder) {
                TextField("Folder name", text: $folderName).accessibilityIdentifier("library-folder-name")
                Button("Create") { if let id = store.addFolder(folderName, parentID: currentFolderID) { section = .folders(id) }; folderName = "" }
                Button("Cancel", role: .cancel) { folderName = "" }
            }
            .alert("Rename folder", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
                TextField("Folder name", text: $renamedFolder)
                Button("Save") { if let id = renamingFolder { do { try store.renameFolder(id, to: renamedFolder) } catch { store.error = error.localizedDescription } }; renamingFolder = nil }
                Button("Cancel", role: .cancel) { renamingFolder = nil }
            }
            .modifier(NotebookImportSheet(kind: $importKind) { kind, urls in
                guard let url = urls.first else { return }
                do {
                    let isBackup = ["stillbackup", "json"].contains(url.pathExtension.lowercased())
                    if kind == .backup && !isBackup {
                        store.error = "Choose a Still notebook backup (.stillbackup)."
                        return
                    }
                    if isBackup {
                        restoreBackup(url)
                        return
                    }
                    let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                    switch url.pathExtension.lowercased() {
                    case "pdf": opened = try store.importPDF(url)
                    case "epub": epubRequest = EPUBImportRequest(url: url)
                    case "stillremarkable": remarkableRequest = try RemarkableImportRequest.read(url)
                    case "rmdoc": throw RemarkableImportError.packageNeeded
                    default: try store.restore(url)
                    }
                } catch { store.error = error.localizedDescription }
            })
            .alert("Notebook restore", isPresented: Binding(get: { restoredNotebooks != nil }, set: { if !$0 { restoredNotebooks = nil } })) {
                Button("Done") { restoredNotebooks = nil }
            } message: { Text("Notebooks added: \(restoredNotebooks ?? 0)") }
        }
        .task(id: sizeInputs) {
            guard !sizeInputs.isEmpty else { return }
            let sizes = await LibraryFileSizes.measure(sizeInputs, assets: store.assets)
            if !Task.isCancelled { fileSizes = sizes }
        }
        .task(id: input, priority: .userInitiated) {
            guard let input else { return }
            do {
                try await Task.sleep(for: .milliseconds(100))
                let worker = Task.detached(priority: .userInitiated) { NotebookSearch.scan(input) }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if !Task.isCancelled { searchResult = result }
            } catch is CancellationError { }
            catch { }
        }
        .task(id: scenePhase == .active ? lockRefresh : nil) {
            guard scenePhase == .active else { return }
            if let ids = NotebookPIN.lockedNotebookIDs() {
                verifiedLocks = ids
            } else if verifiedLocks == nil {
                // Protected data can become available shortly after launch.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    if let ids = NotebookPIN.lockedNotebookIDs() {
                        verifiedLocks = ids
                        break
                    }
                }
            }
        }
        .fileImporter(isPresented: $choosingRecoveryFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do {
                let files = try result.get()
                guard !files.isEmpty else { return }
                var seen = Set<URL>()
                recoveryFiles = files.filter { seen.insert($0).inserted }
                showingRecoveryFiles = true
            } catch { store.error = error.localizedDescription }
        }
        .modifier(NotebookHingeObserver { status, _ in
            captureFlow.receive(status)
            if opened != nil { captureFlow.finish() }
            else { openAutomaticCapture() }
        })
        .onChange(of: captureBusy) { _, _ in
            if opened != nil { captureFlow.finish() }
            else { openAutomaticCapture() }
        }
        .onChange(of: automaticCaptureAllowed) { _, _ in openAutomaticCapture() }
        .onChange(of: canShowPendingBooks, initial: true) { _, ready in
            if ready { showBooks = true }
        }
        .onChange(of: automaticCaptureAllowed && !store.isLoading && !captureBusy && !pendingBackups.isEmpty, initial: true) { _, ready in
            if ready { backupToConfirm = pendingBackups.removeFirst() }
        }
        .alert("Restore notebook backup?", isPresented: Binding(get: { backupToConfirm != nil }, set: { if !$0 { backupToConfirm = nil } }), presenting: backupToConfirm) { url in
            Button("Restore") { restoreBackup(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            Text("Add copies of the notebooks from \(url.lastPathComponent) to your library?")
        }
        .modifier(NotebookRainScope(open: opened != nil))
    }
    private var libraryHeading: some View {
        Text(section == .all ? "Notebooks" : section.title(in: store.library))
            .font(.system(size: 40, weight: .regular, design: .serif))
            .foregroundStyle(Palette.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private var libraryActions: some View {
        HStack(spacing: 8) {
            Button { searchFocused = false; showBooks = true } label: {
                VStack(spacing: 4) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 17, weight: .medium))
                    Text("Books").font(.caption2.weight(.semibold))
                }
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Books")
            .accessibilityIdentifier("open-bookshelf")
            Button { searchFocused = false; showShredder = true } label: {
                VStack(spacing: 4) {
                    Image(systemName: "scissors").font(.system(size: 17, weight: .medium))
                    Text("Shredder").font(.caption2.weight(.semibold))
                }.frame(minWidth: 48, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shredder")
            .accessibilityIdentifier("library-shredder")
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }.accessibilityLabel("Settings")
        }
    }

    private var libraryHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                libraryHeading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                libraryActions.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                libraryHeading.fixedSize(horizontal: false, vertical: true)
                libraryActions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var folderNavigation: some View {
        let counts = store.library.activeNotebookCountsByFolder
        return VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Folders") { section = .folders(nil) }.accessibilityIdentifier("folder-root")
                    ForEach(currentFolderID.map { store.library.folderAncestors($0) } ?? []) { folder in
                        Image(systemName: "chevron.right").font(.caption2)
                        Button(folder.displayName) { section = .folders(folder.id) }
                    }
                }.font(.subheadline).padding(.vertical, 8)
            }
            if !childFolders.isEmpty {
                Text("Notebook counts include subfolders.").font(.caption).foregroundStyle(Palette.muted)
            }
            ForEach(childFolders) { folder in
                Button { section = .folders(folder.id) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "folder").font(.title2).foregroundStyle(Palette.accent)
                        Text(folder.displayName).font(.system(size: 19, design: .serif)).foregroundStyle(Palette.ink)
                        Spacer()
                        Text("\(counts[folder.id, default: 0])").font(.caption).foregroundStyle(Palette.muted)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.muted)
                    }.padding(16).background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityLabel("Open folder \(store.library.folderLabel(folder.id))")
                    .accessibilityValue("\(counts[folder.id, default: 0]) notebooks including subfolders")
                    .accessibilityIdentifier("open-folder-\(folder.id.uuidString)")
                    .contextMenu {
                        Button("Rename folder", systemImage: "pencil") { renamedFolder = folder.name; renamingFolder = folder.id }
                        Button("Delete empty folder", systemImage: "trash", role: .destructive) {
                            do { try store.deleteEmptyFolder(folder.id) } catch { store.error = error.localizedDescription }
                        }
                        Menu("Move folder") {
                            Button("Top level") { moveFolder(folder.id, to: nil) }
                            ForEach(store.library.orderedFolders.filter { !store.library.containsFolder($0.id, inside: folder.id) }) { target in
                                Button(store.library.folderLabel(target.id)) { moveFolder(folder.id, to: target.id) }
                            }
                        }
                    }
            }
        }
    }
    private func moveFolder(_ id: UUID, to parentID: UUID?) {
        do { try store.moveFolder(id, to: parentID) } catch { store.error = error.localizedDescription }
    }
    @ViewBuilder private func libraryItem(_ book: Notebook, locked: Bool?) -> some View {
        let cover = Button { openLibraryItem(book) } label: {
            LibraryCoverView(book: book, assets: store.assets, locked: locked, renderer: thumbnailRenderer)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Open \(book.title)")
        let title = RenamableTitle(name: book.title, canRename: locked == false && book.deletedAt == nil,
                                   open: { openLibraryItem(book) }) { name in
            guard !name.isEmpty, !NotebookPIN.isLocked(book.id),
                  let latest = store.notebook(book.id), latest.deletedAt == nil else { return }
            store.edit(book.id) { $0.title = name }
            store.flushNavigationEdits()
        }
        let caption = HStack {
            Text(pageCaption(book))
            Spacer()
            if book.favorite { Image(systemName: "star.fill") }
        }.foregroundStyle(Palette.muted).contentShape(Rectangle()).onTapGesture { openLibraryItem(book) }
        if layout == .list {
            HStack(spacing: 16) {
                cover.frame(width: 56, height: 76)
                VStack(alignment: .leading) {
                    title.font(.system(size: 19, design: .serif)).lineLimit(2)
                    caption.font(.caption)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                cover.aspectRatio(0.72, contentMode: .fit)
                title.font(.system(size: 17, design: .serif)).lineLimit(1)
                caption.font(.system(size: 10))
            }
        }
    }

    private func pageCaption(_ book: Notebook) -> String {
        book.pages.isEmpty ? "No pages" : "Page \(book.coverPageIndex + 1) of \(book.pages.count)"
    }
    private func closeLibraryDestination() {
        if stickyEntry != nil { store.flushNavigationEdits() }
        captureFlow.finish()
        opened = nil
        openedPageID = nil
        openedForReading = false
        stickyEntry = nil
    }
    private func export(_ book: Notebook) {
        guard !exporting else { return }
        let assets = store.assets, warm = store.library.preferences.warmPaper
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try PageRenderer.pdf(book: book, assets: assets, warm: warm)
                }.value
                share = SharedFile(url: url)
            } catch { store.error = error.localizedDescription }
        }
    }
}

struct LibraryCoverView: View {
    let book: Notebook
    let assets: URL
    let locked: Bool?
    let renderer: LibraryCoverThumbnailRenderer

    var body: some View {
        let index = book.coverPageIndex
        if locked == false, book.usesCustomCover {
            CoverView(book: book, assets: assets)
                .accessibilityHidden(true)
        } else if let locked, !locked, book.pages.indices.contains(index) {
            LibraryPageThumbnail(bookID: book.id, page: book.pages[index], assets: assets, renderer: renderer)
            .background(Palette.paper)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.ink.opacity(0.16)) }
            .accessibilityHidden(true)
        } else if locked == false {
            CoverView(book: book)
        } else if locked == true {
            RoundedRectangle(cornerRadius: 5).fill(Palette.paper)
                .overlay { Image(systemName: "lock").foregroundStyle(Palette.muted) }
                .accessibilityLabel("Locked notebook")
        } else {
            RoundedRectangle(cornerRadius: 5).fill(Palette.paper)
                .accessibilityHidden(true)
        }
    }
}

struct CoverView: View {
    let book: Notebook
    var assets: URL? = nil
    var draft: UIImage? = nil
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let design = book.coverDesign ?? NotebookCoverDesign()
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: book.color))
                Canvas { context, size in
                    for x in stride(from: 0.0, to: size.width, by: 2.2) {
                        var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x + 2, y: size.height)); context.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 0.5)
                    }
                    for y in stride(from: 0.0, to: size.height, by: 3.0) {
                        var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); context.stroke(p, with: .color(.black.opacity(0.045)), lineWidth: 0.5)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 4))
                if let draft {
                    Image(uiImage: draft).resizable().scaledToFill()
                        .frame(width: w, height: geo.size.height).clipped()
                } else if let name = design.photo, NotebookCoverDesign.validPhotoName(name), let assets {
                    NotebookCoverPhoto(url: assets.appendingPathComponent(name))
                        .frame(width: w, height: geo.size.height).clipped()
                }
                LinearGradient(colors: [.black.opacity(0.34), .white.opacity(0.1), .black.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: w * 0.105)
                if design.paperLabel {
                    Text(design.displayTitle(book.title))
                        .font(.system(size: w * 0.115, design: .serif))
                        .lineLimit(3).minimumScaleFactor(0.58).multilineTextAlignment(.center)
                        .foregroundStyle(Palette.ink)
                        .frame(width: w * 0.61, height: geo.size.height * 0.19)
                        .padding(w * 0.035)
                        .background(Palette.paper)
                        .overlay { Rectangle().strokeBorder(Palette.ink.opacity(0.35), lineWidth: 0.6).padding(w * 0.018) }
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                        .position(x: w * 0.53, y: geo.size.height * 0.32)
                } else if draft == nil && design.photo == nil {
                    Text(design.displayTitle(book.title))
                        .font(.system(size: w * 0.13, design: .serif))
                        .lineLimit(4).minimumScaleFactor(0.52)
                        .foregroundStyle(book.color.uppercased() == "#C1A979" ? Palette.ink : Palette.paper)
                        .padding(.horizontal, w * 0.15).padding(.bottom, geo.size.height * 0.12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                if draft == nil && design.photo == nil {
                    Rectangle().fill(.black.opacity(0.22)).frame(width: w * 0.031).offset(x: w * 0.90)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .shadow(color: .black.opacity(0.14), radius: 7, x: 3, y: 6)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: "#DDD8CA")).frame(height: 3).padding(.horizontal, 3).offset(y: 2) }
        }
    }
}

struct CreateNotebookView: View {
    @ObservedObject var store: NotebookStore
    var onCreate: (UUID) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var title = ""
    @State private var cover = CoverDraft()
    @State private var paper = Paper.ruled
    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Notebook name", text: $title).accessibilityIdentifier("notebook-name"); Picker("Paper", selection: $paper) { ForEach(Paper.allCases) { Text($0.title).tag($0) } } }
                NotebookCoverControls(title: title, assets: store.assets, draft: $cover)
            }
            .scrollContentBackground(.hidden).background(Palette.desk)
            .navigationTitle("New notebook").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        do {
                            let design = try cover.persist(in: store.assets)
                            let id = store.create(title: title, paper: paper, color: cover.color,
                                                  coverDesign: design, coverPage: cover.page)
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onCreate(id) }
                        } catch { cover.failure = error.localizedDescription }
                    }.fontWeight(.semibold).disabled(cover.loading)
                }
            }
        }.presentationDetents([.large])
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
