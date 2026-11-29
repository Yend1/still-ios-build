import Foundation

/// Private on-device revision archive. A provider transport must populate this
/// archive before reconciliation; this class does not connect to a cloud folder.
/// Manifests are published last, after all blobs and parent links are verified.
final class SyncHistory {
    enum Failure: LocalizedError {
        case invalid, incomplete, unrelated, ambiguous, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "The saved sync history is invalid. Your notebooks have not changed."
            case .incomplete: return "Some sync history has not arrived yet. Your notebooks have not changed."
            case .unrelated: return "These libraries have no shared saved version. Review them before combining them."
            case .ambiguous: return "These devices have overlapping merge histories that need review. Both versions are retained."
            case .tooLarge: return "This sync history exceeds the current review limits. Your notebooks have not changed."
            }
        }
    }
    struct Reconciliation {
        // Equal/ancestor heads need no new revision. Diverged heads yield either
        // a validated merge proposal or conflicts, never a partial live update.
        var existing: SyncSnapshot.Validated? = nil
        var proposed: SyncSnapshot.Prepared? = nil
        var conflicts: [LibrarySyncMerge.Conflict] = []
    }
    let root: URL
    private let manifests: URL
    private let blobs: URL
    private let files = FileManager.default
    private let readOnly: Bool
    private static let maximumHistoryNodes = 2048
    private static let maximumHistoryBytes = 128 * 1024 * 1024

    init(root: URL, readOnly: Bool = false) throws {
        self.root = root
        self.readOnly = readOnly
        manifests = root.appendingPathComponent("Manifests", isDirectory: true)
        blobs = root.appendingPathComponent("Blobs", isDirectory: true)
        for directory in [root, manifests, blobs] {
            if !readOnly { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalid }
        }
    }

    @discardableResult func append(_ prepared: SyncSnapshot.Prepared) throws -> SyncSnapshot.Validated {
        try Task.checkCancellation()
        guard !readOnly else { throw Failure.invalid }
        let checked = try SyncSnapshot.decode(prepared.manifestData, expectedID: prepared.id) { prepared.blobs[$0] }
        guard Set(prepared.blobs.keys) == Set(checked.manifest.assets.values.map(\.sha256)) else { throw Failure.invalid }
        let parents = Self.parents(checked.manifest)
        let ancestors = try graph(heads: parents)
        try Self.validateGeneration(checked.manifest, graph: ancestors)
        for digest in prepared.blobs.keys.sorted() {
            try Task.checkCancellation()
            try writeImmutable(prepared.blobs[digest]!, to: blobs.appendingPathComponent(digest))
        }
        try writeImmutable(prepared.manifestData, to: manifests.appendingPathComponent(prepared.id))
        return checked
    }

    func snapshot(_ id: String) throws -> SyncSnapshot.Validated {
        let data = try manifestData(id)
        return try SyncSnapshot.decode(data, expectedID: id) { digest in
            let file = self.blobs.appendingPathComponent(digest)
            guard self.files.fileExists(atPath: file.path) else { return nil }
            return try self.read(file, maximum: SyncSnapshot.maximumAssetBytes)
        }
    }

    /// A read-only review already holds a page from a fully validated snapshot.
    /// Load only its referenced payloads, checking their recorded identity again.
    func reviewAsset(_ asset: SyncSnapshot.Asset) throws -> Data {
        guard SyncSnapshot.isDigest(asset.sha256), asset.byteCount > 0,
              asset.byteCount <= SyncSnapshot.maximumAssetBytes else { throw Failure.invalid }
        let data = try read(blobs.appendingPathComponent(asset.sha256), maximum: asset.byteCount)
        guard data.count == asset.byteCount, TransferFile.hash(data) == asset.sha256 else { throw SyncSnapshot.Failure.checksum }
        return data
    }

    /// Retain every concurrent head. Wall-clock timestamps never pick a winner.
    func maximalHeads(_ heads: [String]) throws -> [String] {
        let nodes = try graph(heads: heads)
        let superseded = Set(nodes.values.flatMap { Self.parents($0) })
        return Set(heads).subtracting(superseded).sorted()
    }

    /// Copy authenticated history and immutable bytes, parents first. Read each
    /// distinct historical blob once per transfer, even when many revisions
    /// reference it. Existing cache bytes must match too. Failed transfers may
    /// leave reusable immutable files, but never publish a head.
    func transfer(heads: [String], to destination: SyncHistory) throws {
        try Task.checkCancellation()
        guard !destination.readOnly else { throw Failure.invalid }
        for directory in [root, manifests, blobs, destination.root, destination.manifests, destination.blobs] {
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalid }
        }
        let nodes = try graph(heads: heads)
        let ordered = nodes.keys.sorted {
            nodes[$0]!.sequence == nodes[$1]!.sequence ? $0 < $1 : nodes[$0]!.sequence < nodes[$1]!.sequence
        }
        var copied: [String: Int] = [:]
        for id in ordered {
            try Task.checkCancellation()
            let manifest = nodes[id]!
            for asset in manifest.assets.values {
                try Task.checkCancellation()
                if let size = copied[asset.sha256] {
                    guard size == asset.byteCount else { throw Failure.invalid }
                    continue
                }
                let source = blobs.appendingPathComponent(asset.sha256)
                guard files.fileExists(atPath: source.path) else { throw Failure.incomplete }
                let data = try read(source, maximum: SyncSnapshot.maximumAssetBytes)
                guard data.count == asset.byteCount, TransferFile.hash(data) == asset.sha256 else { throw SyncSnapshot.Failure.checksum }
                try destination.writeImmutable(data, to: destination.blobs.appendingPathComponent(asset.sha256))
                copied[asset.sha256] = data.count
            }
            let data = try manifestData(id)
            _ = try SyncSnapshot.readManifest(data, expectedID: id)
            try destination.writeImmutable(data, to: destination.manifests.appendingPathComponent(id))
        }
        // Only fully decoded heads are exposed. Reconciliation also validates
        // whichever historical base it uses, before merging any library data.
        for id in Set(heads) { _ = try destination.snapshot(id) }
    }

    func commonBase(local: String, remote: String) throws -> String {
        let nodes = try graph(heads: [local, remote])
        return try Self.commonBase(local: local, remote: remote, graph: nodes)
    }

    func reconcile(local: String, remote: String, deviceID: UUID) throws -> Reconciliation {
        let nodes = try graph(heads: [local, remote])
        let baseID = try Self.commonBase(local: local, remote: remote, graph: nodes)
        let ours = try snapshot(local), theirs = try snapshot(remote)
        if baseID == local { return Reconciliation(existing: theirs) }
        if baseID == remote { return Reconciliation(existing: ours) }
        let base = try snapshot(baseID)
        let merge = LibrarySyncMerge.merge(base: base.manifest.library, local: ours.manifest.library, remote: theirs.manifest.library)
        guard let library = merge.library else { return Reconciliation(conflicts: merge.conflicts) }
        var assets = base.assets
        for snapshot in [ours, theirs] {
            for (name, data) in snapshot.assets {
                if let old = assets[name], old != data { throw Failure.invalid }
                assets[name] = data
            }
        }
        assets = assets.filter { library.referencedAssetNames.contains($0.key) }
        let generation = max(ours.manifest.sequence, theirs.manifest.sequence)
        guard generation < UInt64.max else { throw Failure.invalid }
        let prepared = try SyncSnapshot.prepare(library: library, assets: assets, deviceID: deviceID,
            sequence: generation + 1, parentSnapshot: local, mergeParentSnapshot: remote)
        return Reconciliation(proposed: prepared)
    }

    private func graph(heads: [String]) throws -> [String: SyncSnapshot.Manifest] {
        var nodes: [String: SyncSnapshot.Manifest] = [:], pending = heads, bytes = 0
        while let id = pending.popLast() {
            try Task.checkCancellation()
            if nodes[id] != nil { continue }
            guard nodes.count < Self.maximumHistoryNodes else { throw Failure.tooLarge }
            let data = try manifestData(id)
            guard data.count <= Self.maximumHistoryBytes - bytes else { throw Failure.tooLarge }
            bytes += data.count
            let manifest = try SyncSnapshot.readManifest(data, expectedID: id)
            nodes[id] = manifest
            pending.append(contentsOf: Self.parents(manifest))
        }
        for manifest in nodes.values { try Self.validateGeneration(manifest, graph: nodes) }
        return nodes
    }

    private static func parents(_ manifest: SyncSnapshot.Manifest) -> [String] {
        [manifest.parentSnapshot, manifest.mergeParentSnapshot].compactMap { $0 }
    }
    private static func validateGeneration(_ manifest: SyncSnapshot.Manifest, graph: [String: SyncSnapshot.Manifest]) throws {
        let parents = parents(manifest)
        if parents.isEmpty {
            guard manifest.sequence == 1 else { throw Failure.invalid }
        } else {
            let generations = try parents.map { id -> UInt64 in
                guard let value = graph[id] else { throw Failure.incomplete }
                return value.sequence
            }
            guard let maximum = generations.max(), maximum < UInt64.max, manifest.sequence == maximum + 1 else { throw Failure.invalid }
        }
    }

    private static func commonBase(local: String, remote: String, graph: [String: SyncSnapshot.Manifest]) throws -> String {
        func ancestors(_ head: String) -> Set<String> {
            var result = Set<String>(), pending = [head]
            while let id = pending.popLast() {
                guard result.insert(id).inserted, let node = graph[id] else { continue }
                pending.append(contentsOf: parents(node))
            }
            return result
        }
        let common = ancestors(local).intersection(ancestors(remote))
        guard !common.isEmpty else { throw Failure.unrelated }
        // The common set is closed over ancestry. Removing parents of common
        // nodes leaves every maximal common ancestor, not just the newest clock.
        let superseded = Set(common.flatMap { parents(graph[$0]!) })
        let nearest = common.subtracting(superseded)
        guard nearest.count == 1, let id = nearest.first else { throw Failure.ambiguous }
        return id
    }

    private func manifestData(_ id: String) throws -> Data {
        guard SyncSnapshot.isDigest(id) else { throw Failure.invalid }
        let file = manifests.appendingPathComponent(id)
        guard files.fileExists(atPath: file.path) else { throw Failure.incomplete }
        return try read(file, maximum: SyncSnapshot.maximumManifestBytes)
    }
    private func read(_ file: URL, maximum: Int) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size >= 0, size <= maximum else { throw Failure.invalid }
        let data = try Data(contentsOf: file)
        guard data.count <= maximum else { throw Failure.tooLarge }
        return data
    }
    private func writeImmutable(_ data: Data, to destination: URL) throws {
        if files.fileExists(atPath: destination.path) {
            guard try read(destination, maximum: data.count) == data else { throw Failure.invalid }
            return
        }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try data.write(to: temporary, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        do { try files.moveItem(at: temporary, to: destination) }
        catch {
            // Another writer may have published the same immutable content.
            // Never replace an existing file merely because its name matches.
            guard files.fileExists(atPath: destination.path),
                  try read(destination, maximum: data.count) == data else { throw error }
        }
    }
}
