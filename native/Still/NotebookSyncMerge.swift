import Foundation

/// Three-way merge against the last shared notebook. Transport must validate
/// complete snapshots and referenced asset hashes before using this result.
/// A conflict returns no candidate: neither version may silently replace the other.
enum NotebookSyncMerge {
    struct Result {
        var notebook: Notebook?
        var conflicts: [String]
    }

    static func merge(base: Notebook, local: Notebook, remote: Notebook) -> Result {
        guard base.id == local.id, base.id == remote.id else {
            return Result(conflicts: ["Notebook identities differ."])
        }
        guard [base, local, remote].allSatisfy({ book in
            !book.pages.isEmpty && Set(book.pages.map(\.id)).count == book.pages.count
        }) else { return Result(conflicts: ["A notebook contains missing or duplicate page identities."]) }

        var conflicts: [String] = []
        func pick<T: Equatable>(_ original: T, _ ours: T, _ theirs: T, _ field: String) -> T {
            if ours == theirs || theirs == original { return ours }
            if ours == original { return theirs }
            conflicts.append(field)
            return ours // Never exposed as a candidate when any conflict exists.
        }
        // Trash is an explicit change, never inferred from a missing snapshot.
        // Editing on one device while trashing on another requires review.
        if local.deletedAt != remote.deletedAt &&
            ((local.deletedAt != base.deletedAt && editorial(remote) != editorial(base)) ||
             (remote.deletedAt != base.deletedAt && editorial(local) != editorial(base))) {
            conflicts.append("One device changed the notebook while another changed its Trash state.")
        }
        var merged = local
        merged.title = pick(base.title, local.title, remote.title, "Notebook title")
        merged.subtitle = pick(base.subtitle, local.subtitle, remote.subtitle, "Notebook subtitle")
        merged.color = pick(base.color, local.color, remote.color, "Notebook cover")
        merged.coverPage = pick(base.coverPage, local.coverPage, remote.coverPage, "Notebook cover page")
        merged.coverDesign = pick(base.coverDesign, local.coverDesign, remote.coverDesign, "Custom cover")
        merged.folderID = pick(base.folderID, local.folderID, remote.folderID, "Notebook folder")
        // Folder labels are derived from the separately merged folder tree.
        merged.tags = pick(base.tags, local.tags, remote.tags, "Notebook tags")
        merged.favorite = pick(base.favorite, local.favorite, remote.favorite, "Notebook favorite")
        merged.deletedAt = pick(base.deletedAt, local.deletedAt, remote.deletedAt, "Notebook Trash state")
        merged.createdAt = pick(base.createdAt, local.createdAt, remote.createdAt, "Notebook creation date")
        merged.sourceArchive = pick(base.sourceArchive, local.sourceArchive, remote.sourceArchive, "Original notebook archive")
        merged.outline = pick(base.outline, local.outline, remote.outline, "Notebook contents")
        merged.kind = pick(base.kind, local.kind, remote.kind, "Notebook type")
        merged.modifiedAt = max(local.modifiedAt, remote.modifiedAt)

        let original = Dictionary(uniqueKeysWithValues: base.pages.map { ($0.id, $0) })
        let ours = Dictionary(uniqueKeysWithValues: local.pages.map { ($0.id, $0) })
        let theirs = Dictionary(uniqueKeysWithValues: remote.pages.map { ($0.id, $0) })
        let ids = Set(original.keys).union(ours.keys).union(theirs.keys)
        var pages: [UUID: NotePage] = [:]
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            let page = pick(original[id], ours[id], theirs[id], "Page \(id.uuidString) changed on both devices")
            pages[id] = page
        }
        let retained = Set(pages.keys)
        let beforeOrder = base.pages.map(\.id).filter { retained.contains($0) }
        let localOrder = local.pages.map(\.id).filter { retained.contains($0) }
        let remoteOrder = remote.pages.map(\.id).filter { retained.contains($0) }
        // Ignore unchanged base order on the branch that only edited page content.
        let localChanged = localOrder != beforeOrder
        let remoteChanged = remoteOrder != beforeOrder
        let orders = localChanged && remoteChanged ? [localOrder, remoteOrder] :
            localChanged ? [localOrder] : remoteChanged ? [remoteOrder] : [beforeOrder]
        if let order = orderedPages(retained, preserving: orders), !order.isEmpty {
            merged.pages = order.compactMap { pages[$0] }
        } else { conflicts.append("Page order changed incompatibly on both devices.") }

        guard conflicts.isEmpty else { return Result(conflicts: conflicts) }
        let active = local.pages.indices.contains(local.lastPage) ? local.pages[local.lastPage].id : nil
        merged.lastPage = active.flatMap { id in merged.pages.firstIndex { $0.id == id } } ??
            min(max(0, local.lastPage), merged.pages.count - 1)
        return Result(notebook: merged, conflicts: [])
    }

    /// Compare edits without navigation, wall-clock metadata or Trash itself.
    private static func editorial(_ book: Notebook) -> Notebook {
        var value = book
        value.lastPage = 0; value.modifiedAt = .distantPast; value.deletedAt = nil
        value.lastOpenedAt = nil
        value.folder = nil
        return value
    }

    /// Combine insertion constraints deterministically; cycles require review.
    private static func orderedPages(_ ids: Set<UUID>, preserving orders: [[UUID]]) -> [UUID]? {
        var following: [UUID: Set<UUID>] = [:]
        var incoming = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        for order in orders {
            for (a, b) in zip(order, order.dropFirst()) where a != b {
                if following[a, default: []].insert(b).inserted { incoming[b, default: 0] += 1 }
            }
        }
        var ready = ids.filter { incoming[$0] == 0 }.sorted { $0.uuidString < $1.uuidString }
        var result: [UUID] = []
        while !ready.isEmpty {
            let id = ready.removeFirst(); result.append(id)
            for next in following[id] ?? [] {
                incoming[next, default: 0] -= 1
                if incoming[next] == 0 { ready.append(next) }
            }
            ready.sort { $0.uuidString < $1.uuidString }
        }
        return result.count == ids.count ? result : nil
    }
}
