import SwiftUI
import UniformTypeIdentifiers

struct PageAttachment: Identifiable, Codable, Equatable {
    var id = UUID()
    var asset: String
    let name: String
    var center = CGPoint(x: 0.5, y: 0.5)
    var waveform: [CGFloat]?
    var audio: Bool { waveform != nil }

    var valid: Bool {
        asset.hasSuffix(".stillattachment") &&
        UUID(uuidString: String(asset.dropLast(".stillattachment".count))) != nil &&
        Self.safe(name) && center.x.isFinite && center.y.isFinite &&
        (0...1).contains(center.x) && (0...1).contains(center.y) &&
        (waveform?.count ?? 0) <= 96 && (waveform ?? []).allSatisfy { $0.isFinite && (0...1).contains($0) }
    }

    static func safe(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
        !name.contains("\\") && !name.contains(":") && !name.contains("\0")
    }

    func frame(on canvas: CGSize, at point: CGPoint? = nil) -> CGRect {
        let w = canvas.width * (audio ? 0.57 : 0.46)
        let h = min(canvas.height, w * (audio ? 0.145 : 0.21))
        let p = point ?? center
        return CGRect(x: min(max(p.x * canvas.width - w/2, 0), canvas.width - w),
                      y: min(max(p.y * canvas.height - h/2, 0), canvas.height - h), width: w, height: h)
    }

    func clamped(_ point: CGPoint, canvas: CGSize) -> CGPoint {
        let rect = frame(on: canvas, at: point)
        return CGPoint(x: rect.midX / canvas.width, y: rect.midY / canvas.height)
    }

    func draw(in context: CGContext, rect: CGRect, playing: Bool = false, progress: CGFloat = 0) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        let w = rect.width, h = rect.height
        let inset = h * 0.22
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let path = CGPath(roundedRect: bounds, cornerWidth: h * 0.22, cornerHeight: h * 0.22, transform: nil)
        context.addPath(path)
        context.setFillColor((audio ? UIColor(white: 0.11, alpha: 1) : UIColor(red: 0.93, green: 0.92, blue: 0.89, alpha: 1)).cgColor)
        context.fillPath()
        if let waveform {
            context.setFillColor(UIColor.white.cgColor)
            if playing {
                for x in [0.34, 0.53] {
                    context.fill(CGRect(x: h*x, y: h*0.3, width: h*0.11, height: h*0.4))
                }
            } else {
                context.move(to: CGPoint(x: h*0.36, y: h*0.28))
                context.addLine(to: CGPoint(x: h*0.36, y: h*0.72))
                context.addLine(to: CGPoint(x: h*0.7, y: h*0.5)); context.closePath(); context.fillPath()
            }
            let count = max(1, waveform.count)
            let step = (w - h - inset) / CGFloat(count)
            for i in 0..<count {
                let v = waveform.isEmpty ? 0 : waveform[i]
                let bh = max(h * 0.035, h * 0.65 * v)
                context.setFillColor(UIColor(white: CGFloat(i)/CGFloat(count) < progress ? 1 : 0.65, alpha: 1).cgColor)
                context.fill(CGRect(x: h + CGFloat(i)*step, y: (h-bh)/2, width: step*0.62, height: bh))
            }
        } else {
            context.addPath(path); context.setStrokeColor(UIColor(white: 0.66, alpha: 1).cgColor)
            context.setLineWidth(h * 0.017); context.strokePath()
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            let symbol = UIImage(systemName: "doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: h*0.45))
            symbol?.withTintColor(.darkGray, renderingMode: .alwaysOriginal).draw(in: CGRect(x: inset, y: h*0.25, width: h*0.39, height: h*0.50))
            let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingMiddle
            (name as NSString).draw(in: CGRect(x: h*0.81, y: h*0.30, width: w-h*0.81-inset, height: h*0.55),
                                    withAttributes: [.font: UIFont.systemFont(ofSize: h*0.32, weight: .medium),
                                                     .foregroundColor: UIColor.darkGray, .paragraphStyle: paragraph])
        }
    }
}

final class PendingPageAttachment {
    let pageID: UUID
    let item: PageAttachment
    let temporary: URL
    private init(pageID: UUID, item: PageAttachment, temporary: URL) {
        self.pageID = pageID; self.item = item; self.temporary = temporary
    }
    deinit { try? FileManager.default.removeItem(at: temporary) }

    static func prepare(from source: URL, for pageID: UUID, title: String? = nil) throws -> PendingPageAttachment {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, PageAttachment.safe(source.lastPathComponent) else {
            throw AttachmentFailure.unreadable
        }
        if let size = values.fileSize, size > SyncSnapshot.maximumAssetBytes { throw AttachmentFailure.tooLarge }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        do {
            let file = temp.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: file)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0 else { throw AttachmentFailure.empty }
            guard size <= SyncSnapshot.maximumAssetBytes else { throw AttachmentFailure.tooLarge }
            let audio = UTType(filenameExtension: source.pathExtension)?.conforms(to: .audio) == true
            let name = title.flatMap { PageAttachment.safe($0) ? $0 + "." + source.pathExtension : nil } ?? source.lastPathComponent
            let item = PageAttachment(asset: UUID().uuidString + ".stillattachment", name: name,
                                      waveform: audio ? VoiceDeck.samples(file) : nil)
            return PendingPageAttachment(pageID: pageID, item: item, temporary: temp)
        } catch { try? FileManager.default.removeItem(at: temp); throw error }
    }
}

enum AttachmentFailure: LocalizedError {
    case unreadable, tooLarge, empty, pageMissing
    var errorDescription: String? {
        switch self {
        case .unreadable: return "Choose a regular file."
        case .tooLarge: return "Notebook attachments can be up to 100 MB per file."
        case .empty: return "This file is empty."
        case .pageMissing: return "This page is no longer available."
        }
    }
}

extension NotePage {
    var withoutAttachments: NotePage {
        var copy = self
        copy.attachments = nil
        return copy
    }
}

extension NotebookStore {
    func placeAttachment(_ draft: PendingPageAttachment, in bookID: UUID, on pageID: UUID, at point: CGPoint, canvas: CGSize) throws {
        try requireWritableLibrary()
        guard pageID == draft.pageID, pageContent(bookID: bookID, pageID: pageID) != nil else { throw AttachmentFailure.pageMissing }
        var item = draft.item
        item.center = item.clamped(point, canvas: canvas)
        guard item.valid else { throw AttachmentFailure.unreadable }
        try FileManager.default.moveItem(at: draft.temporary.appendingPathComponent(item.name), to: assets.appendingPathComponent(item.asset))
        editPage(bookID, pageID) { page in page.attachments = (page.attachments ?? []) + [item] }
    }
}

// Use the original filename for Quick Look, sharing, and audio type detection.
// A temporary hard link gives previews the right name without duplicating large files.
final class OpenPageAttachment: Identifiable {
    let id = UUID()
    let file: URL
    let directory: URL
    init(_ item: PageAttachment, assets: URL) throws {
        guard item.valid else { throw AttachmentFailure.unreadable }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        file = directory.appendingPathComponent(item.name)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try fm.linkItem(at: assets.appendingPathComponent(item.asset), to: file) }
        catch {
            do { try fm.copyItem(at: assets.appendingPathComponent(item.asset), to: file) }
            catch { try? fm.removeItem(at: directory); throw error }
        }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}
