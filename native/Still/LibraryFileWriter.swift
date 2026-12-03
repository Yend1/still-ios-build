import Foundation
import CryptoKit

/// Each library directory has one writer. Its serial queue owns the primary and
/// recovery files, while the UI actor owns requests and immutable value snapshots.
final class LibraryFileWriter {
    final class Session {
        fileprivate var revision: UInt64 = 0 // accessed only on the file queue
        @MainActor fileprivate var editGeneration: UInt64?
    }
    enum Failure: LocalizedError {
        case reopened
        var errorDescription: String? { "This library changed in another editor. Reopen it before saving." }
    }
    @MainActor private static let writers = NSMapTable<NSString, LibraryFileWriter>.strongToWeakObjects()
    @MainActor static func shared(for root: URL) -> LibraryFileWriter {
        let key = root.standardizedFileURL.resolvingSymlinksInPath().path as NSString
        if let writer = writers.object(forKey: key) { return writer }
        let writer = LibraryFileWriter(root: root)
        writers.setObject(writer, forKey: key)
        return writer
    }

    private struct Request {
        let id = UUID()
        let operation = BlockOperation()
        let state: LocalLibraryState
        let session: Session
        let completion: @MainActor (Result<Void, Error>) -> Void
    }

    private let queue: DispatchQueue
    private let file: URL
    private let previous: URL
    private var recoveredFromPrevious = false
    private var revision: UInt64 = 0
    private var lastSavedRequest: UUID?
    private var validatedPrimary: SHA256.Digest?
    @MainActor private var editGeneration: UInt64 = 0
    @MainActor private var pending: Request?
    @MainActor private var submittedID: UUID?

    init(root: URL, queue: DispatchQueue = DispatchQueue(label: "Still.library-files", qos: .utility)) {
        self.queue = queue
        file = root.appendingPathComponent("library.json")
        previous = root.appendingPathComponent("library.previous.json")
    }

    @MainActor private func flushBeforeOpening() throws {
        // Opening while an edit is debouncing must see that edit. If the
        // worker just finished it, skip a duplicate recovery-file rotation.
        if let request = pending {
            request.operation.cancel()
            pending = nil
            let result = Result<Void, Error> {
                try queue.sync {
                    if lastSavedRequest != request.id {
                        _ = try write(request.state, for: request.session, requestID: request.id)
                    }
                }
            }
            request.completion(result)
            try result.get()
        }
    }

    private func readFiles(for session: Session) throws -> (LocalLibraryState, recovered: Bool)? {
        session.revision = revision
        recoveredFromPrevious = false
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let state = try LocalLibraryState.decode(data)
            validatedPrimary = SHA256.hash(data: data)
            return (state, false)
        } catch LocalLibraryState.ReadError.unsupported {
            throw LocalLibraryState.ReadError.unsupported
        } catch {
            let state = try LocalLibraryState.decode(Data(contentsOf: previous))
            recoveredFromPrevious = true
            return (state, true)
        }
    }

    @MainActor func load(for session: Session) throws -> (LocalLibraryState, recovered: Bool)? {
        try flushBeforeOpening()
        let loaded = try queue.sync { try readFiles(for: session) }
        session.editGeneration = editGeneration
        return loaded
    }

    @MainActor func loadForLaunch(for session: Session) async throws -> (LocalLibraryState, recovered: Bool)? {
        try flushBeforeOpening()
        let generation = editGeneration
        let loaded: (LocalLibraryState, recovered: Bool)? = try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: .userInitiated) {
                continuation.resume(with: Result { try self.readFiles(for: session) })
            }
        }
        guard generation == editGeneration else { throw Failure.reopened }
        session.editGeneration = generation
        return loaded
    }

    @MainActor func canEdit(_ session: Session) -> Bool { session.editGeneration == editGeneration }

    @MainActor func expeditePendingSave(for session: Session) {
        if let request = pending, request.session === session { submit(request) }
    }

    @MainActor func schedule(_ state: LocalLibraryState, for session: Session, delay: TimeInterval = 0.35,
                             completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard session.editGeneration == editGeneration else { completion(.failure(Failure.reopened)); return }
        claimEdit(for: session)
        pending?.operation.cancel()
        let request = Request(state: state, session: session, completion: completion)
        pending = request
        if delay <= 0 { submit(request); return }
        let operation = request.operation
        // The delayed closure retains only the ticket; superseded snapshots
        // are released immediately, even if a previous disk write is slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak operation] in
            guard let operation, let current = self.pending,
                  current.operation === operation, !operation.isCancelled else { return }
            self.submit(current)
        }
    }

    @MainActor private func submit(_ request: Request) {
        guard submittedID != request.id else { return }
        submittedID = request.id
        let id = request.id, state = request.state, session = request.session, operation = request.operation
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result<Void, Error> {
                _ = try self.write(state, for: session, requestID: id, cancelled: { operation.isCancelled })
            }
            DispatchQueue.main.async {
                guard let current = self.pending, current.id == id, !operation.isCancelled else { return }
                self.pending = nil
                current.completion(result)
            }
        }
        queue.async { operation.start() }
    }

    @MainActor func cancelAndWait(for session: Session) {
        if pending?.session === session {
            pending?.operation.cancel()
            pending = nil
            // A staging caller may delete this directory as soon as we return.
            queue.sync {}
        }
    }

    @MainActor func saveNow(_ state: LocalLibraryState, for session: Session) throws -> LocalLibraryState {
        guard session.editGeneration == editGeneration else { throw Failure.reopened }
        let saved = try queue.sync { try write(state, for: session) }
        // An unsuccessful staged import leaves the prior autosave intact.
        pending?.operation.cancel()
        pending = nil
        claimEdit(for: session)
        return saved
    }

    // Two readers may open the same snapshot. The first edit owns that
    // generation, including the interval before its disk write begins.
    @MainActor private func claimEdit(for session: Session) {
        editGeneration &+= 1
        session.editGeneration = editGeneration
    }

    private func write(_ state: LocalLibraryState, for session: Session, requestID: UUID? = nil,
                       cancelled: () -> Bool = { false }) throws -> LocalLibraryState {
        guard session.revision == revision else { throw Failure.reopened }
        guard !cancelled() else { throw CancellationError() }
        var normalized = state
        try normalized.library.prepareFolders()
        let data = try JSONEncoder().encode(normalized)
        guard !cancelled() else { throw CancellationError() }
        var validPrevious: Data?
        if !recoveredFromPrevious && FileManager.default.fileExists(atPath: file.path) {
            let old = try Data(contentsOf: file, options: .mappedIfSafe)
            // Keep recovery protection if another process changed the file. A byte-for-byte
            // match to our validated primary doesn't need a second decode of every stroke.
            if validatedPrimary != SHA256.hash(data: old) { _ = try LocalLibraryState.decode(old) }
            validPrevious = old
        }
        guard !cancelled() else { throw CancellationError() }
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try validPrevious?.write(to: previous, options: options)
        try data.write(to: file, options: options)
        validatedPrimary = SHA256.hash(data: data)
        recoveredFromPrevious = false
        revision &+= 1
        session.revision = revision
        lastSavedRequest = requestID
        return normalized
    }
}
