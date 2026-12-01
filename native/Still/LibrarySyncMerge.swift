import Foundation

/// Combines validated snapshots against a verified shared base. This function
/// does not establish ancestry, transfer assets, or change a live NotebookStore.
enum LibrarySyncMerge {
    struct Conflict {
        var notebookID: UUID? = nil
        var folderID: UUID? = nil
        var detail: String
    }
    struct Result {
        var library: Library? = nil
        var conflicts: [Conflict]
    }

    static func merge(base: Library, local: Library, remote: Library) -> Result {
        guard [base, local, remote].allSatisfy(validStructure) else {
            return Result(conflicts: [Conflict(detail: "A library has invalid or missing identities or folders.")])
        }
        var conflicts: [Conflict] = []
        var merged = local
        let originalFolders = Dictionary(uniqueKeysWithValues: base.notebookFolders.map { ($0.id, $0) })
        let localFolders = Dictionary(uniqueKeysWithValues: local.notebookFolders.map { ($0.id, $0) })
        let remoteFolders = Dictionary(uniqueKeysWithValues: remote.notebookFolders.map { ($0.id, $0) })
        var folders: [NotebookFolder] = []
        for id in orderedIDs(originalFolders, localFolders, remoteFolders) {
            let original = originalFolders[id], ours = localFolders[id], theirs = remoteFolders[id]
            if let original {
                if ours == nil || theirs == nil {
                    let localDeleted = local.deletedFolderIDs?.contains(id) == true
                    let remoteDeleted = remote.deletedFolderIDs?.contains(id) == true
                    if (ours == nil && !localDeleted) || (theirs == nil && !remoteDeleted) {
                        conflicts.append(Conflict(folderID: id, detail: "A shared folder is missing without a deletion record. Keep both versions for review."))
                    } else if (ours != nil && ours != original) || (theirs != nil && theirs != original) {
                        conflicts.append(Conflict(folderID: id, detail: "A folder was deleted on one device and changed on another. Keep both versions for review."))
                    }
                    continue
                }
                guard let ours, let theirs else {
                    conflicts.append(Conflict(folderID: id, detail: "A shared folder is missing from a device. Keep both versions for review."))
                    continue
                }
                func pick<T: Equatable>(_ before: T, _ a: T, _ b: T, _ field: String) -> T {
                    if a == b || b == before { return a }
                    if a == before { return b }
                    conflicts.append(Conflict(folderID: id, detail: field))
                    return a
                }
                var folder = ours
                folder.name = pick(original.name, ours.name, theirs.name, "Folder renamed differently on both devices.")
                folder.parentID = pick(original.parentID, ours.parentID, theirs.parentID, "Folder moved differently on both devices.")
                folder.remarkableID = pick(original.remarkableID, ours.remarkableID, theirs.remarkableID, "Original folder identity differs." )
                folders.append(folder)
            } else if let ours, let theirs {
                if ours == theirs { folders.append(ours) }
                else { conflicts.append(Conflict(folderID: id, detail: "A new folder has different versions on both devices.")) }
            } else if let folder = ours ?? theirs { folders.append(folder) }
        }
        let originalBooks = Dictionary(uniqueKeysWithValues: base.notebooks.map { ($0.id, $0) })
        let localBooks = Dictionary(uniqueKeysWithValues: local.notebooks.map { ($0.id, $0) })
        let remoteBooks = Dictionary(uniqueKeysWithValues: remote.notebooks.map { ($0.id, $0) })
        let initialHistory = base.shredder ?? ShredderLedger()
        let localHistory = local.shredder ?? ShredderLedger()
        let remoteHistory = remote.shredder ?? ShredderLedger()
        let differentHistories = localHistory != remoteHistory
        var remoteHistoryIDs = Set<UUID>()
        var books: [Notebook] = []
        for id in orderedIDs(originalBooks, localBooks, remoteBooks) {
            if differentHistories {
                let before = initialHistory.contents(of: id), here = localHistory.contents(of: id), there = remoteHistory.contents(of: id)
                if here == before { remoteHistoryIDs.insert(id) }
                else if there != before && there != here {
                    conflicts.append(Conflict(notebookID: id, detail: "Shredder history changed on both devices. Keep both notebooks for review."))
                }
            }
            let original = originalBooks[id], ours = localBooks[id], theirs = remoteBooks[id]
            if let original {
                guard let ours, let theirs else {
                    conflicts.append(Conflict(notebookID: id, detail: "A shared notebook is missing from a device. Absence is not a Trash action."))
                    continue
                }
                let result = NotebookSyncMerge.merge(base: original, local: ours, remote: theirs)
                if let book = result.notebook { books.append(book) }
                conflicts += result.conflicts.map { Conflict(notebookID: id, detail: $0) }
            } else if let ours, let theirs {
                if editorial(ours) == editorial(theirs) {
                    var book = ours
                    book.modifiedAt = max(ours.modifiedAt, theirs.modifiedAt)
                    books.append(book)
                } else { conflicts.append(Conflict(notebookID: id, detail: "A new notebook has different versions on both devices.")) }
            } else if var book = ours ?? theirs {
                if ours == nil { book.lastPage = 0 }
                books.append(book)
            }
        }
        guard conflicts.isEmpty else { return Result(conflicts: conflicts) }
        if !remoteHistoryIDs.isEmpty {
            var combined = localHistory
            combined.replaceBooks(remoteHistoryIDs, from: remoteHistory)
            merged.shredder = combined.isEmpty ? nil : combined
        }
        merged.folderNodes = folders
        merged.deletedFolderIDs = Array(Set(base.deletedFolderIDs ?? [])
            .union(local.deletedFolderIDs ?? []).union(remote.deletedFolderIDs ?? []))
            .sorted { $0.uuidString < $1.uuidString }
        if merged.deletedFolderIDs?.isEmpty == true { merged.deletedFolderIDs = nil }
        merged.notebooks = books
        // Original library records are retained even if their source device no
        // longer lists them. The coordinator must supply every referenced file.
        let archives = Set(base.sourceArchives ?? []).union(local.sourceArchives ?? []).union(remote.sourceArchives ?? [])
        merged.sourceArchives = archives.isEmpty ? nil : archives.sorted()
        // Validate before traversal: independently valid moves can form a cycle
        // when combined, or duplicate a reMarkable source folder identity.
        do { try merged.validateFolders() }
        catch { return Result(conflicts: [Conflict(detail: "Combined folder changes create an invalid hierarchy. Keep both versions for review.")]) }
        merged.refreshFolderLabels()
        return Result(library: merged, conflicts: [])
    }

    private static func validStructure(_ library: Library) -> Bool {
        guard library.version == Library.currentVersion, library.folderNodes != nil,
              Set(library.notebooks.map(\.id)).count == library.notebooks.count,
              library.notebooks.allSatisfy({ !$0.pages.isEmpty && Set($0.pages.map(\.id)).count == $0.pages.count }) else { return false }
        do { try library.validateFolders(); try library.validateShredder(); return true } catch { return false }
    }

    private static func orderedIDs<T>(_ a: [UUID: T], _ b: [UUID: T], _ c: [UUID: T]) -> [UUID] {
        Set(a.keys).union(b.keys).union(c.keys).sorted { $0.uuidString < $1.uuidString }
    }

    private static func editorial(_ book: Notebook) -> Notebook {
        var copy = book
        copy.lastPage = 0; copy.modifiedAt = .distantPast; copy.folder = nil
        copy.lastOpenedAt = nil
        return copy
    }
}
