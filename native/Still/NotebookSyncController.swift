import Foundation
import Combine

@MainActor final class NotebookSyncController: ObservableObject {
    private struct Settings: Codable {
        var version = 1
        var deviceID = UUID()
        var connection: SyncConnection?
    }
    @Published private(set) var connection: SyncConnection?
    @Published private(set) var isBusy = false
    @Published private(set) var status = "Choose a folder to sync your notebooks."
    @Published var review: SyncReview?
    @Published var error: String?
    private weak var store: NotebookStore?
    private let worker: SyncWorker
    private let settingsFile: URL
    private let historyRoot: URL
    private var settings = Settings()
    private var loadedSafely = true
    private var job: Task<Void, Never>?
    private var cancellation: SyncCancellation?
    private var operationID: UUID?

    init(store: NotebookStore) {
        self.store = store
        historyRoot = store.root.appendingPathComponent("SyncHistory", isDirectory: true)
        worker = SyncWorker(historyRoot: historyRoot)
        settingsFile = store.root.appendingPathComponent("sync-connection.json")
        if FileManager.default.fileExists(atPath: settingsFile.path) {
            do {
                let values = try settingsFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size < 2 * 1024 * 1024 else { throw SyncHistory.Failure.invalid }
                let saved = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsFile))
                guard saved.version == 1 else { throw SyncHistory.Failure.invalid }
                try saved.connection?.validate()
                settings = saved; connection = saved.connection
                if connection != nil { status = "Ready to sync." }
            } catch {
                loadedSafely = false
                self.error = "The saved sync connection could not be opened. Your notebooks and connection file were preserved. \(error.localizedDescription)"
            }
        }
    }

    @discardableResult func connect(_ url: URL, creating: Bool) -> Task<Void, Never>? {
        guard !isBusy, loadedSafely, let store else { return nil }
        if creating && store.syncCheckpoint != nil {
            error = "Choose your existing Still sync folder to reconnect this library. Moving it to a different sync space needs a separate migration."
            return nil
        }
        let (id, stop) = begin("Opening the folder…")
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.finish(id) }
            do {
                let value = try await worker.connect(url, creating: creating, cancellation: stop)
                try Task.checkCancellation(); try stop.check()
                guard store.syncCheckpoint == nil || store.syncCheckpoint?.spaceID == value.spaceID else { throw NotebookStore.SyncError.wrongSpace }
                var next = settings; next.connection = value
                try persist(next)
                connection = value; settings = next; review = nil
                status = "Folder connected. Tap Sync now when you’re ready."
            } catch { handle(error) }
        }
        return job
    }

    @discardableResult func syncNow(approvedHeads: [String]? = nil) -> Task<Void, Never>? {
        guard !isBusy, loadedSafely, let store, let connection else { return nil }
        let capture: NotebookStore.SyncCapture
        do { capture = try store.captureForSync(spaceID: connection.spaceID) }
        catch { self.error = error.localizedDescription; return nil }
        review = nil
        let (id, stop) = begin("Preparing to sync…")
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.finish(id) }
            do {
                let plan = try await worker.plan(capture: capture, connection: connection, deviceID: settings.deviceID,
                    approvedHeads: approvedHeads, cancellation: stop) { [weak self] message in
                        Task { @MainActor in
                            guard let self, self.operationID == id else { return }
                            self.status = message
                        }
                    }
                try Task.checkCancellation(); try stop.check()
                switch plan {
                case .review(let value): review = value; status = "Review the other versions to continue."
                case .ready(let prepared, let head):
                    try store.validatePreparedSync(prepared)
                    status = "Preparing verified notebook files…"
                    let staged = try await worker.stage(head, prepared: prepared, cancellation: stop)
                    defer { staged.discard() }
                    try Task.checkCancellation(); try stop.check()
                    try store.validatePreparedSync(prepared)
                    status = "Sending verified notebook files…"
                    try await worker.publish(head, connection: connection, cancellation: stop)
                    try Task.checkCancellation(); try stop.check()
                    // The final local commit stays atomic on the store's actor.
                    // No provider/network access occurs in this critical section.
                    try store.applyStagedSync(staged)
                    var next = settings
                    next.connection?.lastSynced = Date()
                    status = "Notebooks synced."
                    do { try persist(next); settings = next; self.connection = next.connection }
                    catch { self.error = "Notebooks synced, but the connection status could not be saved. \(error.localizedDescription)" }
                }
            } catch { handle(error) }
        }
        return job
    }

    func cancel() { status = "Stopping sync…"; job?.cancel(); cancellation?.cancel() }

    func preview(_ version: SyncReview.PageVersion) async throws -> SyncReviewPreview {
        try await worker.preview(version)
    }

    func disconnect() {
        guard !isBusy, loadedSafely else { return }
        do {
            var next = settings; next.connection = nil
            try persist(next); settings = next; connection = nil; review = nil
            status = "Disconnected. Your notebooks and shared folder are unchanged."
        } catch { self.error = error.localizedDescription }
    }

    private func begin(_ message: String) -> (UUID, SyncCancellation) {
        let id = UUID(), stop = SyncCancellation()
        operationID = id; cancellation = stop; isBusy = true; error = nil; status = message
        return (id, stop)
    }
    private func finish(_ id: UUID) {
        guard operationID == id else { return }
        operationID = nil; cancellation = nil; job = nil; isBusy = false
    }
    private func handle(_ failure: Error) {
        if failure is CancellationError { status = "Sync stopped. Your saved notebooks are unchanged." }
        else { status = "Sync needs attention."; error = failure.localizedDescription }
    }
    private func persist(_ value: Settings) throws {
        guard loadedSafely else { throw SyncHistory.Failure.invalid }
        try JSONEncoder().encode(value).write(to: settingsFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
