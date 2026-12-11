import Foundation
import SwiftUI
import PencilKit
import PDFKit
import ImageIO

@MainActor
final class NotebookStore: ObservableObject {
    @Published var library = Library()
    @Published var placementHistory = PlacementHistory()
    @Published var error: String?
    @Published private(set) var saveStatus = "Saved on this device"
    @Published private(set) var syncCheckpoint: SyncCheckpoint?
    @Published private(set) var isLoading: Bool
    let root: URL
    lazy var syncController = NotebookSyncController(store: self)
    private var recognitionTasks: [UUID: Task<Void, Never>] = [:]
    private let recoveryIndex = RecoveryArchiveIndex { RecoveryArchiveHeader<RemarkablePackage.Document>.read(at: $0)?.id }
    let handwritingRecognition = HandwritingRecognition()
    private var loadedSafely = true
    private let seedIfMissing: Bool
    private var launchReadStarted = false
    private let fileWriter: LibraryFileWriter
    private let fileSession = LibraryFileWriter.Session()
    var assets: URL { root.appendingPathComponent("Assets", isDirectory: true) }

    init(root: URL? = nil, seed: Bool = true, deferLoading: Bool = false) {
        let location = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Still", isDirectory: true)
        self.root = location
        seedIfMissing = seed
        isLoading = deferLoading
        loadedSafely = !deferLoading
        fileWriter = LibraryFileWriter.shared(for: location)
        if deferLoading { return }
        do {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try installLoadedState(fileWriter.load(for: fileSession))
        } catch { reportReadFailure(error) }
    }

    func loadForLaunch() async {
        guard isLoading, !launchReadStarted else { return }
        launchReadStarted = true
        defer { isLoading = false }
        do {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let state = try await fileWriter.loadForLaunch(for: fileSession)
            loadedSafely = true
            try installLoadedState(state)
        } catch { reportReadFailure(error) }
    }

    private func installLoadedState(_ state: (LocalLibraryState, recovered: Bool)?) throws {
        if let (saved, recovered) = state {
            // The file reader already validated and normalized every page.
            library = saved.library; syncCheckpoint = saved.checkpoint
            if recovered { self.error = "Recovered the previous saved library. Export a backup now." }
        } else if seedIfMissing {
            library = Library(notebooks: [], folders: [], folderNodes: [])
            saveNow()
        } else {
            try library.prepareFolders()
        }
        let unifiedFolders = try library.unifyImportedFolders()
        var cleanedTitle = false
        for index in library.notebooks.indices {
            let book = library.notebooks[index]
            guard book.title.hasSuffix(" (restored)"), let name = book.sourceArchive,
                  let document = RecoveryArchiveHeader<RemarkablePackage.Document>.read(at: assets.appendingPathComponent(name)) else { continue }
            var clean = book.title
            while clean != document.name && clean.hasSuffix(" (restored)") { clean.removeLast(" (restored)".count) }
            if clean == document.name && clean != book.title {
                library.notebooks[index].title = clean; cleanedTitle = true
            }
        }
        if unifiedFolders || cleanedTitle { scheduleSave() }
    }

    private func reportReadFailure(_ error: Error) {
        loadedSafely = false
        self.error = "Your library could not be opened. Existing files were preserved. \(error.localizedDescription)"
    }

    /// Apply all matching local supplements. Each uses the current notebook after
    /// the preceding commit, including any new writing or already recovered pages.
    func recoverOriginalInkIfAvailable(_ id: UUID, directory: URL? = nil) async throws -> [UUID: UUID] {
        guard let archive = notebook(id)?.sourceArchive else { return [:] }
        func outstandingIndices() -> Set<Int> {
            guard let current = notebook(id), current.sourceArchive == archive, current.deletedAt == nil else { return [] }
            return Set(current.pages.compactMap { page in
                page.originalTemplateVisible == nil && page.background == nil && page.imageBackground == nil ? page.pdf?.index : nil
            })
        }
        guard !outstandingIndices().isEmpty,
              let folder = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Original Layer Recovery") else { return [:] }
        let source = assets.appendingPathComponent(archive)
        let packages = try await recoveryIndex.packages(in: folder, for: source)
        var preferred: [UUID: UUID] = [:]
        var failedAppearance = Set<Int>()
        for file in packages {
            try Task.checkCancellation()
            if outstandingIndices().isEmpty { break }
            let candidate = try? await recoveryIndex.readRequest(at: file)
            try Task.checkCancellation()
            // Edits, another recovery, or a library replacement can run during the read.
            let outstanding = outstandingIndices()
            if outstanding.isEmpty { break }
            guard let request = candidate, request.canTranslate,
                  !outstanding.isDisjoint(with: request.translatedPageIndices) else { continue }
            let staged: RemarkableNotebookUpgradeStage
            do { staged = try await stageRemarkableUpgrade(id, request: request, translating: true) }
            catch RemarkableNotebookUpgrade.Failure.noEligiblePages { continue }
            catch RemarkableNotebookUpgrade.Failure.combinedPages { continue }
            catch RemarkableNotebookUpgrade.Failure.editableRecoveryNeeded { continue }
            catch RemarkableNotebookUpgrade.Failure.sourceMismatch { continue }
            catch RemarkableNotebookUpgradeStage.Failure.appearance {
                failedAppearance.formUnion(outstanding.intersection(request.translatedPageIndices))
                continue
            }
            defer { staged.discard() }
            try Task.checkCancellation()
            let translated = Set(staged.plan.translatedPageIDs)
            guard !translated.isEmpty else { continue }
            try applyRemarkableUpgrade(staged)
            for (index, page) in staged.plan.after.pages.enumerated() where translated.contains(page.id) {
                let writable = staged.plan.recoveredLayers(on: index).filter { $0.visible && !$0.locked && !$0.isEmpty }
                if writable.count == 1 { preferred[page.id] = writable[0].id }
            }
        }
        if !failedAppearance.isDisjoint(with: outstandingIndices()) {
            throw RemarkableNotebookUpgradeStage.Failure.appearance
        }
        return preferred
    }

    func notebook(_ id: UUID) -> Notebook? { library.notebooks.first { $0.id == id } }

    func rememberToolWidth(_ tool: InkTool, value: Double) {
        guard tool != .lasso, value.isFinite else { return }
        let width = InkTool.validWidthSetting(value)
        guard library.preferences.toolWidths?[tool.rawValue] != width else { return }
        var values = library.preferences.toolWidths ?? [:]
        values[tool.rawValue] = width
        library.preferences.toolWidths = values
        scheduleSave()
    }

    func rememberToolDensity(_ tool: InkTool, value: Double) {
        guard tool.supportsInkDensity, value.isFinite else { return }
        let density = InkTool.validDensitySetting(value)
        guard library.preferences.toolDensities?[tool.rawValue] != density else { return }
        var values = library.preferences.toolDensities ?? [:]
        values[tool.rawValue] = density
        library.preferences.toolDensities = values
        scheduleSave()
    }

    func rememberPage(_ id: UUID, index: Int) {
        guard let position = library.notebooks.firstIndex(where: { $0.id == id }), library.notebooks[position].pages.indices.contains(index) else { return }
        guard library.notebooks[position].lastPage != index else { return }
        library.notebooks[position].lastPage = index
        scheduleSave()
    }

    func recordNotebookOpened(_ id: UUID) {
        guard let position = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        library.notebooks[position].lastOpenedAt = Date()
        scheduleSave()
    }

    func edit(_ id: UUID, _ change: (inout Notebook) -> Void) {
        guard let i = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        change(&library.notebooks[i])
        library.notebooks[i].modifiedAt = Date()
        scheduleSave()
    }

    func editPage(_ book: UUID, _ page: UUID, _ change: (inout NotePage) -> Void) {
        edit(book) { note in
            guard let index = note.pages.firstIndex(where: { $0.id == page }) else { return }
            change(&note.pages[index])
        }
    }

    @discardableResult func create(title: String, paper: Paper = .ruled, color: String = "#697560", folder: String? = nil, coverDesign: NotebookCoverDesign? = nil, coverPage: NotebookCoverPage? = nil) -> UUID {
        var note = Notebook(title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled notebook" : title, color: color, folder: folder)
        note.coverDesign = coverDesign
        note.coverPage = coverPage
        note.folderID = folder.flatMap { addFolder($0) }
        note.folder = note.folderID.map { library.folderPath($0) }
        note.pages = [.devicePaper(paper)]
        library.notebooks.insert(note, at: 0)
        scheduleSave()
        return note.id
    }

    func duplicate(_ id: UUID) {
        guard var note = notebook(id) else { return }
        note.renewIdentity(); note.title += " copy"; note.deletedAt = nil; note.modifiedAt = Date()
        library.notebooks.insert(note, at: 0); scheduleSave()
    }

    func scheduleSave(immediately: Bool = false) {
        guard loadedSafely else { return }
        if saveStatus != "Saving…" { saveStatus = "Saving…" }
        // Assign missing legacy IDs once. Modern edits hand off only a
        // copy-on-write snapshot; full validation and encoding run on the writer.
        if library.folderNodes == nil || library.version != Library.currentVersion {
            do { try library.prepareFolders() }
            catch { reportSaveFailure(error); return }
        }
        let snapshot = LocalLibraryState(library: library, checkpoint: syncCheckpoint)
        fileWriter.schedule(snapshot, for: fileSession, delay: immediately ? 0 : 0.35) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: self.saveStatus = "Saved on this device"
            case .failure(let error): self.reportSaveFailure(error)
            }
        }
    }

    /// Normal navigation shares the editor's value snapshot. The serial writer
    /// finishes it without holding the UI thread during the screen transition.
    func flushNavigationEdits() {
        fileWriter.expeditePendingSave(for: fileSession)
    }

    func requireWritableLibrary() throws {
        guard loadedSafely else { throw StoreError.invalidBackup }
        guard fileWriter.canEdit(fileSession) else { throw LibraryFileWriter.Failure.reopened }
        if saveStatus == "Save failed", !saveNow() { throw CocoaError(.fileWriteUnknown) }
    }

    @discardableResult func saveNow() -> Bool {
        guard loadedSafely else { return false }
        do {
            let state = LocalLibraryState(library: library, checkpoint: syncCheckpoint)
            library = try fileWriter.saveNow(state, for: fileSession).library
            saveStatus = "Saved on this device"
            return true
        } catch { reportSaveFailure(error); return false }
    }

    private func reportSaveFailure(_ failure: Error) {
        saveStatus = "Save failed"
        error = "Could not save: \(failure.localizedDescription). Please export a backup."
    }

    private func persistLibrary(_ value: Library) throws {
        try persistState(LocalLibraryState(library: value, checkpoint: syncCheckpoint))
    }

    /// Commit queue state, remaining pages and retained originals together, before notifying editors.
    func commitShredderLibrary(_ candidate: Library) throws {
        guard loadedSafely else { throw StoreError.invalidBackup }
        let saved = try fileWriter.saveNow(LocalLibraryState(library: candidate, checkpoint: syncCheckpoint), for: fileSession)
        library = saved.library
        saveStatus = "Saved on this device"
    }

    private func persistState(_ state: LocalLibraryState) throws {
        _ = try fileWriter.saveNow(state, for: fileSession)
    }

    func cancelPendingSave() {
        fileWriter.cancelAndWait(for: fileSession)
    }

    struct PreparedSync {
        let revisionID: String
        let spaceID: UUID
        fileprivate let stateToken: String
        fileprivate init(revisionID: String, spaceID: UUID, stateToken: String) {
            self.revisionID = revisionID; self.spaceID = spaceID; self.stateToken = stateToken
        }
    }
    struct SyncCapture {
        fileprivate let library: Library
        fileprivate let checkpoint: SyncCheckpoint?
        fileprivate let assets: URL
        fileprivate let spaceID: UUID
        fileprivate let stateToken: String
    }
    struct StagedSync {
        fileprivate let prepared: PreparedSync
        fileprivate let library: Library
        fileprivate let checkpoint: SyncCheckpoint
        fileprivate let root: URL
        fileprivate let files: SyncAssetStage
        func discard() { files.discard() }
    }
    enum SyncError: LocalizedError {
        case changed, wrongSpace, unsafeReplacement
        var errorDescription: String? {
            switch self {
            case .changed: return "Your notebooks changed while syncing. Sync again to include the latest edits."
            case .wrongSpace: return "This library belongs to a different sync connection."
            case .unsafeReplacement: return "The sync result does not preserve the current library. Both versions are retained for review."
            }
        }
    }

    /// Captures current edits into verified history without advancing the applied
    /// checkpoint. The returned token cannot be constructed by another component.
    func prepareForSync(history: SyncHistory, spaceID: UUID, deviceID: UUID) throws -> PreparedSync {
        try Self.prepareCapturedSync(captureForSync(spaceID: spaceID), history: history, deviceID: deviceID)
    }

    /// Capture a value copy on the UI actor. Asset reads and hash/format validation
    /// can run on the worker without accessing the mutable live store.
    func captureForSync(spaceID: UUID) throws -> SyncCapture {
        guard loadedSafely else { throw StoreError.invalidBackup }
        guard syncCheckpoint == nil || syncCheckpoint?.spaceID == spaceID else { throw SyncError.wrongSpace }
        guard saveNow() else { throw StoreError.invalidBackup }
        return SyncCapture(library: library, checkpoint: syncCheckpoint, assets: assets, spaceID: spaceID, stateToken: try syncStateToken())
    }

    nonisolated static func prepareCapturedSync(_ capture: SyncCapture, history: SyncHistory, deviceID: UUID) throws -> PreparedSync {
        try Task.checkCancellation()
        var snapshot = capture.library
        try snapshot.prepareFolders()
        var files: [String: Data] = [:]
        for name in snapshot.referencedAssetNames {
            try Task.checkCancellation()
            guard URL(fileURLWithPath: name).lastPathComponent == name, !name.contains("\\") else { throw StoreError.invalidBackup }
            let url = capture.assets.appendingPathComponent(name)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0, size <= SyncSnapshot.maximumAssetBytes else { throw StoreError.invalidBackup }
            files[name] = try Data(contentsOf: url)
        }
        let parent = capture.checkpoint?.snapshotID
        let previous = try parent.map { try history.snapshot($0) }
        let generation = previous?.manifest.sequence ?? 0
        guard generation < UInt64.max else { throw SyncError.unsafeReplacement }
        let prepared = try SyncSnapshot.prepare(library: snapshot, assets: files, deviceID: deviceID,
            sequence: generation + 1, parentSnapshot: parent)
        if let previous {
            let proposed = try SyncSnapshot.readManifest(prepared.manifestData, expectedID: prepared.id)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            if proposed.assets == previous.manifest.assets,
               try encoder.encode(proposed.library) == encoder.encode(previous.manifest.library) {
                return PreparedSync(revisionID: previous.id, spaceID: capture.spaceID, stateToken: capture.stateToken)
            }
        }
        try history.append(prepared)
        return PreparedSync(revisionID: prepared.id, spaceID: capture.spaceID, stateToken: capture.stateToken)
    }

    func validatePreparedSync(_ prepared: PreparedSync) throws {
        guard loadedSafely else { throw StoreError.invalidBackup }
        guard prepared.stateToken == (try syncStateToken()) else { throw SyncError.changed }
        guard syncCheckpoint == nil || syncCheckpoint?.spaceID == prepared.spaceID else { throw SyncError.wrongSpace }
    }

    /// Synchronous entry point for local callers. The interactive sync controller
    /// instead stages on its worker and calls applyStagedSync on this actor.
    func applySyncRevision(_ id: String, prepared: PreparedSync, history: SyncHistory) throws {
        try validatePreparedSync(prepared)
        let staged = try Self.stageSyncRevision(id, prepared: prepared, history: history, root: root, cancellation: SyncCancellation())
        defer { staged.discard() }
        try applyStagedSync(staged)
    }

    /// Ancestry, library validation, original-file reads and payload writes all
    /// happen before the short store commit, without reaching into live state.
    nonisolated static func stageSyncRevision(_ id: String, prepared: PreparedSync, history: SyncHistory,
                                             root: URL, cancellation: SyncCancellation,
                                             progress: @Sendable () -> Void = {}) throws -> StagedSync {
        try cancellation.check(); try Task.checkCancellation()
        guard try history.commonBase(local: prepared.revisionID, remote: id) == prepared.revisionID else { throw SyncError.unsafeReplacement }
        let incoming = try history.snapshot(id)
        let captured = try history.snapshot(prepared.revisionID)
        let candidate = incoming.manifest.library
        guard Set(captured.manifest.library.notebooks.map(\.id)).isSubset(of: Set(candidate.notebooks.map(\.id))),
              Set(captured.manifest.library.notebookFolders.map(\.id)).isSubset(of: Set(candidate.notebookFolders.map(\.id))),
              Set(captured.manifest.library.sourceArchives ?? []).isSubset(of: Set(candidate.sourceArchives ?? [])) else { throw SyncError.unsafeReplacement }
        let files = try SyncAssetStage(files: incoming.assets, root: root, cancellation: cancellation, progress: progress)
        return StagedSync(prepared: prepared, library: candidate,
                          checkpoint: SyncCheckpoint(spaceID: prepared.spaceID, snapshotID: id), root: root, files: files)
    }

    func applyStagedSync(_ staged: StagedSync) throws {
        defer { staged.discard() }
        try validatePreparedSync(staged.prepared)
        guard staged.root.standardizedFileURL == root.standardizedFileURL else { throw SyncError.unsafeReplacement }
        var candidate = staged.library
        candidate.preferences = library.preferences
        let oldBooks = Dictionary(library.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in candidate.notebooks.indices {
            guard let old = oldBooks[candidate.notebooks[index].id] else { continue }
            let active = old.pages.indices.contains(old.lastPage) ? old.pages[old.lastPage].id : nil
            candidate.notebooks[index].lastPage = active.flatMap { page in candidate.notebooks[index].pages.firstIndex { $0.id == page } } ??
                min(max(old.lastPage, 0), candidate.notebooks[index].pages.count - 1)
            candidate.notebooks[index].lastOpenedAt = old.lastOpenedAt
        }
        try candidate.unifyImportedFolders()
        let checkpoint = staged.checkpoint
        try staged.files.commit { try persistState(LocalLibraryState(library: candidate, checkpoint: checkpoint)) }
        cancelPendingSave()
        for task in recognitionTasks.values { task.cancel() }; recognitionTasks.removeAll()
        library = candidate; syncCheckpoint = checkpoint; placementHistory = PlacementHistory()
        saveStatus = "Saved on this device"
    }

    private func syncStateToken() throws -> String {
        var content = library
        content.preferences = Preferences()
        for index in content.notebooks.indices {
            content.notebooks[index].lastPage = 0
            content.notebooks[index].lastOpenedAt = nil
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return TransferFile.hash(try encoder.encode(LocalLibraryState(library: content, checkpoint: syncCheckpoint)))
    }

    /// Prepare and render a review of one existing notebook. Applying it is a
    /// separate synchronous operation, so edits made during review can be kept.
    func stageRemarkableUpgrade(_ id: UUID, request: RemarkableImportRequest,
                                translating: Bool, progress: (Int,Int) -> Void = { _,_ in }) async throws -> RemarkableNotebookUpgradeStage {
        guard loadedSafely, let book = notebook(id) else { throw StoreError.invalidBackup }
        let plan = try RemarkableNotebookUpgrade.prepare(book: book,request: request,translating: translating) {
            try RemarkableNotebookUpgradeStage.readAsset($0,assets: self.assets)
        }
        return try await RemarkableNotebookUpgradeStage.prepare(plan: plan,root: root,progress: progress)
    }

    func applyRemarkableUpgrade(_ staged: RemarkableNotebookUpgradeStage) throws {
        defer { staged.discard() }
        guard loadedSafely else { throw StoreError.invalidBackup }
        guard staged.root.standardizedFileURL == root.standardizedFileURL else {
            throw RemarkableNotebookUpgradeStage.Failure.differentStore
        }
        guard let index = library.notebooks.firstIndex(where: { $0.id == staged.plan.before.id }),
              try staged.plan.matchesCurrent(library.notebooks[index],readAsset: {
                  try RemarkableNotebookUpgradeStage.readAsset($0,assets: self.assets)
              }) else { throw RemarkableNotebookUpgradeStage.Failure.changed }
        var candidate = library
        candidate.notebooks[index] = staged.plan.after
        candidate.notebooks[index].modifiedAt = Date()
        // No suspension between the freshness check and commit. New assets are
        // rolled back if persistence fails; old files and notebooks stay intact.
        try staged.commit { try persistLibrary(candidate) }
        cancelPendingSave()
        for pageID in staged.plan.changedPageIDs {
            recognitionTasks[pageID]?.cancel(); recognitionTasks[pageID] = nil
        }
        library = candidate; saveStatus = "Saved on this device"
    }

    /// The transfer has already been decoded and validated in an isolated store.
    /// Copy and verify its files, then atomically persist one complete library.
    @discardableResult func installStagedLibrary(_ staged: StagedRemarkableLibrary) throws -> [UUID] {
        guard loadedSafely, Set(staged.files.keys) == staged.library.referencedAssetNames else { throw StoreError.invalidBackup }
        var incoming = staged.library, candidate = library
        try incoming.prepareFolders(); try candidate.prepareFolders()
        let folders = try candidate.mergeFolders(from: incoming)
        var assetsMap: [String: String] = [:], written: [URL] = []
        var committed = false
        defer { if !committed { for url in written { try? FileManager.default.removeItem(at: url) } } }
        for (name, expected) in staged.files {
            guard URL(fileURLWithPath: name).lastPathComponent == name, !name.contains("\\") else { throw StoreError.invalidBackup }
            let source = staged.assets.appendingPathComponent(name)
            let sourceValues = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else { throw RemarkableLibraryError.changed }
            let targetName = "\(UUID().uuidString).\(source.pathExtension)"
            let destination = assets.appendingPathComponent(targetName)
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw StoreError.invalidBackup }
            written.append(destination)
            try FileManager.default.copyItem(at: source, to: destination)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
            let destinationValues = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard destinationValues.isRegularFile == true, destinationValues.isSymbolicLink != true else { throw RemarkableLibraryError.changed }
            let copied = try TransferFile.measure(destination)
            guard copied.byteCount == expected.byteCount, copied.sha256 == expected.sha256 else { throw RemarkableLibraryError.changed }
            assetsMap[name] = targetName
        }
        var ids: [UUID] = []
        let notebookCopies = Notebook.copiesForImport(incoming.notebooks)
        for var book in notebookCopies {
            if let folder = book.folderID { guard let mapped = folders[folder] else { throw FolderError.invalid }; book.folderID = mapped }
            if let name = book.sourceArchive { book.sourceArchive = assetsMap[name] }
            try book.remapCover(assetsMap)
            for index in book.pages.indices {
                try book.pages[index].remapAssets(assetsMap)
            }
            ids.append(book.id); candidate.notebooks.append(book)
        }
        try candidate.importShredder(from: incoming, copies: notebookCopies, assets: assetsMap)
        if let originals = incoming.sourceArchives { candidate.sourceArchives = (candidate.sourceArchives ?? []) + originals.compactMap { assetsMap[$0] } }
        try candidate.unifyImportedFolders()
        candidate.refreshFolderLabels()
        try persistLibrary(candidate)
        cancelPendingSave(); library = candidate; saveStatus = "Saved on this device"
        committed = true
        return ids
    }

    func backup() throws -> URL {
        try Self.writeBackup(library, assets: assets)
    }

    func exportBackup() async throws -> URL {
        let snapshot = library
        let directory = assets
        return try await Task.detached(priority: .userInitiated) {
            try Self.writeBackup(snapshot, assets: directory)
        }.value
    }

    private nonisolated static func writeBackup(_ library: Library, assets: URL) throws -> URL {
        var all: [String: Data] = [:]
        let referencedAssets = library.referencedAssetNames
        for name in Set(referencedAssets) {
            all[name] = try Data(contentsOf: assets.appendingPathComponent(name))
        }
        var snapshot = library
        try snapshot.prepareFolders()
        let archive = PortableBackup(library: snapshot, assets: all)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Still-\(UUID().uuidString).stillbackup")
        try JSONEncoder().encode(archive).write(to: url, options: .atomic)
        return url
    }

    nonisolated private static func readBackup(_ url: URL) throws -> PortableBackup {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var decoded: Result<PortableBackup, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            decoded = Result { try StillBackupDecoder.decode(Data(contentsOf: readable, options: .mappedIfSafe)) }
        }
        if let coordinationError { throw coordinationError }
        guard let decoded else { throw StoreError.invalidBackup }
        return try decoded.get()
    }

    func restore(_ url: URL) throws {
        _ = try installBackup(Self.readBackup(url), titleSuffix: "")
    }

    func restoreNotebookBackup(from url: URL) async throws -> Int {
        let backup = try await Task.detached(priority: .userInitiated) { try Self.readBackup(url) }.value
        return try installBackup(backup, titleSuffix: "").count
    }

    @discardableResult func installBackup(_ backup: PortableBackup, titleSuffix: String) throws -> [UUID] {
        guard loadedSafely else { throw StoreError.invalidBackup }
        let incoming = try Self.validatedBackupLibrary(backup)
        var stagedLibrary = library
        try stagedLibrary.prepareFolders()
        let folderMapping = try stagedLibrary.mergeFolders(from: incoming, mergeLegacyNames: backup.library.folderNodes == nil)
        var mapping: [String: String] = [:], createdFiles: [URL] = []
        var committed = false
        defer { if !committed { for file in createdFiles { try? FileManager.default.removeItem(at: file) } } }
        for (name, data) in backup.assets {
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            let target = "\(UUID().uuidString).\(["epub", "png", "jpg", "webp", "pdf", "stillbackup", "stillremarkable", "stilllibraryrecord", "rmdoc", "stillattachment"].contains(ext) ? ext : "bin")"
            let destination = assets.appendingPathComponent(target)
            try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            createdFiles.append(destination)
            mapping[name] = target
        }
        var additions: [Notebook] = []
        for var book in Notebook.copiesForImport(incoming.notebooks) {
            // Import as new notebooks: restoring never overwrites current work.
            book.title += titleSuffix; book.lastPage = min(max(0, book.lastPage), book.pages.count - 1)
            if let folder = book.folderID {
                guard let mapped = folderMapping[folder] else { throw FolderError.invalid }
                book.folderID = mapped
            }
            if let name = book.sourceArchive { book.sourceArchive = mapping[name] }
            try book.remapCover(mapping)
            for i in book.pages.indices {
                try book.pages[i].remapAssets(mapping)
            }
            additions.append(book)
        }
        stagedLibrary.notebooks.append(contentsOf: additions)
        try stagedLibrary.importShredder(from: incoming, copies: additions, assets: mapping)
        if let archives = incoming.sourceArchives {
            stagedLibrary.sourceArchives = (stagedLibrary.sourceArchives ?? []) + archives.compactMap { mapping[$0] }
        }
        try stagedLibrary.unifyImportedFolders()
        stagedLibrary.refreshFolderLabels()
        library = stagedLibrary
        committed = true
        scheduleSave()
        return additions.map(\.id)
    }

    func scheduleRecognition(bookID: UUID, pageID: UUID) {
        recognitionTasks[pageID]?.cancel()
        recognitionTasks[pageID] = Task(priority: .utility) { [weak self] in
            // A newer job can replace this one while Vision is running.
            // A canceled job must never remove that replacement's handle.
            defer { if !Task.isCancelled { self?.recognitionTasks[pageID] = nil } }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, let book = self.notebook(bookID), book.deletedAt == nil,
                      let page = book.pages.first(where: { $0.id == pageID }) else { return }
                let text = try await self.handwritingRecognition.text(page: page, assets: self.assets)
                try Task.checkCancellation()
                self.applyRecognition(text, bookID: bookID, pageID: pageID, revision: page.inkRevision)
            } catch { /* Background indexing can be retried with Recognize handwriting. */ }
        }
    }

    @discardableResult func applyRecognition(_ text: String, bookID: UUID, pageID: UUID, revision: Int) -> Bool {
        guard let book = library.notebooks.firstIndex(where: { $0.id == bookID && $0.deletedAt == nil }),
              let page = library.notebooks[book].pages.firstIndex(where: { $0.id == pageID }),
              library.notebooks[book].pages[page].inkRevision == revision else { return false }
        // Indexing does not change the notebook's last edited date. Avoid a
        // SwiftUI update and a disk save when the index already matches.
        if library.notebooks[book].pages[page].recognizedText != text {
            library.notebooks[book].pages[page].recognizedText = text
            scheduleSave()
        }
        return true
    }

    func importPDF(_ url: URL) throws -> UUID {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size > 0, size <= 100 * 1024 * 1024,
              let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0, document.pageCount <= 500 else { throw StoreError.invalidPDF }
        let filename = "\(UUID().uuidString).pdf"
        var pages: [NotePage] = []
        for i in 0..<document.pageCount {
            guard let pdf = document.page(at: i), let cg = pdf.pageRef,
                  let geometry = NotebookPDF.canvasGeometry(cg) else { throw StoreError.invalidPDF }
            var page = NotePage(paper: .blank); page.pdf = PDFPageReference(file: filename, index: i); page.sourceText = pdf.string
            page.geometry = geometry
            pages.append(page)
        }
        let outline = try NotebookPDF.navigation(in: document, pages: &pages)
        try Data(contentsOf: url, options: .mappedIfSafe).write(to: assets.appendingPathComponent(filename), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var book = Notebook(title: url.deletingPathExtension().lastPathComponent, color: "#4B6375")
        book.pages = pages; book.sourceArchive = filename; book.outline = outline.isEmpty ? nil : outline
        library.notebooks.insert(book, at: 0); scheduleSave(); return book.id
    }

    func setImageBackground(_ url: URL, bookID: UUID, pageID: UUID) throws {
        guard let book = notebook(bookID), let page = book.pages.first(where: { $0.id == pageID }) else { throw StoreError.invalidImage }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size > 0, size <= 25 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1536] as CFDictionary),
              let data = UIImage(cgImage: cg).pngData() else { throw StoreError.invalidImage }
        let name = "\(UUID().uuidString).png"
        try data.write(to: assets.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let replacesLegacyPhoto = book.hasLegacyImageBackground(on: page)
        editPage(bookID, pageID) {
            if replacesLegacyPhoto { $0.background = $0.geometry?.shredBackdrop?.file }
            $0.imageBackground = name
        }
    }

    func removeImageBackground(bookID: UUID, pageID: UUID) {
        guard let book = notebook(bookID), let page = book.pages.first(where: { $0.id == pageID }),
              book.hasRemovableBackground(on: page) else { return }
        editPage(bookID, pageID) {
            if $0.imageBackground != nil { $0.imageBackground = nil }
            else { $0.background = $0.geometry?.shredBackdrop?.file }
        }
    }

    enum StoreError: LocalizedError {
        case invalidBackup, invalidPDF, invalidImage
        var errorDescription: String? {
            switch self {
            case .invalidBackup: return "This backup is invalid or uses an unsupported version."
            case .invalidPDF: return "Choose an unlocked PDF smaller than 100 MB containing between 1 and 500 pages."
            case .invalidImage: return "Choose a readable photo or image smaller than 25 MB."
            }
        }
    }

}
