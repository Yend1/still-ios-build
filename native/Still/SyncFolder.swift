import Foundation
import Darwin

/// Folder transport only; never changes a live NotebookStore. Connection UI
/// must choose a folder, review adoption/conflicts, then apply a verified head.
/// Real document-provider behavior still needs device testing.
final class SyncFolder {
    private struct Identity: Codable {
        var format = "still.sync-space"
        var version = 1
        var id: UUID
    }
    let root: URL
    let spaceID: UUID
    private static let files = FileManager.default
    private static let maximumMarkers = 2048

    private init(root: URL, spaceID: UUID) { self.root = root; self.spaceID = spaceID }

    /// Creates a new child; never overwrites an arbitrary existing directory.
    static func create(in parent: URL, name: String = "Still Sync", cancellation: SyncCancellation? = nil) throws -> SyncFolder {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              URL(fileURLWithPath: name).lastPathComponent == name else { throw SyncHistory.Failure.invalid }
        return try coordinate(parent, writing: true, cancellation: cancellation) { directory in
            try checkDirectory(directory)
            let root = directory.appendingPathComponent(name, isDirectory: true)
            // mkdir fails if the name already exists, including a directory.
            // FileManager.createDirectory alone also succeeds for existing dirs.
            guard mkdir(root.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var complete = false
            defer { if !complete { try? files.removeItem(at: root) } }
            _ = try SyncHistory(root: root.appendingPathComponent("History", isDirectory: true))
            try files.createDirectory(at: root.appendingPathComponent("Published", isDirectory: true), withIntermediateDirectories: false)
            let identity = Identity(id: UUID())
            try JSONEncoder().encode(identity).write(to: root.appendingPathComponent("space.json"), options: .atomic)
            complete = true
            return SyncFolder(root: root, spaceID: identity.id)
        }
    }

    static func open(_ root: URL, cancellation: SyncCancellation? = nil) throws -> SyncFolder {
        try coordinate(root, writing: false, cancellation: cancellation) { directory in
            SyncFolder(root: directory, spaceID: try identity(at: directory).id)
        }
    }

    /// No shared mutable HEAD: immutable publications retain concurrent writers
    /// regardless of provider arrival order. Old markers remain as ancestry.
    func publish(_ revision: String, from local: SyncHistory, cancellation: SyncCancellation? = nil) throws {
        try Self.coordinate(root, writing: true, cancellation: cancellation) { directory in
            try self.verifyIdentity(at: directory)
            let marker = directory.appendingPathComponent("Published").appendingPathComponent(revision)
            let entries = try Self.files.contentsOfDirectory(atPath: directory.appendingPathComponent("Published").path)
            guard entries.count < Self.maximumMarkers ||
                    (entries.count == Self.maximumMarkers && entries.contains(revision)) else { throw SyncHistory.Failure.tooLarge }
            let remote = try SyncHistory(root: directory.appendingPathComponent("History"))
            try local.transfer(heads: [revision], to: remote)
            try Task.checkCancellation()
            try cancellation?.check()
            let data = Data(revision.utf8)
            if Self.files.fileExists(atPath: marker.path) {
                guard try Self.read(marker, maximum: 64) == data else { throw SyncHistory.Failure.invalid }
                return
            }
            let temporary = marker.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
            defer { try? Self.files.removeItem(at: temporary) }
            try data.write(to: temporary, options: .atomic)
            do { try Self.files.moveItem(at: temporary, to: marker) }
            catch {
                guard Self.files.fileExists(atPath: marker.path),
                      try Self.read(marker, maximum: 64) == data else { throw error }
            }
        }
    }

    /// Missing data means retry, never deletion. Return all complete maximal
    /// heads for reconciliation, including unrelated or conflicting roots.
    func fetch(into local: SyncHistory, cancellation: SyncCancellation? = nil) throws -> [String] {
        try Self.coordinate(root, writing: false, cancellation: cancellation) { directory in
            try self.verifyIdentity(at: directory)
            let remote = try SyncHistory(root: directory.appendingPathComponent("History"), readOnly: true)
            let published = directory.appendingPathComponent("Published")
            let entries = try Self.files.contentsOfDirectory(at: published, includingPropertiesForKeys: nil)
            guard entries.count <= Self.maximumMarkers else { throw SyncHistory.Failure.tooLarge }
            var markers: [String] = []
            for entry in entries {
                try Task.checkCancellation()
                let name = entry.lastPathComponent
                // Only our staging files may be skipped. Provider conflict
                // copies must not silently hide another writer's revision.
                if name.hasPrefix(".pending-"), UUID(uuidString: String(name.dropFirst(9))) != nil { continue }
                guard SyncSnapshot.isDigest(name), try Self.read(entry, maximum: 64) == Data(name.utf8) else { throw SyncHistory.Failure.invalid }
                markers.append(name)
            }
            let heads = try remote.maximalHeads(markers)
            try remote.transfer(heads: heads, to: local)
            return heads
        }
    }

    private func verifyIdentity(at directory: URL) throws {
        guard try Self.identity(at: directory).id == spaceID else { throw NotebookStore.SyncError.wrongSpace }
    }
    private static func identity(at root: URL) throws -> Identity {
        try checkDirectory(root)
        let identity = try JSONDecoder().decode(Identity.self, from: read(root.appendingPathComponent("space.json"), maximum: 1024))
        guard identity.format == "still.sync-space", identity.version == 1 else { throw SyncHistory.Failure.invalid }
        try checkDirectory(root.appendingPathComponent("Published"))
        _ = try SyncHistory(root: root.appendingPathComponent("History"), readOnly: true)
        return identity
    }
    private static func checkDirectory(_ directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw SyncHistory.Failure.invalid }
    }
    private static func read(_ file: URL, maximum: Int) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size >= 0, size <= maximum else { throw SyncHistory.Failure.invalid }
        let data = try Data(contentsOf: file)
        guard data.count <= maximum else { throw SyncHistory.Failure.tooLarge }
        return data
    }
    private static func coordinate<T>(_ url: URL, writing: Bool, cancellation: SyncCancellation?, body: @escaping (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        try cancellation?.check()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        cancellation?.register(coordinator)
        defer { cancellation?.unregister(coordinator) }
        var coordinationError: NSError?, result: Result<T, Error>?
        let accessor: (URL) -> Void = { resolved in result = Result { try cancellation?.check(); try Task.checkCancellation(); return try body(resolved) } }
        if writing { coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError, byAccessor: accessor) }
        else { coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError, byAccessor: accessor) }
        try cancellation?.check()
        try Task.checkCancellation()
        if let coordinationError { throw coordinationError }
        guard let result else { throw SyncHistory.Failure.incomplete }
        return try result.get()
    }
}
