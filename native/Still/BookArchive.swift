import Foundation
import WebKit

@MainActor
final class BookArchive: NSObject, WKNavigationDelegate {
    struct Metadata: Decodable {
        struct Chapter: Decodable { let path: String; let fixed: Bool }
        let title: String
        let author: String
        let chapters: [Chapter]
        let rightToLeft: Bool
        let cover: String?
    }

    struct ComicMetadata: Decodable {
        let count: Int
        let title: String
        let author: String
        let rightToLeft: Bool
        let frontCoverIndex: Int?
        let doublePageIndexes: [Int]
        let manga: Bool?
    }

    let web: WKWebView
    private var launch: CheckedContinuation<Void, Error>?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.isOpaque = false
        web.scrollView.isScrollEnabled = false
    }

    static func open(_ url: URL, format: BookFormat) async throws -> BookArchive {
        let archive = BookArchive()
        try await archive.load(url, format: format)
        return archive
    }

    func load(_ url: URL, format: BookFormat) async throws {
        guard let reader = Bundle.main.url(forResource: "epub-reader", withExtension: "html") else {
            throw BookError.invalid("The book reader is missing from this build.")
        }
        try await withCheckedThrowingContinuation { continuation in
            launch = continuation
            web.loadFileURL(reader, allowingReadAccessTo: reader.deletingLastPathComponent())
        }
        guard format != .txt else { return }
        let limit = (format == .cbz ? 160 : 50) * 1024 * 1024
        let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard length > 0, length <= limit else {
            throw BookError.invalid(format == .cbz ? "Choose a comic archive under 160 MB." : "Choose an EPUB under 50 MB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = try await execute("StillBook.begin(format, length)", ["format": format.rawValue, "length": length])
        while let data = try handle.read(upToCount: 768 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            _ = try await execute("StillBook.append(chunk)", ["chunk": data.base64EncodedString()])
        }
        _ = try await execute("return await StillBook.open()")
    }

    func epubMetadata() async throws -> Metadata { try await decode("return StillBook.metadata()") }
    func comicMetadata() async throws -> ComicMetadata {
        try await decode("return StillBook.comicMetadata()")
    }

    func comicPage(_ index: Int) async throws -> Data {
        guard let base64 = try await execute("return StillBook.comicPage(index)", ["index": index]) as? String,
              let data = Data(base64Encoded: base64) else { throw BookError.invalid("Couldn’t read this comic page.") }
        return data
    }

    func execute(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try Task.checkCancellation()
        return try await web.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }

    func decode<T: Decodable>(_ body: String, _ arguments: [String: Any] = [:]) async throws -> T {
        guard let object = try await execute(body, arguments),
              JSONSerialization.isValidJSONObject(object) else { throw BookError.invalid("Couldn’t read this book.") }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        launch?.resume()
        launch = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail(BookError.invalid("The book reader stopped responding. Reopen the book to try again."))
    }

    private func fail(_ error: Error) {
        launch?.resume(throwing: error)
        launch = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme ?? ""
        decisionHandler(["file", "about", "data"].contains(scheme) ? .allow : .cancel)
    }
}
