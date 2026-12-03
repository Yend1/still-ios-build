import Foundation

struct ShredQueueItem: Identifiable, Equatable {
    let bookID: UUID
    let pageID: UUID
    let title: String
    let pageNumber: Int
    let markedAsNotebook: Bool
    var progress: Double
    var id: UUID { pageID }
    var notebookID: UUID { bookID }
    var seed: UInt64 { ShredderLedger.seed(pageID) }
}

struct ShredBinEntry: Identifiable, Equatable {
    let bookID: UUID
    let pageID: UUID
    let title: String
    let pageNumber: Int
    let consumedFraction: Double
    let clearedThrough: Double
    let revision: Int
    var id: UUID { pageID }
    var notebookID: UUID { bookID }
    var seed: UInt64 { ShredderLedger.seed(pageID) }
}

struct ShredderLedger: Codable, Equatable {
    struct Mark: Codable, Equatable {
        var bookID: UUID
        var pageID: UUID
        var number: Int
        var bundleID: UUID?
    }
    struct Record: Codable, Equatable {
        var bookID: UUID
        var original: NotePage
        var pageNumber: Int
        var bundleID: UUID?
        var fraction: Double = 0
        var clearedThrough: Double?
        var revision = 0
        var expectedInkRevision: Int?
        var lastAnnotatedRemnant: NotePage?
        var trashedAt: Date?
        var recoveredCopyID: UUID?
        var archivedPages: [NotePage] { [original] + [lastAnnotatedRemnant].compactMap { $0 } }
    }
    var marks: [Mark] = []
    var records: [Record] = []
    var isEmpty: Bool { marks.isEmpty && records.isEmpty }
    func contents(of bookID: UUID) -> Self {
        Self(marks: marks.filter { $0.bookID == bookID }, records: records.filter { $0.bookID == bookID })
    }
    mutating func replaceBooks(_ ids: Set<UUID>, from incoming: Self) {
        marks.removeAll { ids.contains($0.bookID) }
        records.removeAll { ids.contains($0.bookID) }
        marks += incoming.marks.filter { ids.contains($0.bookID) }
        records += incoming.records.filter { ids.contains($0.bookID) }
    }
    static func seed(_ id: UUID) -> UInt64 {
        id.uuidString.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
    mutating func remapArchivedAssets(_ names: [String: String]) throws {
        for i in records.indices {
            try records[i].original.remapAssets(names)
            try records[i].lastAnnotatedRemnant?.remapAssets(names)
        }
    }
}

extension Library {
    func validateShredder() throws {
        guard let ledger = shredder else { return }
        let validBooks = Set(notebooks.map(\.id))
        var pending = Set<String>(), bins = Set<String>()
        for mark in ledger.marks {
            guard validBooks.contains(mark.bookID), mark.number > 0,
                  pending.insert(mark.bookID.uuidString + mark.pageID.uuidString).inserted else { throw ShredError.invalidArchive }
        }
        for record in ledger.records {
            guard (record.clearedThrough ?? 0) >= 0, (record.clearedThrough ?? 0) <= record.fraction,
                  validBooks.contains(record.bookID), record.pageNumber > 0, record.revision > 0,
                  record.fraction.isFinite, record.fraction > 0, record.fraction <= 1,
                  bins.insert(record.bookID.uuidString + record.original.id.uuidString).inserted else { throw ShredError.invalidArchive }
        }
    }

    /// Restoring a backup makes notebook copies. Retained originals and queue entries follow those new identities.
    mutating func importShredder(from source: Library, copies: [Notebook], assets: [String: String]) throws {
        guard var incoming = source.shredder else { return }
        try source.validateShredder()
        guard source.notebooks.count == copies.count else { throw ShredError.invalidArchive }
        var identities: [UUID: NotebookCopyIDs] = [:]
        for (old, new) in zip(source.notebooks, copies) {
            var pages: [UUID: UUID] = [:]
            for (a, b) in zip(old.pages, new.pages) { pages[a.id] = b.id }
            for record in incoming.records where record.bookID == old.id && pages[record.original.id] == nil {
                pages[record.original.id] = old.id == new.id ? record.original.id : UUID()
            }
            identities[old.id] = NotebookCopyIDs(notebookID: new.id, pages: pages)
        }
        try incoming.remapArchivedAssets(assets)
        for i in incoming.records.indices {
            let old = incoming.records[i]
            guard let book = identities[old.bookID], let pageID = book.pages[old.original.id] else { throw ShredError.invalidArchive }
            incoming.records[i].bookID = book.notebookID
            incoming.records[i].original.id = pageID
            incoming.records[i].original.remapPageLinks(identities)
            incoming.records[i].lastAnnotatedRemnant?.id = pageID
            incoming.records[i].lastAnnotatedRemnant?.remapPageLinks(identities)
            incoming.records[i].recoveredCopyID = old.recoveredCopyID.flatMap { book.pages[$0] }
        }
        incoming.marks = incoming.marks.compactMap { original in
            guard let book = identities[original.bookID], let page = book.pages[original.pageID] else { return nil }
            var mark = original; mark.bookID = book.notebookID; mark.pageID = page; return mark
        }
        var merged = shredder ?? ShredderLedger()
        merged.marks += incoming.marks; merged.records += incoming.records
        shredder = merged
    }
}

enum ShredError: LocalizedError {
    case sourceUnavailable, notMarked, invalidFraction, invalidArchive
    var errorDescription: String? {
        switch self {
        case .sourceUnavailable: return "This page is unavailable or protected."
        case .notMarked: return "Mark this page before feeding it."
        case .invalidFraction: return "The paper position could not be saved."
        case .invalidArchive: return "The saved shredder record could not be read."
        }
    }
}

extension NotebookStore {
    var shredQueue: [ShredQueueItem] {
        guard let ledger = library.shredder, !ledger.marks.isEmpty, let locked = NotebookPIN.lockedNotebookIDs() else { return [] }
        return ledger.marks.compactMap { mark in
            guard !locked.contains(mark.bookID), let book = notebook(mark.bookID), book.deletedAt == nil,
                  book.pages.contains(where: { $0.id == mark.pageID }) else { return nil }
            let record = ledger.records.first { $0.bookID == mark.bookID && $0.original.id == mark.pageID }
            guard record?.fraction != 1 else { return nil }
            return ShredQueueItem(bookID: mark.bookID, pageID: mark.pageID, title: book.title, pageNumber: mark.number,
                                  markedAsNotebook: mark.bundleID != nil, progress: record?.fraction ?? 0)
        }
    }

    var shredBinEntries: [ShredBinEntry] {
        guard let ledger = library.shredder, !ledger.records.isEmpty, let locked = NotebookPIN.lockedNotebookIDs() else { return [] }
        return ledger.records.compactMap { record in
            guard record.fraction > (record.clearedThrough ?? 0), !locked.contains(record.bookID), let book = notebook(record.bookID),
                  book.deletedAt == nil || book.deletedAt == record.trashedAt else { return nil }
            return ShredBinEntry(bookID: record.bookID, pageID: record.original.id, title: book.title,
                                 pageNumber: record.pageNumber, consumedFraction: record.fraction, clearedThrough: record.clearedThrough ?? 0,
                                 revision: record.revision)
        }
    }

    func emptyShredderBin() throws {
        try requireWritableLibrary()
        let visible = Dictionary(grouping: shredBinEntries, by: \.bookID).mapValues { Set($0.map(\.pageID)) }
        guard !visible.isEmpty, var ledger = library.shredder else { return }
        for index in ledger.records.indices where visible[ledger.records[index].bookID]?.contains(ledger.records[index].original.id) == true {
            ledger.records[index].clearedThrough = ledger.records[index].fraction
        }
        var candidate = library
        candidate.shredder = ledger
        try commitShredderLibrary(candidate)
    }

    func shredOriginal(bookID: UUID, pageID: UUID) -> NotePage? {
        guard !NotebookPIN.isLocked(bookID), let book = notebook(bookID), let ledger = library.shredder else { return nil }
        if let record = ledger.records.first(where: { $0.bookID == bookID && $0.original.id == pageID }) {
            return book.deletedAt == nil || book.deletedAt == record.trashedAt ? record.original : nil
        }
        guard book.deletedAt == nil, ledger.marks.contains(where: { $0.bookID == bookID && $0.pageID == pageID }) else { return nil }
        return book.pages.first { $0.id == pageID }
    }

    func isMarkedForShredding(bookID: UUID, pageID: UUID? = nil) -> Bool {
        guard let book = notebook(bookID), book.deletedAt == nil, let ledger = library.shredder else { return false }
        let marks = ledger.marks.filter { $0.bookID == bookID }
        guard !marks.isEmpty, !NotebookPIN.isLocked(bookID) else { return false }
        if let pageID { return marks.contains { $0.pageID == pageID } }
        guard !book.pages.isEmpty else { return false }
        return Set(book.pages.map(\.id)).isSubset(of: Set(marks.filter { $0.bundleID != nil }.map(\.pageID)))
    }

    func markForShredding(bookID: UUID, pageID: UUID? = nil) throws {
        try requireWritableLibrary()
        guard !NotebookPIN.isLocked(bookID), let book = notebook(bookID), book.deletedAt == nil, !book.pages.isEmpty else { throw ShredError.sourceUnavailable }
        guard !isMarkedForShredding(bookID: bookID, pageID: pageID) else { return }
        var ledger = library.shredder ?? ShredderLedger()
        let batch: UUID?
        if let pageID {
            guard book.pages.contains(where: { $0.id == pageID }) else { throw ShredError.sourceUnavailable }
            batch = nil
        } else {
            batch = ledger.marks.first(where: { $0.bookID == bookID && $0.bundleID != nil })?.bundleID ?? UUID()
            ledger.marks.removeAll { $0.bookID == bookID }
        }
        for (index, page) in book.pages.enumerated() where pageID == nil || pageID == page.id {
            // A notebook recovered from ordinary Trash may contain a fresh, intact copy of this page.
            if let past = ledger.records.firstIndex(where: { $0.bookID == bookID && $0.original.id == page.id && $0.fraction == 1 }) {
                ledger.records.remove(at: past)
            }
            ledger.marks.append(.init(bookID: bookID, pageID: page.id, number: index + 1, bundleID: batch))
        }
        library.shredder = ledger
        scheduleSave(immediately: true)
    }

    func unmarkForShredding(bookID: UUID, pageID: UUID? = nil) throws {
        try requireWritableLibrary()
        guard !NotebookPIN.isLocked(bookID), var ledger = library.shredder else { return }
        let previous = ledger.marks.count
        ledger.marks.removeAll { $0.bookID == bookID && (pageID == nil || pageID == $0.pageID) }
        guard ledger.marks.count != previous else { return }
        library.shredder = ledger
        scheduleSave(immediately: true)
    }

    func nextShredderCut(bookID: UUID, pageID: UUID, to fraction: Double) throws -> ShredderCut? {
        try requireWritableLibrary()
        guard fraction.isFinite, (0...1).contains(fraction) else { throw ShredError.invalidFraction }
        guard !NotebookPIN.isLocked(bookID), let bookIndex = library.notebooks.firstIndex(where: { $0.id == bookID }),
              let ledger = library.shredder else { throw ShredError.sourceUnavailable }
        let before = library.notebooks[bookIndex]
        let prior = ledger.records.first { $0.bookID == bookID && $0.original.id == pageID }
        if let prior, prior.fraction >= fraction { return nil }
        guard before.deletedAt == nil, let i = before.pages.firstIndex(where: { $0.id == pageID }) else { throw ShredError.sourceUnavailable }
        guard let mark = ledger.marks.first(where: { $0.bookID == bookID && $0.pageID == pageID }) else { throw ShredError.notMarked }
        guard fraction > 0 else { return nil }
        return ShredderCut(mark: mark, page: before.pages[i], prior: prior, fraction: fraction,
                           assets: assets, warm: library.preferences.warmPaper)
    }

    func advanceShredding(bookID: UUID, pageID: UUID, to fraction: Double) throws {
        guard let cut = try nextShredderCut(bookID: bookID, pageID: pageID, to: fraction) else { return }
        try commitShredderCut(cut.prepare(), synchronously: true)
    }

    /// A worker result can arrive after a stop, a lock, or another editor's
    /// change. Only publish it over the same live page and starting cut.
    func commitShredderCut(_ prepared: ShredderCut.Result, synchronously: Bool) throws {
        var committed = false
        defer { if !committed { prepared.discard() } }
        try requireWritableLibrary()
        let cut = prepared.cut, mark = cut.mark
        let bookID = mark.bookID, pageID = mark.pageID, fraction = cut.fraction, page = cut.page
        guard !NotebookPIN.isLocked(bookID), let bookIndex = library.notebooks.firstIndex(where: { $0.id == bookID }),
              var ledger = library.shredder else { throw ShredError.sourceUnavailable }
        let before = library.notebooks[bookIndex]
        let past = ledger.records.firstIndex { $0.bookID == bookID && $0.original.id == pageID }
        guard before.deletedAt == nil, let i = before.pages.firstIndex(where: { $0.id == pageID }),
              ledger.marks.contains(mark), before.pages[i] == page,
              past.map({ ledger.records[$0] }) == cut.prior else { throw ShredError.sourceUnavailable }
        var record = cut.prior ?? .init(bookID: bookID, original: page, pageNumber: mark.number, bundleID: mark.bundleID)
        record.bundleID = mark.bundleID
        if let revision = record.expectedInkRevision, revision != page.inkRevision || !page.text.isEmpty || !(page.quickNotes ?? []).isEmpty {
            record.lastAnnotatedRemnant = page
        }
        var candidate = library
        var book = before
        let now = Date()
        if let remaining = prepared.remnant {
            book.pages[i] = remaining
            record.expectedInkRevision = remaining.inkRevision
        } else {
            ledger.marks.removeAll { $0.bookID == bookID && $0.pageID == pageID }
            if book.pages.count > 1 {
                _ = book.removePage(at: i)
            } else if let batch = mark.bundleID {
                // Keep a usable complete book in ordinary Trash as well as the individual retained sources.
                let others = ledger.records.filter { $0.bookID == bookID && $0.bundleID == batch && $0.fraction == 1 }
                book.pages = (others + [record]).sorted { $0.pageNumber < $1.pageNumber }.map(\.original)
                book.lastPage = 0; book.deletedAt = now; record.trashedAt = now
                for index in ledger.records.indices where ledger.records[index].bookID == bookID {
                    ledger.records[index].trashedAt = now
                }
            } else {
                book.pages = [.devicePaper(page.paper)]; book.lastPage = 0; book.outline = nil
            }
        }
        record.revision += 1; record.fraction = fraction
        if let past { ledger.records[past] = record } else { ledger.records.append(record) }
        book.modifiedAt = now
        candidate.notebooks[bookIndex] = book; candidate.shredder = ledger
        if synchronously {
            try commitShredderLibrary(candidate)
        } else {
            library = candidate
            scheduleSave(immediately: true)
        }
        committed = true
    }

    /// Restore in place after complete removal. A live partial receives its original alongside it.
    @discardableResult func restoreShreddedPage(bookID: UUID, pageID: UUID) throws -> UUID {
        guard !NotebookPIN.isLocked(bookID), var ledger = library.shredder,
              let b = library.notebooks.firstIndex(where: { $0.id == bookID }),
              let r = ledger.records.firstIndex(where: { $0.bookID == bookID && $0.original.id == pageID }) else { throw ShredError.sourceUnavailable }
        let record = ledger.records[r]
        var book = library.notebooks[b], actual = pageID
        guard book.deletedAt == nil || book.deletedAt == record.trashedAt else { throw ShredError.sourceUnavailable }
        try PageRenderer.validateAssets(page: record.original, assets: assets)
        if let deletion = book.deletedAt, deletion == record.trashedAt {
            book.deletedAt = nil
            let restored = Set(book.pages.map(\.id))
            ledger.records.removeAll { $0.bookID == bookID && restored.contains($0.original.id) }
        } else if let live = book.pages.firstIndex(where: { $0.id == pageID }) {
            if record.fraction < 1 {
                if let existing = record.recoveredCopyID, book.pages.contains(where: { $0.id == existing }) { return existing }
                var copy = record.original
                actual = UUID(); copy.id = actual; copy.renewQuickNoteIdentities(); copy.renewPageLinkIDs()
                copy.remapPageLinks([bookID: NotebookCopyIDs(notebookID: bookID, pages: [pageID: actual])])
                book.pages.insert(copy, at: live + 1)
                ledger.records[r].recoveredCopyID = actual
            } else {
                // Trash recovery already reinstated this intact page.
                ledger.records.remove(at: r)
            }
        } else {
            book.pages.insert(record.original, at: min(book.pages.count, max(0, record.pageNumber - 1)))
            ledger.records.remove(at: r)
        }
        book.lastPage = book.pages.firstIndex { $0.id == actual } ?? book.lastPage
        book.modifiedAt = Date()
        var candidate = library; candidate.notebooks[b] = book; candidate.shredder = ledger
        try commitShredderLibrary(candidate)
        return actual
    }
}
