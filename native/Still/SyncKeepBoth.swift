import Foundation

/// Explicitly reviewed preservation alternative. Keeps all current identities;
/// adds incoming notebooks as-is when distinct, and copies changed collisions.
/// Both parent revisions remain in history, including original folder metadata.
enum SyncKeepBoth {
    static func prepare(local: SyncSnapshot.Validated, remote: SyncSnapshot.Validated, deviceID: UUID) throws -> SyncSnapshot.Prepared {
        var library = local.manifest.library
        let incoming = remote.manifest.library
        var folders = library.notebookFolders, byID = Dictionary(uniqueKeysWithValues: library.notebookFolders.map { ($0.id, $0) })
        var sources = Set(folders.compactMap(\.remarkableID)), mapping: [UUID: UUID] = [:]
        for original in incoming.orderedFolders {
            var copy = original
            if let parent = original.parentID {
                guard let mapped = mapping[parent] else { throw FolderError.invalid }
                copy.parentID = mapped
            }
            if let existing = byID[copy.id], existing == copy { mapping[original.id] = existing.id; continue }
            if byID[copy.id] != nil { copy.id = UUID(); copy.name += " (other version)" }
            // A copied folder cannot claim the same unique tablet folder identity.
            // The unmodified remote revision and original archive retain it.
            if let source = copy.remarkableID, !sources.insert(source).inserted { copy.remarkableID = nil }
            folders.append(copy); byID[copy.id] = copy; mapping[original.id] = copy.id
        }
        library.folderNodes = folders
        library.mergeFolderDeletionHistory(from: incoming)
        let books = Dictionary(uniqueKeysWithValues: library.notebooks.map { ($0.id, $0) })
        let firstIncoming = library.notebooks.count
        var copyIDs: [UUID: NotebookCopyIDs] = [:]
        for original in incoming.notebooks {
            var copy = original
            if let folder = original.folderID {
                guard let mapped = mapping[folder] else { throw FolderError.invalid }
                copy.folderID = mapped
            }
            if let current = books[copy.id] {
                var a = current, b = copy
                a.lastPage = 0; b.lastPage = 0; a.modifiedAt = b.modifiedAt
                a.folder = nil; b.folder = nil
                if a == b { continue }
                copyIDs[original.id] = copy.renewIdentity()
                copy.title += " (other version)"
            }
            copy.lastPage = 0
            library.notebooks.append(copy)
        }
        if !copyIDs.isEmpty {
            for i in firstIncoming..<library.notebooks.count {
                library.notebooks[i].remapPageLinks(copyIDs)
            }
        }
        let archives = Set((library.sourceArchives ?? []) + (incoming.sourceArchives ?? []))
        if !archives.isEmpty { library.sourceArchives = archives.sorted() }
        library.refreshFolderLabels(); try library.validateFolders()
        var assets = local.assets
        for (name, data) in remote.assets {
            if let previous = assets[name], previous != data { throw SyncHistory.Failure.invalid }
            assets[name] = data
        }
        assets = assets.filter { library.referencedAssetNames.contains($0.key) }
        let generation = max(local.manifest.sequence, remote.manifest.sequence)
        guard generation < UInt64.max, local.id != remote.id else { throw SyncHistory.Failure.invalid }
        return try SyncSnapshot.prepare(library: library, assets: assets, deviceID: deviceID,
            sequence: generation + 1, parentSnapshot: local.id, mergeParentSnapshot: remote.id)
    }
}
