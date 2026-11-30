#if DEBUG && targetEnvironment(simulator)
import SwiftUI

struct FocusedReaderFixture: View {
    static let root: URL? = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--focused-reader-tests"),
              let value = process.environment["STILL_FOCUSED_RUN"],
              let id = UUID(uuidString: value) else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }()

    private let directory: URL
    @StateObject private var shelf: Bookshelf
    @State private var book: ReadingBook?
    @State private var failure: String?

    init(root: URL) {
        directory = root
        _shelf = StateObject(wrappedValue: Bookshelf(root: root.appendingPathComponent("books")))
    }

    var body: some View {
        Text(failure ?? "Opening test book")
            .fullScreenCover(item: $book) { BookReaderView(shelf: shelf, book: $0) }
            .task {
                do {
                    guard let encoded = ProcessInfo.processInfo.environment["STILL_FOCUSED_EPUB"],
                          let bytes = Data(base64Encoded: encoded) else {
                        throw BookError.invalid("Missing test EPUB")
                    }
                    let source = directory.appendingPathComponent("Landscape Test.epub")
                    try bytes.write(to: source)
                    book = try await shelf.importBook(source)
                } catch {
                    failure = error.localizedDescription
                }
            }
    }
}
#endif
