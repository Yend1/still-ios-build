import SwiftUI
import WebKit

struct EPUBImportRequest: Identifiable {
    var id = UUID()
    let url: URL
}

struct EPUBImportView: UIViewControllerRepresentable {
    let store: NotebookStore
    let url: URL
    let completion: (Result<UUID, Error>) -> Void
    func makeUIViewController(context: Context) -> EPUBImportController {
        EPUBImportController(store: store, url: url, completion: completion)
    }
    func updateUIViewController(_ controller: EPUBImportController, context: Context) {}
    static func dismantleUIViewController(_ controller: EPUBImportController, coordinator: ()) { controller.cancel() }
}

/// Uses the same bundled, offline EPUB engine exercised by the browser tests.
/// Import creates fixed, annotatable pages and retains the original publication.
final class EPUBImportController: UIViewController, WKNavigationDelegate {
    let store: NotebookStore
    let sourceURL: URL
    let completion: (Result<UUID, Error>) -> Void
    private var web: WKWebView!
    private let status = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private var work: Task<Void, Never>?
    private var createdFiles: [URL] = []
    private var finished = false
    private var started = false
    private var cancelled = false

    init(store: NotebookStore, url: URL, completion: @escaping (Result<UUID, Error>) -> Void) {
        self.store = store; sourceURL = url; self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "#F9F6EE")
        isModalInPresentation = true
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.scrollView.isScrollEnabled = false
        view.addSubview(web)
        status.text = "Opening your book…"; status.font = .systemFont(ofSize: 14)
        status.textColor = UIColor(hex: "#697560"); status.textAlignment = .center
        view.addSubview(status); view.addSubview(progress)
        let cancel = UIButton(type: .system)
        cancel.setTitle("Cancel import", for: .normal)
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancel.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(cancel)
        NSLayoutConstraint.activate([cancel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12), cancel.centerXAnchor.constraint(equalTo: view.centerXAnchor), cancel.heightAnchor.constraint(equalToConstant: 44)])
        guard let reader = Bundle.main.url(forResource: "epub-reader", withExtension: "html") else {
            fail(ImportError.message("The EPUB reader is missing from this build.")); return
        }
        web.loadFileURL(reader, allowingReadAccessTo: reader.deletingLastPathComponent())
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep the snapshot viewport fixed; scale only its visible presentation.
        web.transform = .identity
        web.bounds = CGRect(x: 0, y: 0, width: 768, height: 1024)
        let scale = max(0.1, min((view.bounds.width - 24) / 768, (view.bounds.height - 160) / 1024))
        web.center = CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top + 24 + 512 * scale)
        web.transform = CGAffineTransform(scaleX: scale, y: scale)
        status.frame = CGRect(x: 20, y: view.bounds.height - view.safeAreaInsets.bottom - 112, width: view.bounds.width - 40, height: 30)
        progress.frame = CGRect(x: 40, y: status.frame.maxY + 8, width: view.bounds.width - 80, height: 4)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !started else { return }; started = true
        work = Task { [weak self] in
            guard let self else { return }
            do { let id = try await self.importBook(); self.finished = true; self.completion(.success(id)) }
            catch is CancellationError { self.cleanup() }
            catch { self.fail(error) }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme ?? ""
        decisionHandler(["file", "about", "data"].contains(scheme) ? .allow : .cancel)
    }

    @objc private func cancelTapped() {
        cancel(); completion(.failure(CancellationError()))
    }
    func cancel() {
        guard !finished else { return }
        cancelled = true; work?.cancel(); web?.stopLoading(); cleanup()
    }
    private func cleanup() {
        for url in createdFiles { try? FileManager.default.removeItem(at: url) }
        createdFiles.removeAll()
    }
    private func fail(_ error: Error) {
        guard !finished, !cancelled else { return }
        finished = true; cleanup(); completion(.failure(error))
    }
    private func decode<T: Decodable>(_ type: T.Type, _ value: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }
    private func execute(_ body: String, arguments: [String: Any] = [:]) async throws -> Any {
        try Task.checkCancellation()
        guard let value = try await web.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page) else { throw ImportError.message("The EPUB reader returned no result.") }
        return value
    }

    private func importBook() async throws -> UUID {
        let access = sourceURL.startAccessingSecurityScopedResource()
        defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
        let size = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size > 0, size <= 50 * 1024 * 1024 else { throw ImportError.message("Choose an EPUB smaller than 50 MB.") }
        let bytes = try Data(contentsOf: sourceURL)
        let metadata = try decode(Metadata.self, await execute("return await StillEPUB.open(bytes)", arguments: ["bytes": bytes.base64EncodedString()]))
        var pages: [NotePage] = [], anchors: [String: UUID] = [:], pendingLinks: [(UUID, EngineLink)] = []
        for chapter in metadata.chapters.indices {
            status.text = "Preparing chapter \(chapter + 1) of \(metadata.chapters.count)…"
            let layout = try decode(Layout.self, await execute("return await StillEPUB.layoutChapter(index)", arguments: ["index": chapter]))
            guard layout.pageCount > 0, pages.count + layout.pageCount <= 500 else { throw ImportError.message("This book creates more than 500 notebook pages.") }
            let base = pages.count
            for pageIndex in 0..<layout.pageCount {
                try Task.checkCancellation()
                _ = try await execute("return await StillEPUB.showPage(index)", arguments: ["index": pageIndex])
                let config = WKSnapshotConfiguration()
                config.rect = CGRect(x: 0, y: 0, width: 768, height: 1024)
                config.snapshotWidth = NSNumber(value: 1536)
                config.afterScreenUpdates = true
                let image = try await web.takeSnapshot(configuration: config)
                try Task.checkCancellation()
                guard let data = image.pngData() else { throw ImportError.message("A page could not be rendered.") }
                let name = "\(UUID().uuidString).png", destination = store.assets.appendingPathComponent(name)
                createdFiles.append(destination)
                try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                var page = NotePage(paper: .blank); page.background = name
                page.sourceText = layout.texts.indices.contains(pageIndex) ? layout.texts[pageIndex] : nil
                if layout.links.indices.contains(pageIndex) { pendingLinks += layout.links[pageIndex].map { (page.id, $0) } }
                pages.append(page)
                status.text = "Keeping page \(pages.count)…"
                progress.progress = Float(chapter) / Float(metadata.chapters.count) + Float(pageIndex + 1) / Float(layout.pageCount * metadata.chapters.count)
            }
            for (target, localPage) in layout.anchors where localPage >= 0 && localPage < layout.pageCount { anchors[target] = pages[base + localPage].id }
        }
        for (pageID, source) in pendingLinks {
            guard let i = pages.firstIndex(where: { $0.id == pageID }) else { continue }
            let targetID = source.target.flatMap { anchors[$0] }
            let external = source.url.flatMap { URL(string: $0) }.flatMap { ["https", "http"].contains($0.scheme ?? "") ? $0.absoluteString : nil }
            guard targetID != nil || external != nil, source.x.isFinite, source.y.isFinite, source.width.isFinite, source.height.isFinite else { continue }
            let link = NotebookLink(label: source.label, x: source.x, y: source.y, width: source.width, height: source.height, targetPageID: targetID, url: external)
            if pages[i].links == nil { pages[i].links = [] }; pages[i].links?.append(link)
        }
        try Task.checkCancellation()
        let sourceName = "\(UUID().uuidString).epub", source = store.assets.appendingPathComponent(sourceName)
        createdFiles.append(source)
        try bytes.write(to: source, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var book = Notebook(title: metadata.title, subtitle: metadata.author, color: "#4B6375")
        book.pages = pages; book.sourceArchive = sourceName
        book.outline = metadata.outline.compactMap { entry in
            guard let targetID = anchors[entry.target] else { return nil }
            return NotebookOutline(title: entry.title, pageID: targetID, depth: min(12, max(0, entry.depth)))
        }
        store.library.notebooks.insert(book, at: 0); store.scheduleSave()
        createdFiles.removeAll()
        return book.id
    }
    private struct Metadata: Decodable {
        var title: String; var author: String; var chapters: [Chapter]; var outline: [Outline]
        struct Chapter: Decodable { var path: String; var fixed: Bool }
        struct Outline: Decodable { var title: String; var target: String; var depth: Int }
    }
    private struct Layout: Decodable { var pageCount: Int; var texts: [String]; var anchors: [String: Int]; var links: [[EngineLink]] }
    private struct EngineLink: Decodable { var x: Double; var y: Double; var width: Double; var height: Double; var target: String?; var url: String?; var label: String }
    private enum ImportError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(value) = self { return value }; return nil }
    }
}
