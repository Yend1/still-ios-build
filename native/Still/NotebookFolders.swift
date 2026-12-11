import Foundation

struct NotebookFolder: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var parentID: UUID? = nil
    // The tablet's identity survives independent imports, even after a local rename.
    var remarkableID: UUID? = nil
    var displayName: String { name.isEmpty ? "Untitled folder" : name }
}

enum FolderError: LocalizedError {
    case invalid, cycle, emptyName, notEmpty
    var errorDescription: String? {
        switch self {
        case .notEmpty: return "Move this folder's notebooks (including those in Trash) and subfolders before deleting it."
        case .invalid: return "The folder structure is incomplete or invalid. Your library has not changed."
        case .cycle: return "Choose a destination outside this folder and its subfolders."
        case .emptyName: return "Give this folder a name."
        }
    }
}

enum LibraryCollection: Hashable, Identifiable {
    case all, favorites, quickNotes, folders(UUID?), tag(String), trash
    var id: String {
        switch self {
        case .all: return "all"
        case .favorites: return "favorites"
        case .quickNotes: return "quick-notes"
        case .folders(let id): return "folders-" + (id?.uuidString ?? "root")
        case .tag(let name): return "tag-" + name
        case .trash: return "trash"
        }
    }
    func title(in library: Library) -> String {
        switch self {
        case .all: return "All notebooks"
        case .favorites: return "Favorites"
        case .quickNotes: return "Sticky Notes"
        case .folders(let id): return id.flatMap { library.folder($0)?.displayName } ?? "Folders"
        case .tag(let name): return "#" + name
        case .trash: return "Trash"
        }
    }
    func includes(_ book: Notebook, in library: Library, searching: Bool = false) -> Bool {
        if self == .trash { return book.deletedAt != nil }
        guard book.deletedAt == nil else { return false }
        switch self {
        case .all: return book.kind != .quickNote
        case .favorites: return book.favorite
        case .quickNotes: return book.kind == .quickNote
        case .tag(let name): return book.tags.contains(name)
        case .folders(let id):
            if searching {
                guard let id else { return true }
                return book.folderID.map { library.containsFolder($0, inside: id) } ?? false
            }
            return book.folderID == id
        case .trash: return false
        }
    }
}

extension Library {
    var notebookFolders: [NotebookFolder] { folderNodes ?? [] }
    func folder(_ id: UUID) -> NotebookFolder? { notebookFolders.first { $0.id == id } }

    func folderAncestors(_ id: UUID) -> [NotebookFolder] {
        let byID = Dictionary(notebookFolders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [NotebookFolder] = [], current: UUID? = id, visited = Set<UUID>()
        while let key = current, visited.insert(key).inserted, let node = byID[key] {
            result.insert(node, at: 0); current = node.parentID
        }
        return result
    }

    func folderPath(_ id: UUID) -> String { folderAncestors(id).map(\.name).joined(separator: " / ") }
    func folderLabel(_ id: UUID) -> String {
        let path = folderAncestors(id).map(\.displayName).joined(separator: " › ")
        return folderOriginLabel(id).map { "\(path) (\($0))" } ?? path
    }

    /// Imported and local folders retain their separate identities. Explain a
    /// same-name collision in navigation without renaming either saved folder.
    func folderOriginLabel(_ id: UUID) -> String? {
        guard let selected = folder(id) else { return nil }
        let path = folderAncestors(id).map(\.displayName)
        let imported = selected.remarkableID != nil
        let collision = notebookFolders.contains { other in
            guard other.id != id, (other.remarkableID != nil) != imported else { return false }
            let otherPath = folderAncestors(other.id).map(\.displayName)
            return path.count == otherPath.count && zip(path, otherPath).allSatisfy {
                $0.0.localizedCaseInsensitiveCompare($0.1) == .orderedSame
            }
        }
        return collision ? (imported ? "reMarkable" : "This device") : nil
    }

    /// A folder badge represents its whole subtree, excluding Trash. Membership
    /// uses identities, so unrelated same-name folders never share a count.
    var activeNotebookCountsByFolder: [UUID: Int] {
        let nodes = notebookFolders
        var counts = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for book in notebooks where book.deletedAt == nil {
            if let id = book.folderID, counts[id] != nil { counts[id, default: 0] += 1 }
        }
        for node in orderedFolders.reversed() {
            let descendants = counts[node.id, default: 0]
            if let parent = node.parentID { counts[parent, default: 0] += descendants }
        }
        return counts
    }

    func childFolders(of parentID: UUID?) -> [NotebookFolder] {
        notebookFolders.filter { $0.parentID == parentID }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }

    var orderedFolders: [NotebookFolder] {
        // Iterative traversal also keeps deeply nested imported trees off the stack.
        let children = Dictionary(grouping: notebookFolders, by: \.parentID).mapValues { values in
            values.sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            }
        }
        var result: [NotebookFolder] = [], pending = Array((children[nil] ?? []).reversed())
        while let node = pending.popLast() {
            result.append(node); pending.append(contentsOf: (children[node.id] ?? []).reversed())
        }
        return result
    }

    func containsFolder(_ child: UUID, inside ancestor: UUID) -> Bool {
        folderAncestors(child).contains { $0.id == ancestor }
    }

    /// Legacy labels are literal names: a slash in a name never invents ancestry.
    /// New archives carry explicit identities and must validate before mutation.
    mutating func prepareFolders() throws {
        guard (1...Library.currentVersion).contains(version), version >= 5 || sourceArchives == nil,
              version >= 11 || deletedFolderIDs == nil,
              version >= 20 || shredder == nil,
              deletedFolderIDs == nil || folderNodes != nil else { throw FolderError.invalid }
        let pages = notebooks.flatMap(\.pages).flatMap(\.archivePages)
        for book in notebooks {
            if let name = book.coverDesign?.photo, !NotebookCoverDesign.validPhotoName(name) {
                throw FolderError.invalid
            }
        }
        if version < 21 {
            let retained = shredder?.records.flatMap { [$0.original, $0.lastAnnotatedRemnant].compactMap { $0 } } ?? []
            guard !pages.contains(where: { $0.imageBackground != nil }),
                  !retained.flatMap(\.archivePages).contains(where: { $0.imageBackground != nil })
            else { throw FolderError.invalid }
        }
        if pages.contains(where: { !($0.pageLinks?.isEmpty ?? true) }) {
            guard version >= 19, Set(notebooks.map(\.id)).count == notebooks.count else { throw FolderError.invalid }
        }
        guard version >= 18 || !pages.contains(where: { page in
            page.layers.contains { ($0.fineliners ?? []).contains { $0.darkenOpacity != nil } }
        }) else { throw HighlighterError.invalid }
        guard version >= 17 || !pages.contains(where: { page in
            page.layers.contains { ($0.fineliners ?? []).contains { $0.sourceBasis != nil } }
        }) else { throw HighlighterError.invalid }
        guard version >= 16 || !pages.contains(where: { page in
            page.layers.contains { ($0.fineliners ?? []).contains { $0.contours != nil || $0.originalPaintOrder != nil } }
        }) else { throw HighlighterError.invalid }
        guard version >= 15 || (!notebooks.contains(where: { $0.coverPage != nil || $0.lastOpenedAt != nil })
            && !pages.contains(where: { page in
                page.layers.contains { layer in
                    (layer.fineliners ?? []).contains { $0.eraseMasks != nil }
                        || (layer.highlights ?? []).contains { $0.eraseMasks != nil }
                }
            })) else { throw FolderError.invalid }
        guard version >= 14 || !pages.contains(where: { $0.sizing != nil }) else { throw FolderError.invalid }
        guard version >= 13 || !pages.contains(where: { $0.originalTemplateVisible != nil }) else { throw FolderError.invalid }
        guard pages.allSatisfy({ $0.originalTemplateVisible == nil || ($0.pdf != nil && $0.referenceArtwork == nil) }) else { throw FolderError.invalid }
        // Older readers would silently lose the ink/text stacking plane or
        // signed source rendering coordinates. Do not accept a downgraded file.
        guard version >= 12 || !pages.contains(where: { page in
            page.layers.contains { layer in
                layer.belowText != nil || (layer.highlights ?? []).contains { $0.renderBasis != nil }
            }
        }) else { throw HighlighterError.invalid }
        guard version >= 6 || !pages.contains(where: \.hasHighlighter) else { throw HighlighterError.invalid }
        guard version >= 7 || !pages.contains(where: { $0.referenceArtwork != nil }) else { throw FolderError.invalid }
        guard version >= 8 || !pages.contains(where: { ($0.quickNotes ?? []).contains { $0.crop != nil } }) else { throw FolderError.invalid }
        guard version >= 9 || !pages.contains(where: \.hasFineliner) else { throw HighlighterError.invalid }
        // Older readers require two points and cannot preserve a tap mark.
        guard version >= 10 || !pages.contains(where: { page in
            page.layers.contains { ($0.fineliners ?? []).contains { $0.points.count == 1 } }
        }) else { throw HighlighterError.invalid }
        for page in pages {
            if let links = page.pageLinks {
                guard links.allSatisfy(\.hasValidPosition), Set(links.map(\.id)).count == links.count
                else { throw FolderError.invalid }
            }
            var paintOrder = Set<Int>()
            for layer in page.layers {
                try layer.validateInk()
                for order in (layer.fineliners ?? []).compactMap(\.originalPaintOrder) {
                    guard layer.belowText == true, paintOrder.insert(order).inserted else { throw HighlighterError.invalid }
                }
            }
        }
        if folderNodes == nil {
            guard notebooks.allSatisfy({ $0.folderID == nil }) else { throw FolderError.invalid }
            var nodes: [NotebookFolder] = [], byName: [String: UUID] = [:]
            for name in folders + notebooks.compactMap(\.folder) where byName[name] == nil {
                let node = NotebookFolder(name: name); nodes.append(node); byName[name] = node.id
            }
            for index in notebooks.indices { notebooks[index].folderID = notebooks[index].folder.flatMap { byName[$0] } }
            folderNodes = nodes
        } else if version < 4 { throw FolderError.invalid }
        try validateFolders()
        version = Library.currentVersion
        refreshFolderLabels()
    }

    func validateFolders() throws {
        let nodes = notebookFolders
        let deleted = deletedFolderIDs ?? []
        guard deleted.count <= 100_000, Set(deleted).count == deleted.count,
              Set(deleted).isDisjoint(with: Set(nodes.map(\.id))) else { throw FolderError.invalid }
        guard nodes.count <= 10_000, Set(nodes.map(\.id)).count == nodes.count else { throw FolderError.invalid }
        let sourceIDs = nodes.compactMap(\.remarkableID)
        guard Set(sourceIDs).count == sourceIDs.count else { throw FolderError.invalid }
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for node in nodes {
            var visited = Set<UUID>(), current: UUID? = node.id
            while let id = current {
                guard visited.insert(id).inserted, visited.count <= 100, let parent = byID[id] else { throw FolderError.invalid }
                current = parent.parentID
            }
        }
        guard notebooks.allSatisfy({ book in
            if let id = book.folderID { return byID[id] != nil }
            return book.folder == nil
        }) else { throw FolderError.invalid }
    }

    mutating func refreshFolderLabels() {
        var paths: [UUID: [String]] = [:]
        for node in orderedFolders { paths[node.id] = (node.parentID.flatMap { paths[$0] } ?? []) + [node.name] }
        let labels = paths.mapValues { $0.joined(separator: " / ") }
        folders = Array(Set(labels.values)).sorted()
        for index in notebooks.indices { notebooks[index].folder = notebooks[index].folderID.flatMap { labels[$0] } }
    }

    /// Join case-insensitive siblings when there is one unambiguous imported
    /// folder and one local counterpart. Keep the tablet identity on the survivor.
    @discardableResult mutating func unifyImportedFolders() throws -> Bool {
        var candidate = self
        var changed = false
        var removed = Set<UUID>()
        while true {
            let siblings = Dictionary(grouping: candidate.notebookFolders) { $0.parentID }
            var replacements: [UUID: UUID] = [:]
            for group in siblings.values {
                let names = Dictionary(grouping: group) {
                    $0.name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                }
                for pair in names.values where pair.count == 2 {
                    guard let imported = pair.first(where: { $0.remarkableID != nil }),
                          let local = pair.first(where: { $0.remarkableID == nil }) else { continue }
                    replacements[local.id] = imported.id
                }
            }
            guard !replacements.isEmpty else { break }
            changed = true
            removed.formUnion(replacements.keys)
            candidate.folderNodes = candidate.notebookFolders.compactMap { original in
                guard replacements[original.id] == nil else { return nil }
                var folder = original
                if let parent = folder.parentID, let replacement = replacements[parent] { folder.parentID = replacement }
                return folder
            }
            for index in candidate.notebooks.indices {
                if let id = candidate.notebooks[index].folderID, let replacement = replacements[id] {
                    candidate.notebooks[index].folderID = replacement
                }
            }
        }
        guard changed else { return false }
        candidate.deletedFolderIDs = Array(Set(candidate.deletedFolderIDs ?? []).union(removed)).sorted { $0.uuidString < $1.uuidString }
        try candidate.validateFolders()
        candidate.refreshFolderLabels()
        self = candidate
        return true
    }

    /// Staged on a value copy before asset writes or live library changes.
    /// Repeated tablet imports reuse source identities; unrelated same-name folders
    /// remain distinct. Existing user renames/moves always keep their local values.
    mutating func mergeFolders(from incoming: Library, mergeLegacyNames: Bool = false) throws -> [UUID: UUID] {
        try validateFolders(); try incoming.validateFolders()
        var mapping: [UUID: UUID] = [:]
        var nodes = notebookFolders
        var byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var bySource: [UUID: NotebookFolder] = [:], legacyRoots: [String: NotebookFolder] = [:]
        for node in nodes {
            if let source = node.remarkableID { bySource[source] = node }
            else if node.parentID == nil, legacyRoots[node.name] == nil { legacyRoots[node.name] = node }
        }
        for node in incoming.orderedFolders {
            let existing: NotebookFolder?
            if let source = node.remarkableID { existing = bySource[source] }
            else {
                existing = byID[node.id].flatMap { $0.remarkableID == nil ? $0 : nil } ??
                    (mergeLegacyNames && node.parentID == nil ? legacyRoots[node.name] : nil)
            }
            if let existing { mapping[node.id] = existing.id; continue }
            var copy = node
            if byID[copy.id] != nil { copy.id = UUID() }
            if let parent = node.parentID {
                guard let mapped = mapping[parent] else { throw FolderError.invalid }
                copy.parentID = mapped
            }
            nodes.append(copy); byID[copy.id] = copy; mapping[node.id] = copy.id
            if let source = copy.remarkableID { bySource[source] = copy }
            else if copy.parentID == nil, legacyRoots[copy.name] == nil { legacyRoots[copy.name] = copy }
        }
        folderNodes = nodes
        mergeFolderDeletionHistory(from: incoming)
        try validateFolders()
        return mapping
    }

    /// Explicit import/keep-both retains live folders while carrying unrelated
    /// deletion history. It never deletes current folders as a side effect.
    mutating func mergeFolderDeletionHistory(from incoming: Library) {
        let deleted = Set(deletedFolderIDs ?? []).union(incoming.deletedFolderIDs ?? [])
            .subtracting(notebookFolders.map(\.id))
        deletedFolderIDs = deleted.isEmpty ? nil : deleted.sorted { $0.uuidString < $1.uuidString }
    }
}

extension NotebookStore {
    func deleteEmptyFolder(_ id: UUID) throws {
        guard library.folder(id) != nil else { throw FolderError.invalid }
        guard !library.notebooks.contains(where: { $0.folderID == id }),
              !library.notebookFolders.contains(where: { $0.parentID == id }) else { throw FolderError.notEmpty }
        var candidate = library
        candidate.folderNodes = candidate.notebookFolders.filter { $0.id != id }
        candidate.deletedFolderIDs = Array(Set(candidate.deletedFolderIDs ?? []).union([id]))
            .sorted { $0.uuidString < $1.uuidString }
        try candidate.prepareFolders()
        library = candidate; scheduleSave()
    }
    @discardableResult func addFolder(_ name: String, parentID: UUID? = nil) -> UUID? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, parentID == nil || library.folder(parentID!) != nil else { return nil }
        if let existing = library.childFolders(of: parentID).first(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            return existing.id
        }
        var candidate = library
        let node = NotebookFolder(name: clean, parentID: parentID)
        candidate.folderNodes = candidate.notebookFolders + [node]
        do { try candidate.prepareFolders() } catch { self.error = error.localizedDescription; return nil }
        library = candidate; scheduleSave(); return node.id
    }

    func moveNotebook(_ id: UUID, to folderID: UUID?) {
        guard folderID == nil || library.folder(folderID!) != nil else { return }
        let label = folderID.map { library.folderPath($0) }
        edit(id) { $0.folderID = folderID; $0.folder = label }
    }

    func renameFolder(_ id: UUID, to name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw FolderError.emptyName }
        guard let index = library.folderNodes?.firstIndex(where: { $0.id == id }) else { throw FolderError.invalid }
        library.folderNodes?[index].name = clean
        library.refreshFolderLabels(); scheduleSave()
    }

    func moveFolder(_ id: UUID, to parentID: UUID?) throws {
        guard let index = library.folderNodes?.firstIndex(where: { $0.id == id }),
              parentID == nil || library.folder(parentID!) != nil else { throw FolderError.invalid }
        if let parentID, library.containsFolder(parentID, inside: id) { throw FolderError.cycle }
        var candidate = library; candidate.folderNodes?[index].parentID = parentID
        try candidate.prepareFolders()
        library = candidate; scheduleSave()
    }
}
