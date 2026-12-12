import Foundation
import SwiftUI

struct NotebookSearchHit: Identifiable, Equatable {
    var id: String { "\(bookID)-\(pageID)" }
    var bookID: UUID
    var pageID: UUID
    var pageIndex: Int
    var title: String
    var source: String
    var before: String
    var match: String
    var after: String
}

enum NotebookSearch {
    struct Results {
        var hits: [NotebookSearchHit]
        var total: Int
        static let empty = Results(hits: [], total: 0)
    }

    struct LibraryInput: Equatable {
        let query: String
        let books: [Notebook]
        let locked: Set<UUID>?
    }

    struct LibraryResult {
        let input: LibraryInput
        let matchingIDs: Set<UUID>
        let pages: Results
    }

    static func scan(_ input: LibraryInput) -> LibraryResult {
        var matches = Set<UUID>()
        var readable: [Notebook] = []
        for book in input.books {
            guard !Task.isCancelled else { break }
            if input.locked?.contains(book.id) == false {
                if self.matches(book, query: input.query) {
                    readable.append(book)
                    matches.insert(book.id)
                }
            } else if book.title.localizedCaseInsensitiveContains(input.query) {
                matches.insert(book.id)
            }
        }
        return LibraryResult(input: input, matchingIDs: matches, pages: pages(in: readable, query: input.query, limit: 20))
    }
    private static func terms(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map(String.init) }
    private static func includes(_ text: String, _ terms: [String]) -> Bool {
        terms.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
    static func matches(_ book: Notebook, query: String) -> Bool {
        var pending = terms(query)
        func match(_ text: String) {
            pending.removeAll { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        for text in [book.title, book.subtitle, book.folder ?? ""] + book.tags { match(text) }
        for page in book.pages where !pending.isEmpty {
            guard !Task.isCancelled else { return false }
            for text in [page.customName ?? "", page.text, page.positionedText, page.recognizedText, page.sourceText ?? "", page.quickNoteSearchText] + page.tags { match(text) }
        }
        return pending.isEmpty
    }
    static func pages(in books: [Notebook], query: String, limit: Int = 100) -> Results {
        let terms = terms(query)
        guard let first = terms.first else { return Results(hits: [], total: 0) }
        var hits: [NotebookSearchHit] = [], total = 0
        for book in books.filter({ $0.deletedAt == nil }).sorted(by: { $0.modifiedAt > $1.modifiedAt }) {
            for (index, page) in book.pages.enumerated() {
                guard !Task.isCancelled else { return .empty }
                let candidates = [("Page name", page.customName ?? ""), ("Typed notes", page.text), ("Converted text", page.positionedText), ("Handwriting", page.recognizedText), ("Document text", page.sourceText ?? ""), ("Page tags", page.tags.joined(separator: " ")), ("Placed quick note", page.quickNoteSearchText)]
                guard let candidate = candidates.first(where: { includes($0.1, terms) }),
                      let range = candidate.1.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                total += 1
                if hits.count >= limit { continue }
                let start = candidate.1.index(range.lowerBound, offsetBy: -55, limitedBy: candidate.1.startIndex) ?? candidate.1.startIndex
                let end = candidate.1.index(range.upperBound, offsetBy: 55, limitedBy: candidate.1.endIndex) ?? candidate.1.endIndex
                hits.append(NotebookSearchHit(bookID: book.id, pageID: page.id, pageIndex: index, title: book.title, source: candidate.0,
                    before: (start == candidate.1.startIndex ? "" : "…") + String(candidate.1[start..<range.lowerBound]),
                    match: String(candidate.1[range]), after: String(candidate.1[range.upperBound..<end]) + (end == candidate.1.endIndex ? "" : "…")))
            }
        }
        return Results(hits: hits, total: total)
    }
}

struct SearchHitRow: View {
    let hit: NotebookSearchHit
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(hit.title).font(.system(size: 21, design: .serif))
                Spacer()
                Text("Page \(hit.pageIndex + 1)").font(.caption.monospaced()).foregroundStyle(Palette.muted)
            }
            (Text(hit.before) + Text(hit.match).bold().foregroundColor(Palette.accent) + Text(hit.after)).font(.system(size: 13)).foregroundStyle(Palette.muted).lineLimit(3)
            Text(hit.source.uppercased()).font(.system(size: 8, design: .monospaced)).tracking(1.5).foregroundStyle(Palette.muted)
        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
}
