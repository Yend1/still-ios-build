import Foundation

struct SyncConnection: Codable {
    var spaceID: UUID
    var bookmark: Data
    var childFolder: String?
    var name: String
    var lastSynced: Date?

    func validate() throws {
        guard !bookmark.isEmpty, bookmark.count <= 1024 * 1024, name.utf8.count <= 1024 else { throw SyncHistory.Failure.invalid }
        if let childFolder {
            guard !childFolder.isEmpty, !childFolder.hasPrefix("."), !childFolder.contains("/"), !childFolder.contains("\\"),
                  URL(fileURLWithPath: childFolder).lastPathComponent == childFolder else { throw SyncHistory.Failure.invalid }
        }
    }
}

/// All provider coordination, historical asset reads and reconciliation run on
/// this worker actor, never by reaching into the mutable NotebookStore.
actor SyncWorker {
    enum AccessError: LocalizedError {
        case selectAgain
        var errorDescription: String? { "Please choose your sync folder again. Its saved access has expired or changed." }
    }
    enum Plan {
        case ready(NotebookStore.PreparedSync, String)
        case review(SyncReview)
    }
    let historyRoot: URL
    init(historyRoot: URL) { self.historyRoot = historyRoot }

    func connect(_ selected: URL, creating: Bool, cancellation: SyncCancellation) throws -> SyncConnection {
        try Task.checkCancellation(); try cancellation.check()
        let access = selected.startAccessingSecurityScopedResource()
        defer { if access { selected.stopAccessingSecurityScopedResource() } }
        let folder = try creating ? SyncFolder.create(in: selected, cancellation: cancellation) : SyncFolder.open(selected, cancellation: cancellation)
        let bookmark = try selected.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let connection = SyncConnection(spaceID: folder.spaceID, bookmark: bookmark,
            childFolder: creating ? folder.root.lastPathComponent : nil, name: folder.root.lastPathComponent)
        try connection.validate(); try cancellation.check(); try Task.checkCancellation()
        return connection
    }

    func plan(capture: NotebookStore.SyncCapture, connection: SyncConnection, deviceID: UUID,
              approvedHeads: [String]? = nil, cancellation: SyncCancellation,
              progress: @Sendable (String) -> Void = { _ in }) throws -> Plan {
        // Reclaim abandoned local staging before fetching any remote blobs, so
        // an interrupted attempt cannot consume the space required for a retry.
        _ = try SyncAssetStage.removeAbandoned(root: historyRoot.deletingLastPathComponent(), cancellation: cancellation)
        return try withFolder(connection, cancellation: cancellation) { folder in
            let history = try SyncHistory(root: historyRoot)
            progress("Reading the sync folder…")
            let heads = try folder.fetch(into: history, cancellation: cancellation)
            try cancellation.check(); try Task.checkCancellation()
            progress("Checking your notebook files…")
            let prepared = try NotebookStore.prepareCapturedSync(capture, history: history, deviceID: deviceID)
            func review(_ reason: String) throws -> Plan {
                return .review(try SyncReview.make(local: history.snapshot(prepared.revisionID), heads: heads, reason: reason) { head in
                    try cancellation.check(); try Task.checkCancellation()
                    return try history.snapshot(head)
                })
            }
            if let approvedHeads, Set(approvedHeads) != Set(heads) {
                return try review("The folder changed since your review. Check the current versions before continuing.")
            }
            var head = prepared.revisionID
            for remote in heads {
                try Task.checkCancellation(); try cancellation.check()
                progress("Combining notebook changes…")
                var preserveBoth = false
                do {
                    let result = try history.reconcile(local: head, remote: remote, deviceID: deviceID)
                    if let existing = result.existing { head = existing.id }
                    else if let proposal = result.proposed { head = try history.append(proposal).id }
                    else { preserveBoth = true }
                } catch SyncHistory.Failure.unrelated { preserveBoth = true }
                  catch SyncHistory.Failure.ambiguous { preserveBoth = true }
                if preserveBoth {
                    guard approvedHeads != nil else {
                        return try review("These notebooks need your review. Keeping both preserves your current notebooks and adds separate copies of differing versions.")
                    }
                    let proposal = try SyncKeepBoth.prepare(local: history.snapshot(head), remote: history.snapshot(remote), deviceID: deviceID)
                    head = try history.append(proposal).id
                }
            }
            try Task.checkCancellation(); try cancellation.check()
            return .ready(prepared, head)
        }
    }

    func publish(_ head: String, connection: SyncConnection, cancellation: SyncCancellation) throws {
        try withFolder(connection, cancellation: cancellation) { folder in
            try folder.publish(head, from: SyncHistory(root: historyRoot), cancellation: cancellation)
        }
    }

    func stage(_ head: String, prepared: NotebookStore.PreparedSync, cancellation: SyncCancellation,
               progress: @Sendable () -> Void = {}) throws -> NotebookStore.StagedSync {
        try NotebookStore.stageSyncRevision(head, prepared: prepared, history: SyncHistory(root: historyRoot),
            root: historyRoot.deletingLastPathComponent(), cancellation: cancellation, progress: progress)
    }

    func preview(_ version: SyncReview.PageVersion) throws -> SyncReviewPreview {
        try SyncReviewPreview(version: version, history: SyncHistory(root: historyRoot, readOnly: true))
    }

    private func withFolder<T>(_ connection: SyncConnection, cancellation: SyncCancellation, body: (SyncFolder) throws -> T) throws -> T {
        try connection.validate(); try cancellation.check(); try Task.checkCancellation()
        var stale = false
        let selected = try URL(resolvingBookmarkData: connection.bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw AccessError.selectAgain }
        let access = selected.startAccessingSecurityScopedResource()
        defer { if access { selected.stopAccessingSecurityScopedResource() } }
        let root = connection.childFolder.map { selected.appendingPathComponent($0, isDirectory: true) } ?? selected
        let folder = try SyncFolder.open(root, cancellation: cancellation)
        guard folder.spaceID == connection.spaceID else { throw NotebookStore.SyncError.wrongSpace }
        return try body(folder)
    }
}
