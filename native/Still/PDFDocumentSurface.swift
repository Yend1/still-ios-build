import SwiftUI
import PDFKit

enum NotebookPDF {
    private final class CachedReferenceInk: NSObject {
        let program: PDFReferenceInk?
        init(_ page: CGPDFPage) { program = PDFReferenceInk.parse(page) }
    }
    private static let referenceInkCache: NSCache<NSString, CachedReferenceInk> = {
        let cache = NSCache<NSString, CachedReferenceInk>()
        cache.countLimit = 4
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    static func canvasGeometry(_ page: CGPDFPage) -> PageGeometry? {
        let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard crop.width.isFinite, crop.height.isFinite, crop.width > 0, crop.height > 0 else { return nil }
        let rotated = abs(Int(page.rotationAngle)) % 180 == 90
        let ratio = rotated ? crop.width / crop.height : crop.height / crop.width
        var width: CGFloat = 768, height = width * ratio
        if height > 4096 { height = 4096; width = height / ratio }
        if height < 256 { height = 256; width = height / ratio }
        let geometry = PageGeometry(width: Double(width), height: Double(height))
        return geometry.isValid ? geometry : nil
    }

    private static let cache: NSCache<NSString, PDFDocument> = {
        let cache = NSCache<NSString, PDFDocument>()
        cache.countLimit = 4
        return cache
    }()

    private static func document(_ reference: PDFPageReference, assets: URL) -> PDFDocument? {
        guard reference.index >= 0 else { return nil }
        let url = assets.appendingPathComponent(reference.file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let key = url.path as NSString
        // PDF pages belonging to one CGPDFDocument must not be drawn from
        // different threads. A background render owns its document throughout.
        if Thread.isMainThread, let cached = cache.object(forKey: key) { return cached }
        guard let loaded = PDFDocument(url: url), !loaded.isLocked else { return nil }
        if Thread.isMainThread { cache.setObject(loaded, forKey: key) }
        return loaded
    }

    static func page(_ reference: PDFPageReference, assets: URL) -> PDFPage? {
        document(reference, assets: assets)?.page(at: reference.index)
    }

    /// Same fit transform used by export and by annotation/link coordinates.
    static func drawingTransform(_ page: CGPDFPage, rect: CGRect = PageRenderer.rect) -> CGAffineTransform {
        let transform = page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true)
        let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let fitted = crop.applying(transform)
        guard fitted.width > 0, fitted.height > 0 else { return transform }
        // Normalize the fitted result so smaller source pages also fill the
        // available paper uniformly, including rotated and offset crop boxes.
        let scale = min(rect.width / fitted.width, rect.height / fitted.height)
        let fit = CGAffineTransform(translationX: -fitted.midX, y: -fitted.midY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
        return transform.concatenating(fit)
    }
    static func isLink(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Link"
    }
    static func notebookRect(_ bounds: CGRect, page: CGPDFPage, rect: CGRect = PageRenderer.rect) -> CGRect {
        bounds.applying(drawingTransform(page, rect: rect)).applying(CGAffineTransform(translationX: 0, y: rect.height).scaledBy(x: 1, y: -1))
    }
    /// Preserve document navigation using each notebook page's saved canvas.
    static func navigation(in document: PDFDocument, pages: inout [NotePage]) throws -> [NotebookOutline] {
        for i in pages.indices {
            guard let pdf = document.page(at: i), let cg = pdf.pageRef else { throw NotebookStore.StoreError.invalidPDF }
            var links: [NotebookLink] = []
            for annotation in pdf.annotations where isLink(annotation) {
                let rect = notebookRect(annotation.bounds, page: cg, rect: pages[i].canvas.rect)
                var target: UUID?, address: String?
                let destination = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination
                if let destination = destination?.page {
                    let index = document.index(for: destination)
                    if pages.indices.contains(index) { target = pages[index].id }
                } else if let action = annotation.action as? PDFActionURL, let url = action.url, ["https", "http"].contains(url.scheme ?? "") { address = url.absoluteString }
                guard target != nil || address != nil else { continue }
                links.append(NotebookLink(label: annotation.contents ?? "Document link", x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, targetPageID: target, url: address))
            }
            pages[i].links = links.isEmpty ? nil : links
        }
        var outline: [NotebookOutline] = []
        func collect(_ node: PDFOutline, depth: Int) {
            if let page = (node.destination ?? (node.action as? PDFActionGoTo)?.destination)?.page {
                let index = document.index(for: page)
                if pages.indices.contains(index) { outline.append(NotebookOutline(title: node.label ?? "Section", pageID: pages[index].id, depth: min(12, depth))) }
            }
            for i in 0..<node.numberOfChildren { if let child = node.child(at: i) { collect(child, depth: depth + 1) } }
        }
        if let root = document.outlineRoot { for i in 0..<root.numberOfChildren { if let child = root.child(at: i) { collect(child, depth: 0) } } }
        return outline
    }

    static func readingDocument(_ reference: PDFPageReference, assets: URL) -> PDFDocument? {
        guard let data = page(reference, assets: assets)?.dataRepresentation,
              let document = PDFDocument(data: data), let page = document.page(at: 0) else { return nil }
        // Serialize a separate page so selection/viewer state never mutates the original.
        for annotation in page.annotations where isLink(annotation) { page.removeAnnotation(annotation) }
        return document
    }
    @discardableResult static func draw(_ reference: PDFPageReference, assets: URL, in context: CGContext, rect: CGRect = PageRenderer.rect, fillPaper: Bool = true) -> Bool {
        guard let source = document(reference, assets: assets),
              let page = source.page(at: reference.index), let cg = page.pageRef else { return false }
        defer { withExtendedLifetime(source) {} }
        context.saveGState()
        if fillPaper {
            context.setFillColor(UIColor.white.cgColor)
            context.fill(notebookRect(cg.getBoxRect(.cropBox), page: cg, rect: rect))
        }
        context.translateBy(x: 0, y: rect.height); context.scaleBy(x: 1, y: -1)
        context.concatenate(drawingTransform(cg, rect: rect))
        if !fillPaper {
            let key = "\(assets.path)/\(reference.file)#\(reference.index)" as NSString
            let cached = Thread.isMainThread ? referenceInkCache.object(forKey: key) : nil
            let entry = cached ?? CachedReferenceInk(cg)
            if Thread.isMainThread, cached == nil {
                referenceInkCache.setObject(entry, forKey: key, cost: entry.program?.estimatedCost ?? 1)
            }
            if let program = entry.program { program.draw(in: context) }
            else { context.drawPDFPage(cg) }
        } else { context.drawPDFPage(cg) }
        // PDF content streams do not themselves draw annotation appearances.
        // Annotation drawing uses page-space coordinates relative to the crop origin.
        let crop = page.bounds(for: .cropBox)
        context.saveGState(); context.translateBy(x: crop.minX, y: crop.minY)
        for annotation in page.annotations where annotation.shouldDisplay { annotation.draw(with: .cropBox, in: context) }
        context.restoreGState()
        context.restoreGState()
        return true
    }
}

struct PDFDocumentSurface: UIViewRepresentable {
    let reference: PDFPageReference
    let assets: URL
    let reading: Bool
    func makeUIView(context: Context) -> FixedPDFView {
        let view = FixedPDFView()
        view.displayMode = .singlePage
        view.displayBox = .cropBox
        view.displaysPageBreaks = false
        view.pageBreakMargins = .zero
        view.backgroundColor = .clear
        view.autoScales = true
        return view
    }
    func updateUIView(_ view: FixedPDFView, context: Context) {
        let identity = "\(assets.path)/\(reference.file)#\(reference.index)"
        if view.identity != identity {
            view.identity = identity
            view.document = NotebookPDF.readingDocument(reference, assets: assets)
        }
        view.isUserInteractionEnabled = reading
        if !reading { view.clearSelection() }
        view.setNeedsLayout()
    }
}

final class FixedPDFView: PDFView {
    var identity = ""
    override func layoutSubviews() {
        super.layoutSubviews()
        let fit = scaleFactorForSizeToFit
        if fit.isFinite && fit > 0 {
            minScaleFactor = fit; maxScaleFactor = fit
            if abs(scaleFactor - fit) > 0.001 { scaleFactor = fit }
        }
        disableInnerZoom(in: self)
    }
    private func disableInnerZoom(in view: UIView) {
        for child in view.subviews {
            if let scroll = child as? UIScrollView { scroll.isScrollEnabled = false; scroll.pinchGestureRecognizer?.isEnabled = false }
            disableInnerZoom(in: child)
        }
    }
}
