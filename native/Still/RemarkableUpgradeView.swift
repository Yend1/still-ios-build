import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor final class RemarkableUpgradeController: ObservableObject {
    @Published private(set) var staged: RemarkableNotebookUpgradeStage?
    @Published private(set) var isChecking = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var error: String?
    private var generation = UUID()

    func check(in store: NotebookStore, bookID: UUID, request: RemarkableImportRequest,
               translating: Bool) async {
        discard(); error = nil
        let generation = self.generation
        isChecking = true
        defer { if self.generation == generation { isChecking = false } }
        do {
            let result = try await store.stageRemarkableUpgrade(bookID,request: request,translating: translating) { done,total in
                guard self.generation == generation else { return }
                self.completed = done; self.total = total
            }
            guard !Task.isCancelled, self.generation == generation else { result.discard(); return }
            staged = result
        } catch is CancellationError { }
          catch { if self.generation == generation { self.error = error.localizedDescription } }
    }

    func apply(in store: NotebookStore) -> Bool {
        guard let staged, !isChecking else { return false }
        self.staged = nil
        do { try store.applyRemarkableUpgrade(staged); return true }
        catch { self.error = error.localizedDescription; return false }
    }

    func discard() {
        generation = UUID()
        staged?.discard(); staged = nil
        isChecking = false; completed = 0; total = 0
    }
}

@MainActor struct NotebookLayerRecoverySheet: View {
    @ObservedObject var store: NotebookStore
    let book: Notebook
    var preparedRequest: RemarkableImportRequest? = nil
    var onApplied: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var unlocked = false
    @State private var request: RemarkableImportRequest?
    @State private var failure: String?

    private var allowed: Bool { unlocked || !NotebookPIN.isLocked(book.id) }

    var body: some View {
        Group {
            if !allowed {
                NotebookPINPrompt(title: book.title, notebookID: book.id) { unlocked = true }
            } else if let request {
                RemarkableUpgradeView(store: store, bookID: book.id, request: request, onApplied: onApplied)
            } else if let failure {
                VStack(spacing: 16) {
                    ContentUnavailableView("Couldn’t open preserved files", systemImage: "archivebox",
                                           description: Text(failure))
                    Button("Done") { dismiss() }
                }.padding()
            } else {
                ProgressView("Opening preserved files…")
            }
        }
        .task(id: allowed) {
            guard allowed, request == nil else { return }
            if let preparedRequest { request = preparedRequest; return }
            guard let archive = book.sourceArchive else { return }
            do { request = try RemarkableImportRequest.read(store.assets.appendingPathComponent(archive)) }
            catch { failure = error.localizedDescription }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background && NotebookPIN.isLocked(book.id) {
                unlocked = false
                request = nil
                failure = nil
            }
        }
    }
}

@MainActor struct RemarkableLayerFilesView: View {
    @ObservedObject var store: NotebookStore
    let files: [URL]
    @Environment(\.dismiss) private var dismiss
    @State private var opening: URL?
    @State private var selected: MatchedRecoveryFile?
    @State private var sourceIndex: [String: [SavedSource]]?
    @State private var applied: Set<URL> = []
    @State private var failures: [URL: String] = [:]
    @State private var runningBatch = false
    @State private var batchCompleted = 0

    private struct SavedSource {
        let notebookID: UUID
        let identity: RemarkablePackage.SourceIdentity
    }

    var body: some View {
        NavigationStack {
            List {
                if files.count > 1 {
                    if runningBatch {
                        ProgressView("Checking file \(min(files.count, batchCompleted + 1)) of \(files.count)",
                                     value: Double(batchCompleted), total: Double(files.count))
                    } else {
                        Button("Apply all matching original ink") { batchCompleted = 0; runningBatch = true }
                    }
                }
                ForEach(files, id: \.self) { file in
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            opening = file
                        } label: {
                            HStack {
                                Label(file.deletingPathExtension().lastPathComponent,
                                      systemImage: applied.contains(file) ? "checkmark.circle" : "doc")
                                Spacer()
                                if opening == file { ProgressView() }
                            }
                        }
                        .accessibilityIdentifier("recovery-file-" + file.deletingPathExtension().lastPathComponent)
                        .disabled(runningBatch || opening != nil || applied.contains(file))
                        if applied.contains(file) {
                            Text(failures[file] ?? "Applied").font(.caption).foregroundStyle(.secondary)
                        } else if let message = failures[file] {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Layer recovery files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: runningBatch) {
            guard runningBatch else { return }
            defer { runningBatch = false }
            do {
                let index = try await indexSources()
                sourceIndex = index
                for file in files {
                    try Task.checkCancellation()
                    defer { batchCompleted += 1 }
                    guard !applied.contains(file) else { continue }
                    await Task.yield()
                    do {
                        let request = try RemarkableImportRequest.read(file)
                        let identity = request.package.sourceIdentity
                        let matches = index[identity.documentID, default: []].filter { $0.identity == identity }
                        guard matches.count == 1, let match = matches.first else {
                            failures[file] = matches.isEmpty ? "No matching notebook needs recovery." : "Choose the matching notebook."
                            continue
                        }
                        guard !NotebookPIN.isLocked(match.notebookID) else {
                            failures[file] = "Open this file to unlock the notebook."
                            continue
                        }
                        guard request.canTranslate else {
                            failures[file] = "This file contains a page reference only."
                            continue
                        }
                        let staged = try await store.stageRemarkableUpgrade(match.notebookID, request: request, translating: true)
                        defer { staged.discard() }
                        try Task.checkCancellation()
                        let count = staged.plan.translatedPageIDs.count
                        guard count > 0 else { failures[file] = "No editable pages passed verification."; continue }
                        try store.applyRemarkableUpgrade(staged)
                        let unresolved = staged.skippedPageIDs.count + staged.plan.unchangedSourcePageIDs.count
                        failures[file] = "\(count) editable pages applied. \(unresolved) source pages kept as before."
                        applied.insert(file)
                    } catch is CancellationError { return }
                    catch { failures[file] = error.localizedDescription }
                }
            } catch is CancellationError { }
            catch { store.error = error.localizedDescription }
        }
        .task(id: opening) {
            guard let file = opening else { return }
            await open(file)
        }
        .sheet(item: $selected) { file in
            MatchedRecoveryFileView(store: store, file: file) { applied.insert(file.url) }
        }
    }

    private func open(_ file: URL) async {
        defer { if opening == file { opening = nil } }
        failures[file] = nil
        do {
            guard file.pathExtension.lowercased() == "stillremarkable" else {
                throw RemarkableImportError.packageNeeded
            }
            await Task.yield()
            try Task.checkCancellation()
            let request = try RemarkableImportRequest.read(file)
            let index: [String: [SavedSource]]
            if let sourceIndex { index = sourceIndex }
            else {
                index = try await indexSources()
                sourceIndex = index
            }
            let identity = request.package.sourceIdentity
            let matching = index[identity.documentID, default: []].filter { source in
                source.identity == identity && store.notebook(source.notebookID)?.hasOriginalLayersToRecover == true
            }.map(\.notebookID)
            try Task.checkCancellation()
            guard !matching.isEmpty else {
                failures[file] = "No existing notebook matches this original file."
                return
            }
            selected = MatchedRecoveryFile(url: file, request: request, notebooks: matching)
        } catch is CancellationError { }
        catch { failures[file] = error.localizedDescription }
    }

    private func indexSources() async throws -> [String: [SavedSource]] {
        var identities: [String: RemarkablePackage.SourceIdentity] = [:]
        var result: [String: [SavedSource]] = [:]
        for book in store.library.notebooks where book.hasOriginalLayersToRecover {
            await Task.yield()
            try Task.checkCancellation()
            guard let archive = book.sourceArchive else { continue }
            let identity: RemarkablePackage.SourceIdentity
            if let saved = identities[archive] { identity = saved }
            else {
                let url = store.assets.appendingPathComponent(archive)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= 100 * 1024 * 1024,
                      let data = try? Data(contentsOf: url),
                      let package = try? RemarkablePackage.decode(data) else { continue }
                identity = package.sourceIdentity
                identities[archive] = identity
            }
            result[identity.documentID, default: []].append(SavedSource(notebookID: book.id, identity: identity))
        }
        return result
    }
}

private struct MatchedRecoveryFile: Identifiable {
    var id: URL { url }
    let url: URL
    let request: RemarkableImportRequest
    let notebooks: [UUID]
}

@MainActor private struct MatchedRecoveryFileView: View {
    @ObservedObject var store: NotebookStore
    let file: MatchedRecoveryFile
    let onApplied: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var notebookID: UUID?

    var body: some View {
        if let id = notebookID ?? (file.notebooks.count == 1 ? file.notebooks.first : nil),
           let book = store.notebook(id) {
            NotebookLayerRecoverySheet(store: store, book: book, preparedRequest: file.request, onApplied: onApplied)
        } else {
            NavigationStack {
                List(file.notebooks, id: \.self) { id in
                    if let book = store.notebook(id) {
                        Button {
                            notebookID = id
                        } label: {
                            VStack(alignment: .leading) {
                                Text(book.title)
                                if let folderID = book.folderID {
                                    Text(store.library.folderLabel(folderID)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Choose a notebook")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
    }
}

/// Reviews an existing notebook in place; it never imports another copy.
@MainActor struct RemarkableUpgradeView: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    @State private var request: RemarkableImportRequest
    @Environment(\.dismiss) private var dismiss
    @StateObject private var review = RemarkableUpgradeController()
    @State private var translating: Bool
    @State private var checkID: UUID?
    @State private var choosingRecovery = false
    @State private var fileError: String?
    private let onApplied: () -> Void

    init(store: NotebookStore, bookID: UUID, request: RemarkableImportRequest, onApplied: @escaping () -> Void = {}) {
        self.store = store; self.bookID = bookID
        self.onApplied = onApplied
        _request = State(initialValue: request)
        _translating = State(initialValue: request.canTranslate)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                List {
                    if review.isChecking {
                        Section {
                            ProgressView(value: Double(review.completed),total: Double(max(1,review.total)))
                            Text(review.total == 0 ? "Opening preserved pages…" :
                                 "Checking page \(min(review.completed / 8 + 1,review.total / 8)) of \(review.total / 8)…")
                                .accessibilityIdentifier("remarkable-upgrade-progress")
                        }
                    } else if let staged = review.staged {
                        Section {
                            Label("Page appearance checked on this device",systemImage: "checkmark.circle")
                            let editable = staged.plan.translatedPageIDs.count
                            let reference = staged.plan.changedPageIDs.count - editable
                            if editable > 0 {
                                Text(editable == 1 ? "1 page with editable original layers" : "\(editable) pages with editable original layers")
                                    .accessibilityIdentifier("remarkable-upgrade-editable-count")
                            }
                            if reference > 0 {
                                Text(reference == 1 ? "1 page with paper and ink controls only" : "\(reference) pages with paper and ink controls only")
                                    .accessibilityIdentifier("remarkable-upgrade-reference-count")
                            }
                            Text("Open a page below to compare it with the proposed layers before applying.")
                        }
                        if !staged.skippedPageIDs.isEmpty {
                            Section("Kept as imported") {
                                Text("Recovered layers changed the appearance of these pages. Still kept their current artwork.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                ForEach(Array(staged.plan.before.pages.enumerated()),id: \.element.id) { index,page in
                                    if staged.skippedPageIDs.contains(page.id) {
                                        Label("Page \(index + 1)",systemImage: "doc")
                                    }
                                }
                            }
                        }
                        Section("Checked pages") {
                            ForEach(Array(staged.plan.before.pages.enumerated()),id: \.element.id) { index,page in
                                if staged.plan.changedPageIDs.contains(page.id) {
                                    NavigationLink {
                                        RemarkableUpgradePageView(staged: staged,index: index)
                                    } label: {
                                        VStack(alignment: .leading,spacing: 4) {
                                            Text("Page \(index + 1)")
                                            Text(staged.plan.revisedReferencePageIDs.contains(page.id)
                                                 ? "Corrected paper and ink separation"
                                                 : staged.plan.translatedPageIDs.contains(page.id)
                                                   ? "Editable original layers" : "Original ink and template controls")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.accessibilityIdentifier("remarkable-upgrade-page-\(index)")
                                }
                            }
                        }
                        if !staged.plan.unchangedSourcePageIDs.isEmpty {
                            Section("No changes in this review") {
                                ForEach(Array(staged.plan.before.pages.enumerated()),id: \.element.id) { index,page in
                                    if staged.plan.unchangedSourcePageIDs.contains(page.id) {
                                        VStack(alignment: .leading,spacing: 4) {
                                            Text("Page \(index + 1)")
                                            Text(page.referenceArtwork == nil
                                                 ? "Paper and ink are combined in the original reference"
                                                 : "This page already has paper and ink controls")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }.accessibilityIdentifier("remarkable-upgrade-unchanged-\(index)")
                                    }
                                }
                            }
                        }
                    } else {
                        Section {
                            if let error = review.error {
                                Text(error).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("remarkable-upgrade-error")
                            }
                        }
                    }
                    Section {
                        Text(store.notebook(bookID)?.title ?? request.package.document.name)
                            .font(.title2).fontDesign(.serif)
                        Text("Keep this notebook, its page order and everything you have added in Still. Check its preserved files to make the available original layers usable here.")
                        if request.canTranslate {
                            Toggle("Make supported handwriting editable",isOn: $translating)
                                .accessibilityIdentifier("remarkable-upgrade-translate")
                                .disabled(review.isChecking)
                            Text("Supported strokes become separate layers. Other original marks keep their appearance, with separate ink and template controls where available.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text("This notebook can offer original ink and template controls where available. Individual stroke editing needs a supported handwriting translation.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Button("Choose a layer recovery file", systemImage: "doc.badge.plus") {
                            choosingRecovery = true
                        }.disabled(review.isChecking)
                        if let fileError { Text(fileError).font(.caption).foregroundStyle(.red) }
                    }
                }.accessibilityIdentifier("remarkable-upgrade-list")
                if !review.isChecking {
                    Button(review.staged == nil ? "Check original layers" : "Apply original layers") {
                        if review.staged == nil { checkID = UUID() }
                        else if review.apply(in: store) { onApplied(); dismiss() }
                    }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(review.staged == nil ? "remarkable-upgrade-check" : "remarkable-upgrade-apply")
                        .padding(16)
                }
            }
            .background(Palette.paper)
            .toolbar(.hidden,for: .navigationBar)
        }
        .task(id: checkID) {
            guard checkID != nil else { return }
            await review.check(in: store,bookID: bookID,request: request,translating: translating)
        }
        .onChange(of: translating) { _,_ in review.discard(); checkID = nil }
        .fileImporter(isPresented: $choosingRecovery, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                guard url.pathExtension.lowercased() == "stillremarkable" else {
                    throw RemarkableImportError.packageNeeded
                }
                let candidate = try RemarkableImportRequest.read(url)
                review.discard(); checkID = nil; fileError = nil
                request = candidate
                translating = candidate.canTranslate
            } catch { fileError = error.localizedDescription }
        }
        .onDisappear { review.discard() }
    }

    private var header: some View {
        HStack {
            Text("Original layers").font(.title2).fontDesign(.serif)
            Spacer()
            Button("Done") { dismiss() }.accessibilityIdentifier("remarkable-upgrade-done")
        }.padding(20)
    }
}

private struct RemarkableUpgradePageView: View {
    let staged: RemarkableNotebookUpgradeStage
    let index: Int
    @State private var proposed = true
    @State private var layerPreview = RemarkableNotebookUpgrade.LayerPreview.fullPage
    @Environment(\.dismiss) private var dismiss
    private var page: NotePage {
        proposed ? staged.plan.previewPage(at: index, showing: layerPreview) : staged.plan.before.pages[index]
    }
    private var recoveredLayers: ArraySlice<InkLayer> { staged.plan.recoveredLayers(on: index) }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Back",systemImage: "chevron.left") { dismiss() }
                    .accessibilityIdentifier("remarkable-upgrade-preview-back")
                Spacer()
                Text("Page \(index + 1)").font(.headline)
            }.padding(.horizontal,20).padding(.top,16)
            Picker("Page version",selection: $proposed) {
                Text("Current").tag(false)
                Text("With original layers").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal,20)
            if proposed && !recoveredLayers.isEmpty {
                Picker("Preview layer", selection: $layerPreview) {
                    Text("Full page").tag(RemarkableNotebookUpgrade.LayerPreview.fullPage)
                    Text("Original template").tag(RemarkableNotebookUpgrade.LayerPreview.template)
                    ForEach(recoveredLayers) { layer in
                        Text(layer.name).tag(RemarkableNotebookUpgrade.LayerPreview.layer(layer.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("remarkable-upgrade-layer-preview")
            }
            ReadOnlyPageZoomView(page: page,assets: staged.previewAssets).id(proposed)
                .accessibilityLabel("Read-only page comparison")
                .accessibilityIdentifier("remarkable-upgrade-preview")
            Text("Pinch to zoom. The preview leaves your notebook as it is.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal,20).padding(.bottom,12)
        }.background(Palette.paper).toolbar(.hidden,for: .navigationBar)
    }
}

/// A vector page preview shared by the sync and original-layer review screens.
struct ReadOnlyPageZoomView: UIViewRepresentable {
    let page: NotePage
    let assets: URL
    func makeUIView(context: Context) -> ReadOnlyPageScrollView { ReadOnlyPageScrollView(page: page,assets: assets) }
    func updateUIView(_ view: ReadOnlyPageScrollView, context: Context) { view.configure(page: page, assets: assets) }
}

final class ReadOnlyPageScrollView: UIScrollView, UIScrollViewDelegate {
    private let canvas = PlacementPreviewCanvas(frame: .zero)
    private var pageSize: CGSize
    private var previousSize = CGSize.zero
    init(page: NotePage, assets: URL) {
        pageSize = page.canvas.size
        super.init(frame: .zero)
        delegate = self; backgroundColor = .secondarySystemBackground
        canvas.frame = CGRect(origin: .zero,size: pageSize)
        canvas.configure(page: page,assets: assets,warm: false)
        addSubview(canvas); contentSize = pageSize
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    func configure(page: NotePage, assets: URL) {
        let size = page.canvas.size
        if pageSize != size {
            pageSize = size
            setZoomScale(minimumZoomScale, animated: false)
            canvas.bounds.size = size
            contentSize = canvas.frame.size
            previousSize = .zero
            setNeedsLayout()
        }
        canvas.configure(page: page, assets: assets, warm: false)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPage() }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if previousSize != bounds.size {
            previousSize = bounds.size
            let fit = min(bounds.width/pageSize.width,bounds.height/pageSize.height)
            minimumZoomScale = fit; maximumZoomScale = max(fit*8,1); zoomScale = fit
        }
        centerPage()
    }
    private func centerPage() {
        let inset = UIEdgeInsets(top: max(0,(bounds.height-contentSize.height)/2),
                                left: max(0,(bounds.width-contentSize.width)/2),bottom: 0,right: 0)
        if contentInset != inset { contentInset = inset }
    }
}
