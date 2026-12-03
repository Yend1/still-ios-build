import PhotosUI
import SwiftUI

private struct ShelfCoverArt: View {
    let title: String
    let folder: URL
    let revision: Int
    @State private var loaded: (key: Request, image: UIImage)?

    private struct Request: Equatable {
        let folder: URL
        let revision: Int
    }

    var body: some View {
        let request = Request(folder: folder, revision: revision)
        Group {
            if let loaded, loaded.key == request {
                Image(uiImage: loaded.image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.ink)
            } else {
                Text(title).font(.system(size: 20, weight: .medium, design: .serif))
                    .lineLimit(4).foregroundStyle(Palette.paper).padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: request, priority: .utility) {
            let image = await Task.detached(priority: .utility) { Bookshelf.cover(in: request.folder) }.value
            guard !Task.isCancelled else { return }
            loaded = image.map { (request, $0) }
        }
    }
}

struct BookshelfView: View {
    private struct BackupShare: Identifiable {
        let id = UUID()
        let files: [URL]
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.automaticCaptureAllowed) private var automaticCaptureAllowed
    @Binding var pendingFiles: [URL]
    @StateObject private var shelf = Bookshelf()
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var backingUp = false
    @State private var backupShare: BackupShare?
    @State private var showingReadingSync = false
    @State private var backupDirectory: URL?
    @State private var editing: ReadingBook?
    @State private var reading: ReadingBook?
    @State private var importedFromFiles: ReadingBook?

    private enum SortOrder: String, CaseIterable { case recent = "Last read", title = "Title", author = "Author", added = "Date added" }
    @AppStorage("still.books.sort") private var sortOrder = SortOrder.recent
    @State private var selectedTag: String?
    private var allTags: [String] { Array(Set(shelf.books.flatMap { $0.tags ?? [] })).sorted() }
    @State private var query = ""
    @State private var filter: ShelfCategory?
    private var matches: [ReadingBook] {
        shelf.books.filter { book in
            (filter == nil || filter == book.shelfCategory) && (selectedTag == nil || (book.tags ?? []).contains(selectedTag ?? "")) && (query.isEmpty ||
                book.title.localizedCaseInsensitiveContains(query) || book.author.localizedCaseInsensitiveContains(query) || (book.tags ?? []).contains { $0.localizedCaseInsensitiveContains(query) })
        }.sorted { left, right in
            switch sortOrder {
            case .recent: return newerFirst(left, right)
            case .added where left.addedAt != right.addedAt: return (left.addedAt ?? .distantPast) > (right.addedAt ?? .distantPast)
            case .author where left.author != right.author: return left.author.localizedStandardCompare(right.author) == .orderedAscending
            default: return left.title.localizedStandardCompare(right.title) == .orderedAscending
            }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 126, maximum: 230), spacing: 18)]
    private var canHandleExternalBooks: Bool {
        automaticCaptureAllowed && importTask == nil && !importing
            && reading == nil && editing == nil && backupShare == nil && shelf.error == nil
    }
    private var canOpenPendingFiles: Bool { canHandleExternalBooks && !pendingFiles.isEmpty && importedFromFiles == nil }
    private var canReadImportedBook: Bool { canHandleExternalBooks && importedFromFiles != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                if shelf.books.isEmpty {
                    ContentUnavailableView("Your bookshelf is empty", systemImage: "books.vertical",
                                           description: Text("Add an EPUB, PDF, text file, or comic archive (CBZ or ZIP) from Files."))
                        .padding(.top, 48)
                    Menu("Try a sample", systemImage: "book", content: { sampleChoices })
                        .padding(.top, 12)
                } else {
                    if matches.isEmpty { ContentUnavailableView.search(text: query) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(matches) { book in
                            Button { reading = book } label: {
                                cover(for: book)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(book.title)
                            .accessibilityValue(book.fraction.formatted(.percent.precision(.fractionLength(0))))
                            .contextMenu {
                                Button("Book Settings", systemImage: "gearshape") { editing = book }
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
            .allowsHitTesting(importTask == nil)
            .background(Palette.desk)
            .navigationTitle("Books")
            .searchable(text: $query, prompt: "Search titles, authors, or tags")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Notebooks", systemImage: "chevron.left") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort by", selection: $sortOrder) {
                            ForEach(SortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        if !allTags.isEmpty {
                            Picker("Tag", selection: $selectedTag) {
                                Text("All tags").tag(nil as String?)
                                ForEach(allTags, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                        }
                        Picker("Category", selection: $filter) {
                            Text("All").tag(nil as ShelfCategory?)
                            ForEach(ShelfCategory.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    } label: { Label(filter?.rawValue ?? "Filter books", systemImage: "line.3.horizontal.decrease.circle") }
                    Menu("More Books actions", systemImage: "ellipsis.circle") {
                        Menu("Try a sample", systemImage: "book", content: { sampleChoices })
                        Button("Back up books", systemImage: "externaldrive") { exportBackups() }
                            .disabled(shelf.books.isEmpty)
                        Button("PageLock sync", systemImage: "arrow.triangle.2.circlepath") { showingReadingSync = true }
                    }
                    .disabled(importTask != nil)
                    Button("Add books", systemImage: "plus") { importing = true }
                        .disabled(importTask != nil)
                }
            }
            .toolbarBackground(Palette.desk, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                if importTask != nil {
                    HStack {
                        ProgressView(backingUp ? "Backing up books…" : "Adding books…")
                        Spacer()
                        Button("Cancel") { importTask?.cancel() }
                    }
                    .padding()
                    .background(.regularMaterial)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: BookFormat.fileTypes,
                          allowsMultipleSelection: true, onCompletion: importFiles)
            .sheet(item: $editing) { BookSettingsView(shelf: shelf, book: $0) }
            .sheet(isPresented: $showingReadingSync) { ReadingSyncSettings() }
            .sheet(item: $backupShare, onDismiss: removeTemporaryBackups) { share in
                ActivitySheet(items: share.files)
            }
            .fullScreenCover(item: $reading) { BookReaderView(shelf: shelf, book: $0) }
            .alert("Books", isPresented: Binding(get: { shelf.error != nil }, set: { if !$0 { shelf.error = nil } })) {
                Button("OK") { shelf.error = nil }
            } message: { Text(shelf.error ?? "") }
        }
        .tint(Palette.accent)
        .onChange(of: allTags) { _, values in if let selectedTag, !values.contains(selectedTag) { self.selectedTag = nil } }
        .onChange(of: canOpenPendingFiles, initial: true) { _, canOpen in
            guard canOpen else { return }
            let files = pendingFiles
            pendingFiles = []
            addBooks(files, openedFromFiles: true)
        }
        .onChange(of: canReadImportedBook) { _, canRead in
            guard canRead else { return }
            reading = importedFromFiles
            importedFromFiles = nil
        }
        .onDisappear { importTask?.cancel() }
    }

    private var sampleChoices: some View {
        ForEach(BookSample.allCases, id: \.self) { sample in
            Button {
                openSample(sample)
            } label: {
                Text(sample.title)
                Text(sample.detail)
            }
        }
    }

    private func openSample(_ sample: BookSample) {
        guard importTask == nil else { return }
        importTask = Task {
            defer { importTask = nil }
            do { reading = try await shelf.openSample(sample) }
            catch is CancellationError {}
            catch { shelf.error = error.localizedDescription }
        }
    }

    private func newerFirst(_ first: ReadingBook, _ second: ReadingBook) -> Bool {
        let a = first.lastRead ?? .distantPast
        let b = second.lastRead ?? .distantPast
        return a == b ? first.title.localizedStandardCompare(second.title) == .orderedAscending : a > b
    }

    private func cover(for book: ReadingBook) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(Palette.accent)
                .aspectRatio(0.71, contentMode: .fit)
                .overlay {
                    ShelfCoverArt(title: book.title, folder: shelf.coverLocation(for: book.id),
                                  revision: shelf.coverRevisions[book.id, default: 0])
                }
                .overlay(alignment: .topTrailing) {
                    Text(book.fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .foregroundStyle(.white)
                        .background(Palette.ink.opacity(0.9), in: Capsule())
                        .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(book.title)
                .font(.system(size: 17, design: .serif))
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
            if !book.author.isEmpty {
                Text(book.author)
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        do { addBooks(try result.get()) }
        catch { shelf.error = error.localizedDescription }
    }

    private func addBooks(_ files: [URL], openedFromFiles: Bool = false) {
        guard !files.isEmpty, importTask == nil else { return }
        importTask = Task {
            defer { importTask = nil }
            var failures: [String] = []
            for url in files {
                do {
                    try Task.checkCancellation()
                    let book = try await shelf.importBook(url)
                    if openedFromFiles && files.count == 1 { importedFromFiles = book }
                } catch is CancellationError { break }
                catch { failures.append("\(url.lastPathComponent)\n\(error.localizedDescription)") }
            }
            if !failures.isEmpty { shelf.error = failures.joined(separator: "\n\n") }
        }
    }

    private func exportBackups() {
        guard importTask == nil else { return }
        backingUp = true
        importTask = Task {
            defer { importTask = nil; backingUp = false }
            do {
                let files = try await shelf.exportBackups()
                guard let directory = files.first?.deletingLastPathComponent() else { return }
                backupDirectory = directory
                try Task.checkCancellation()
                backupShare = BackupShare(files: files)
            } catch is CancellationError { removeTemporaryBackups() }
            catch { shelf.error = error.localizedDescription; removeTemporaryBackups() }
        }
    }

    private func removeTemporaryBackups() {
        guard let backupDirectory else { return }
        try? FileManager.default.removeItem(at: backupDirectory)
        self.backupDirectory = nil
    }
}

private struct BookSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var shelf: Bookshelf
    let book: ReadingBook
    @State private var title = ""
    @State private var tags = ""
    @State private var category = ShelfCategory.books
    @State private var rightToLeft = false
    @State private var spread = false
    @State private var originalColor = true
    @State private var photo: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var cover: UIImage?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") { TextField("Book title", text: $title) }
                Picker("Category", selection: $category) { ForEach(ShelfCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Section("Tags") { TextField("Separate tags with commas", text: $tags) }
                Section("Cover") {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFit()
                            .frame(height: 112)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo")
                    }
                    Button("Choose from Files", systemImage: "folder") { choosingFile = true }
                    Button("Use automatic cover") {
                        shelf.resetCover(book.id)
                        cover = shelf.cover(book)
                    }
                }
                Section("Page turns") {
                    Toggle("Right to left", isOn: $rightToLeft)
                    if book.format == .pdf || book.format == .cbz {
                        Toggle("Show two pages on wide screens", isOn: $spread)
                        Toggle("Keep original colors", isOn: $originalColor)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.desk)
            .navigationTitle("Book Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        shelf.edit(book.id) {
                            if !cleaned.isEmpty { $0.title = cleaned }
                            $0.tags = Array(Set(tags.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
                            $0.category = category
                            $0.rightToLeft = rightToLeft
                            $0.twoPageSpread = spread
                            $0.originalColor = originalColor
                        }
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 40 * 1024 * 1024 else {
                        throw BookError.invalid("Choose a cover image under 40 MB.")
                    }
                    try shelf.setCover(Data(contentsOf: url), for: book.id)
                    cover = shelf.cover(book)
                } catch { self.error = error.localizedDescription }
            }
            .task(id: photo) {
                guard let photo else { return }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self) else {
                        throw BookError.invalid("Couldn’t open that photo.")
                    }
                    try Task.checkCancellation()
                    try shelf.setCover(data, for: book.id)
                    cover = shelf.cover(book)
                } catch is CancellationError {}
                catch { self.error = error.localizedDescription }
            }
            .alert("Cover", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .onAppear {
                title = book.title
                tags = (book.tags ?? []).joined(separator: ", ")
                category = book.shelfCategory
                rightToLeft = book.rightToLeft
                spread = book.twoPageSpread
                originalColor = book.originalColor
                cover = shelf.cover(book)
            }
        }
    }
}
