import Foundation

struct SyncReview: Identifiable {
    struct PageVersion: Identifiable {
        let id: String
        let page: NotePage
        let position: Int
        let assets: [String: SyncSnapshot.Asset]
        fileprivate init(snapshot: SyncSnapshot.Validated, notebook: Notebook, page: NotePage, position: Int) {
            id = snapshot.id + "/" + notebook.id.uuidString + "/" + page.id.uuidString
            self.page = page; self.position = position
            let names = Set(page.assetNames)
            assets = snapshot.manifest.assets.filter { names.contains($0.key) }
        }
    }
    struct PageDifference: Identifiable {
        let id: UUID
        let local: PageVersion?
        let remote: PageVersion?
        let changes: [String]
        var differs: Bool { local == nil || remote == nil || !changes.isEmpty }
        var title: String {
            if let local, let remote {
                return local.position == remote.position ? "Page \(local.position)" : "Page \(local.position) → \(remote.position)"
            }
            return "Page \(local?.position ?? remote?.position ?? 1)"
        }
        var summary: String {
            if local == nil { return "Only in the sync folder" }
            if remote == nil { return "Only on this device" }
            return changes.isEmpty ? "Same saved page" : changes.joined(separator: " · ")
        }
    }
    struct NotebookSummary: Identifiable {
        let id: String
        let title: String
        let versionLabel: String?
        let localTitle: String?
        let remoteTitle: String?
        let localPageCount: Int
        let remotePageCount: Int
        let localInTrash: Bool
        let remoteInTrash: Bool
        let changes: [String]
        let pageDifferences: [PageDifference]
        var differs: Bool { localTitle == nil || remoteTitle == nil || !changes.isEmpty || pageDifferences.contains(where: \.differs) }
        var summary: String {
            if localTitle == nil { return "Only in the sync folder · \(remotePageCount) pages" }
            if remoteTitle == nil { return "Only on this device · \(localPageCount) pages" }
            let count = pageDifferences.filter(\.differs).count
            if !differs { return "Same saved notebook" }
            return count == 0 ? "Notebook details differ" : "\(count) \(count == 1 ? "page differs" : "pages differ")"
        }
    }
    let id = UUID()
    let heads: [String]
    let reason: String
    let notebooks: [NotebookSummary]
    let folderChanges: [String]

    static func make(local: SyncSnapshot.Validated, remote: [SyncSnapshot.Validated], reason: String) -> SyncReview {
        // Convenience for in-memory fixtures; the worker loads one remote head
        // at a time so a review does not retain every version's original files.
        make(local: local, heads: remote.map(\.id), reason: reason) { id in remote.first { $0.id == id }! }
    }
    static func make(local: SyncSnapshot.Validated, heads: [String], reason: String,
                     load: (String) throws -> SyncSnapshot.Validated) rethrows -> SyncReview {
        var books: [NotebookSummary] = [], folders: [String] = []
        let ours = Dictionary(uniqueKeysWithValues: local.manifest.library.notebooks.map { ($0.id, $0) })
        let localFolders = Dictionary(uniqueKeysWithValues: local.manifest.library.notebookFolders.map { ($0.id, $0) })
        for (version, head) in heads.enumerated() {
            let snapshot = try load(head)
            let theirs = Dictionary(uniqueKeysWithValues: snapshot.manifest.library.notebooks.map { ($0.id, $0) })
            let ids = snapshot.manifest.library.notebooks.map(\.id) + local.manifest.library.notebooks.map(\.id).filter { theirs[$0] == nil }
            let versionLabel = heads.count > 1 ? "Folder version \(version + 1)" : nil
            for id in ids {
                let a = ours[id], b = theirs[id]
                let left = Dictionary(uniqueKeysWithValues: (a?.pages ?? []).enumerated().map { ($0.element.id, ($0.offset, $0.element)) })
                let right = Dictionary(uniqueKeysWithValues: (b?.pages ?? []).enumerated().map { ($0.element.id, ($0.offset, $0.element)) })
                let pageIDs = (b?.pages ?? []).map(\.id) + (a?.pages ?? []).map(\.id).filter { right[$0] == nil }
                let pages = pageIDs.map { pageID -> PageDifference in
                    let l = left[pageID], r = right[pageID]
                    var changes: [String] = []
                    if let l, let r {
                        changes = pageChanges(l.1, r.1)
                        if l.0 != r.0 { changes.append("Page position") }
                    }
                    return PageDifference(id: pageID,
                        local: l.flatMap { item in a.map { PageVersion(snapshot: local, notebook: $0, page: item.1, position: item.0 + 1) } },
                        remote: r.flatMap { item in b.map { PageVersion(snapshot: snapshot, notebook: $0, page: item.1, position: item.0 + 1) } }, changes: changes)
                }
                books.append(NotebookSummary(id: snapshot.id + "/" + id.uuidString, title: b?.title ?? a?.title ?? "Notebook",
                    versionLabel: versionLabel, localTitle: a?.title, remoteTitle: b?.title,
                    localPageCount: a?.pages.count ?? 0, remotePageCount: b?.pages.count ?? 0,
                    localInTrash: a?.deletedAt != nil, remoteInTrash: b?.deletedAt != nil,
                    changes: a.flatMap { l in b.map { bookChanges(l, $0) } } ?? [], pageDifferences: pages))
            }
            let remoteFolders = Dictionary(uniqueKeysWithValues: snapshot.manifest.library.notebookFolders.map { ($0.id, $0) })
            for folder in snapshot.manifest.library.orderedFolders where localFolders[folder.id] != folder {
                let prefix = versionLabel.map { $0 + ": " } ?? ""
                let path = snapshot.manifest.library.folderPath(folder.id)
                folders.append(prefix + path + (localFolders[folder.id] == nil ? " — only in the sync folder" : " — folder details differ"))
            }
            for folder in local.manifest.library.orderedFolders where remoteFolders[folder.id] == nil {
                folders.append((versionLabel.map { $0 + ": " } ?? "") + local.manifest.library.folderPath(folder.id) + " — only on this device")
            }
        }
        return SyncReview(heads: heads, reason: reason, notebooks: books, folderChanges: folders)
    }

    private static func bookChanges(_ a: Notebook, _ b: Notebook) -> [String] {
        var result: [String] = []
        if a.title != b.title { result.append("Title") }
        if a.subtitle != b.subtitle { result.append("Subtitle") }
        if a.coverPage != b.coverPage { result.append("Cover preview") }
        if a.color != b.color || a.coverDesign != b.coverDesign { result.append("Cover") }
        if a.folderID != b.folderID || a.folder != b.folder { result.append("Folder") }
        if a.tags != b.tags { result.append("Tags") }
        if a.favorite != b.favorite { result.append("Favorite") }
        if a.deletedAt != b.deletedAt { result.append("Trash state") }
        if a.sourceArchive != b.sourceArchive { result.append("Original archive") }
        if a.outline != b.outline { result.append("Contents") }
        if a.kind != b.kind { result.append("Notebook type") }
        if a.createdAt != b.createdAt { result.append("Creation date") }
        return result
    }
    private static func pageChanges(_ a: NotePage, _ b: NotePage) -> [String] {
        var result: [String] = []
        if a.paper != b.paper { result.append("Paper template") }
        if a.geometry != b.geometry || a.sizing != b.sizing { result.append("Page dimensions") }
        if a.layers != b.layers { result.append("Ink or layer settings") }
        if a.text != b.text || a.textLayout != b.textLayout { result.append("Typed notes") }
        if a.recognizedText != b.recognizedText || a.sourceText != b.sourceText { result.append("Searchable text") }
        if a.rasterAssets != b.rasterAssets || a.pdf != b.pdf || a.referenceArtwork != b.referenceArtwork || a.originalTemplateVisible != b.originalTemplateVisible { result.append("Original page or background") }
        if a.attachments != b.attachments { result.append("Page attachments") }
        if a.quickNotes != b.quickNotes { result.append("Placed Quick Notes") }
        if a.bookmarked != b.bookmarked { result.append("Bookmark") }
        if a.tags != b.tags { result.append("Tags") }
        if a.links != b.links || a.pageLinks != b.pageLinks { result.append("Links") }
        if a != b && result.isEmpty { result.append("Page details") }
        return result
    }
}
