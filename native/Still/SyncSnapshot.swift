import Foundation
import UIKit

/// Immutable transfer data, not a connection to a cloud account or a live store.
/// Decode verifies the manifest identity and every required blob before exposing
/// a library. The sync coordinator must still verify ancestry and commit atomically.
enum SyncSnapshot {
    struct Asset: Codable, Equatable {
        var sha256: String
        var byteCount: Int
    }
    struct Manifest: Codable {
        var format = "still.sync-snapshot"
        var version = 2
        var deviceID: UUID
        // Generation in the revision graph, not a device clock or counter.
        var sequence: UInt64
        var parentSnapshot: String?
        var mergeParentSnapshot: String? = nil
        var library: Library
        var assets: [String: Asset]
    }
    struct Validated {
        let id: String
        let manifest: Manifest
        let assets: [String: Data]
        fileprivate init(id: String, manifest: Manifest, assets: [String: Data]) {
            self.id = id; self.manifest = manifest; self.assets = assets
        }
    }
    struct Prepared {
        let id: String
        let manifestData: Data
        /// Keys are SHA-256 digests, never paths supplied by a remote manifest.
        let blobs: [String: Data]
    }
    enum Failure: LocalizedError {
        case invalid, incomplete, checksum, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "This sync snapshot contains unsupported or invalid notebook data."
            case .incomplete: return "Some notebook files have not arrived yet. Your saved library is unchanged."
            case .checksum: return "A transferred notebook file did not match its expected contents."
            case .tooLarge: return "This snapshot exceeds the current sync transfer limits. Your saved library is unchanged."
            }
        }
    }
    static let maximumManifestBytes = 64 * 1024 * 1024
    static let maximumAssetBytes = 100 * 1024 * 1024
    static let maximumTotalAssetBytes = 1024 * 1024 * 1024

    static func prepare(library: Library, assets: [String: Data], deviceID: UUID,
                        sequence: UInt64, parentSnapshot: String?, mergeParentSnapshot: String? = nil) throws -> Prepared {
        guard library.version == Library.currentVersion, library.folderNodes != nil else { throw Failure.invalid }
        guard Set(assets.keys) == library.referencedAssetNames else { throw Failure.incomplete }
        try validateAssets(assets)
        var canonical = try NotebookStore.validatedBackupLibrary(PortableBackup(library: library, assets: assets))
        guard Set(canonical.notebooks.map(\.id)).count == canonical.notebooks.count else { throw Failure.invalid }
        // Device settings and reading positions must not propagate to another device.
        canonical.preferences = Preferences()
        var mapping: [String: String] = [:], records: [String: Asset] = [:], blobs: [String: Data] = [:]
        for (name, data) in assets {
            let digest = TransferFile.hash(data)
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            let target = digest + (ext.isEmpty ? "" : "." + ext)
            mapping[name] = target
            records[target] = Asset(sha256: digest, byteCount: data.count)
            blobs[digest] = data
        }
        for index in canonical.notebooks.indices {
            canonical.notebooks[index].lastPage = 0
            canonical.notebooks[index].lastOpenedAt = nil
            try canonical.notebooks[index].remapCover(mapping)
            if let name = canonical.notebooks[index].sourceArchive {
                guard let target = mapping[name] else { throw Failure.incomplete }
                canonical.notebooks[index].sourceArchive = target
            }
            for page in canonical.notebooks[index].pages.indices {
                try canonical.notebooks[index].pages[page].remapAssets(mapping)
            }
        }
        if let originals = canonical.sourceArchives {
            canonical.sourceArchives = try originals.map { name in
                guard let target = mapping[name] else { throw Failure.incomplete }
                return target
            }
        }
        try canonical.shredder?.remapArchivedAssets(mapping)
        let manifest = Manifest(deviceID: deviceID, sequence: sequence, parentSnapshot: parentSnapshot,
                                mergeParentSnapshot: mergeParentSnapshot,
                                library: canonical, assets: records)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(manifest)
        let id = TransferFile.hash(encoded)
        // Use the same receiver checks for locally prepared snapshots.
        _ = try decode(encoded, expectedID: id) { blobs[$0] }
        return Prepared(id: id, manifestData: encoded, blobs: blobs)
    }

    static func decode(_ data: Data, expectedID: String,
                       loadBlob: (String) throws -> Data?) throws -> Validated {
        let manifest = try readManifest(data, expectedID: expectedID)
        var blobs: [String: Data] = [:], assets: [String: Data] = [:]
        for asset in manifest.assets.values.sorted(by: { $0.sha256 < $1.sha256 }) where blobs[asset.sha256] == nil {
            guard let blob = try loadBlob(asset.sha256) else { throw Failure.incomplete }
            guard blob.count == asset.byteCount, TransferFile.hash(blob) == asset.sha256 else { throw Failure.checksum }
            blobs[asset.sha256] = blob
        }
        for (name, asset) in manifest.assets { assets[name] = blobs[asset.sha256] }
        try validateAssets(assets)
        let library = try NotebookStore.validatedBackupLibrary(PortableBackup(library: manifest.library, assets: assets))
        for page in library.notebooks.flatMap(\.pages).flatMap(\.archivePages) {
            for name in page.rasterAssets {
                guard let bytes = assets[name], UIImage(data: bytes) != nil else { throw Failure.invalid }
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var comparable = manifest.library
        comparable.version = Library.currentVersion // Version-10 snapshots predate folder deletion records.
        guard try encoder.encode(library) == encoder.encode(comparable) else { throw Failure.invalid }
        // Canonical folders may be checked/refreshed but never assigned new identities.
        var normalized = manifest; normalized.library = library
        return Validated(id: expectedID, manifest: normalized, assets: assets)
    }

    /// History traversal needs authenticated links without loading every ancestor's
    /// potentially large assets. This does not expose a validated library.
    static func readManifest(_ data: Data, expectedID: String) throws -> Manifest {
        guard data.count <= maximumManifestBytes else { throw Failure.tooLarge }
        guard isDigest(expectedID), TransferFile.hash(data) == expectedID else { throw Failure.checksum }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.format == "still.sync-snapshot", (1...2).contains(manifest.version),
              manifest.sequence > 0, manifest.assets.count <= 10_000,
              (manifest.sequence == 1 ? manifest.parentSnapshot == nil : manifest.parentSnapshot.map(isDigest) == true),
              manifest.mergeParentSnapshot == nil || (manifest.version == 2 && manifest.sequence > 1 &&
                  manifest.mergeParentSnapshot.map(isDigest) == true && manifest.mergeParentSnapshot != manifest.parentSnapshot),
              (10...Library.currentVersion).contains(manifest.library.version), manifest.library.folderNodes != nil,
              manifest.library.version >= 11 || manifest.library.deletedFolderIDs == nil,
              manifest.library.preferences == Preferences(),
              manifest.library.notebooks.allSatisfy({ $0.lastPage == 0 && $0.lastOpenedAt == nil }),
              Set(manifest.library.notebooks.map(\.id)).count == manifest.library.notebooks.count,
              Set(manifest.assets.keys) == manifest.library.referencedAssetNames else { throw Failure.invalid }
        var total = 0, sizes: [String: Int] = [:]
        for (name, asset) in manifest.assets {
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard safeName(name), isDigest(asset.sha256),
                  name == asset.sha256 + (ext.isEmpty ? "" : "." + ext),
                  asset.byteCount > 0, asset.byteCount <= maximumAssetBytes else { throw Failure.invalid }
            if let size = sizes[asset.sha256] {
                guard size == asset.byteCount else { throw Failure.invalid }
            } else {
                guard asset.byteCount <= maximumTotalAssetBytes - total else { throw Failure.tooLarge }
                total += asset.byteCount; sizes[asset.sha256] = asset.byteCount
            }
        }
        return manifest
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func safeName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 255, !value.contains("/"), !value.contains("\\"),
              !value.contains(":"), !value.contains("\0"), value != ".", value != ".." else { return false }
        let ext = URL(fileURLWithPath: value).pathExtension.lowercased()
        return ext.utf8.count <= 32 && ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    }
    private static func validateAssets(_ assets: [String: Data]) throws {
        var total = 0
        for (name, data) in assets {
            guard safeName(name), !data.isEmpty else { throw Failure.invalid }
            guard data.count <= maximumAssetBytes, data.count <= maximumTotalAssetBytes - total else { throw Failure.tooLarge }
            total += data.count
        }
    }
}
