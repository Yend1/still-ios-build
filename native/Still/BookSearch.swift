import PDFKit
import SwiftUI

struct ReadingSearchHit: Decodable, Identifiable {
    let position: ReadingPosition
    let snippet: String
    var id: ReadingPosition { position }
}

struct ReadingSearchResults {
    static let limit = 100
    let hits: [ReadingSearchHit]
    let limited: Bool

    init(_ matches: [ReadingSearchHit]) {
        hits = Array(matches.prefix(Self.limit))
        limited = matches.count > Self.limit
    }
}

struct BookSearchSource {
    let find: @MainActor (String) async throws -> ReadingSearchResults

    static func pdf(_ source: URL) -> Self {
        Self { query in
            let loading = Task.detached(priority: .userInitiated) {
                guard let pdf = PDFDocument(url: source), !pdf.isLocked else {
                    throw BookError.invalid("Couldn’t read the text in this PDF.")
                }
                let words = query.split(whereSeparator: \.isWhitespace)
                guard !words.isEmpty else { return ReadingSearchResults([]) }
                let pattern = try NSRegularExpression(
                    pattern: words.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+"),
                    options: .caseInsensitive)
                var matches: [ReadingSearchHit] = []
                for page in 0..<pdf.pageCount {
                    try Task.checkCancellation()
                    guard let text = pdf.page(at: page)?.string else { continue }
                    let full = text as NSString
                    pattern.enumerateMatches(in: text, range: NSRange(location: 0, length: full.length)) { result, _, stop in
                        guard let range = result?.range else { return }
                        let start = max(0, range.location - 35)
                        let end = min(full.length, NSMaxRange(range) + 50)
                        let window = full.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
                        let snippet = full.substring(with: window).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        let excerpt = (window.location > 0 ? "…" : "") + snippet + (NSMaxRange(window) < full.length ? "…" : "")
                        matches.append(ReadingSearchHit(position: ReadingPosition(section: page, offset: range.location), snippet: excerpt))
                        if matches.count > ReadingSearchResults.limit { stop.pointee = true }
                    }
                    if matches.count > ReadingSearchResults.limit { break }
                }
                return ReadingSearchResults(matches)
            }
            return try await withTaskCancellationHandler(operation: { try await loading.value }, onCancel: { loading.cancel() })
        }
    }
}

struct BookSearchView: View {
    @Environment(\.dismiss) private var dismiss
    let format: BookFormat
    let source: BookSearchSource
    let select: (ReadingPosition) -> Void
    @State private var query = ""
    @State private var results: ReadingSearchResults?
    @State private var failure: String?

    private var term: String { String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }

    var body: some View {
        NavigationStack {
            List {
                if term.isEmpty {
                    Text("Enter a word or phrase.").foregroundStyle(.secondary)
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else if let results {
                    if results.hits.isEmpty {
                        ContentUnavailableView.search(text: term)
                    } else {
                        ForEach(results.hits) { hit in
                            Button { select(hit.position) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    if format != .txt {
                                        Text(format == .pdf ? "Page \(hit.position.section + 1)" : "Section \(hit.position.section + 1)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(hit.snippet).foregroundStyle(.primary)
                                }
                            }
                        }
                        if results.limited { Text("Showing the first 100 matches.").foregroundStyle(.secondary) }
                    }
                } else {
                    ProgressView("Searching…")
                }
            }
            .navigationTitle("Find in book")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a word or phrase")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Palette.accent)
        .task(id: term) {
            results = nil
            failure = nil
            guard !term.isEmpty else { return }
            let query = term
            do {
                try await Task.sleep(for: .milliseconds(250))
                let found = try await source.find(query)
                try Task.checkCancellation()
                results = found
            } catch is CancellationError {} catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
