import SwiftUI
import UIKit

struct LibraryCoverRequest: Equatable {
    let bookID: UUID
    let page: NotePage
    let assets: URL
    let pixelWidth: Int
    let sticky: Bool
    let warm: Bool

    init?(bookID: UUID, page: NotePage, assets: URL, viewport: CGSize, displayScale: CGFloat, warm: Bool = true) {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0,
              displayScale.isFinite, displayScale > 0 else { return nil }
        let width = page.canvas.size.width * page.canvas.fitScale(in: viewport) * displayScale
        guard width.isFinite else { return nil }
        self.bookID = bookID
        self.page = page.pageForDrawing
        self.assets = assets
        self.pixelWidth = Int(min(768, max(1, width.rounded(.up))))
        self.sticky = false
        self.warm = warm
    }

    init(stickyPage page: NotePage, stock: String, assets: URL, warm: Bool) {
        var source = page
        if source.stickyColor == nil { source.stickyColor = stock }
        self.bookID = source.id
        self.page = source
        self.assets = assets
        self.sticky = true
        self.warm = warm
        let size = source.canvas.size
        self.pixelWidth = max(1, Int(ceil(size.width * min(300 / max(size.width, size.height), 1))))
    }

    var scale: CGFloat { CGFloat(pixelWidth) / page.canvas.size.width }
    fileprivate var cacheKey: NSString {
        "\(assets.path)/\(bookID)/\(page.id)/\(pixelWidth)/\(sticky)/\(warm)" as NSString
    }

    func render() -> UIImage {
        guard sticky else { return PageRenderer.image(page: page, assets: assets, warm: warm, scale: scale) }
        let size = page.canvas.size
        let scale = min(300 / max(size.width, size.height), 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumbnail = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: thumbnail, format: format).image { renderer in
            renderer.cgContext.scaleBy(x: scale, y: scale)
            PageRenderer.draw(page: page, assets: assets, in: renderer.cgContext, warm: warm)
        }
    }
}

/// Owns a serial rasterization queue. PageRenderer opens a separate PDF document
/// when drawing off the main thread, so it doesn't share one with the active editor.
actor LibraryCoverThumbnailRenderer {
    static let shared = LibraryCoverThumbnailRenderer()
    private final class Entry: NSObject {
        let request: LibraryCoverRequest
        let image: UIImage
        init(_ request: LibraryCoverRequest, _ image: UIImage) { self.request = request; self.image = image }
    }
    private let cache = NSCache<NSString, Entry>()
    private let render: (LibraryCoverRequest) -> UIImage

    init(render: @escaping (LibraryCoverRequest) -> UIImage = { $0.render() }) {
        self.render = render
        cache.countLimit = 32
        cache.totalCostLimit = 20 * 1024 * 1024
    }

    func clear() { cache.removeAllObjects() }

    func image(for request: LibraryCoverRequest) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let stored = cache.object(forKey: request.cacheKey), stored.request == request {
            return stored.image
        }
        let image = autoreleasepool { render(request) }
        guard !Task.isCancelled else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? request.pixelWidth * request.pixelWidth * 4
        cache.setObject(Entry(request, image), forKey: request.cacheKey, cost: cost)
        return image
    }
}

struct LibraryPageThumbnail: View {
    let bookID: UUID
    let page: NotePage
    let assets: URL
    var renderer = LibraryCoverThumbnailRenderer.shared
    var warm = true
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (request: LibraryCoverRequest, image: UIImage)?

    var body: some View {
        GeometryReader { geometry in
            let request = LibraryCoverRequest(bookID: bookID, page: page, assets: assets,
                                              viewport: geometry.size, displayScale: displayScale, warm: warm)
            ZStack {
                Color.clear
                if let loaded, loaded.request == request {
                    Image(uiImage: loaded.image).resizable().scaledToFit()
                }
            }
            .task(id: request, priority: .utility) {
                guard let request, let image = await renderer.image(for: request), !Task.isCancelled else { return }
                loaded = (request, image)
            }
        }
    }
}

enum LibraryFileSizes {
    /// Plain async work runs away from SwiftUI's actor and checks cancellation
    /// between books when a different sort is chosen or the library closes.
    nonisolated static func measure(_ books: [Notebook], assets: URL) async -> [UUID: Int] {
        var sizes: [UUID: Int] = [:]
        let encoder = JSONEncoder()
        for book in books {
            guard !Task.isCancelled else { return [:] }
            let files = Set(book.pages.flatMap(\.assetNames) + [book.sourceArchive, book.coverDesign?.photo].compactMap { $0 })
            let assetBytes = files.reduce(0) { sum, name in
                sum + ((try? assets.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            sizes[book.id] = assetBytes + ((try? encoder.encode(book).count) ?? 0)
        }
        return sizes
    }
}
