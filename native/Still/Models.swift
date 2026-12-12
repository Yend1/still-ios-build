import Foundation
import PencilKit
import SwiftUI

struct InkLayer: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "Ink 1"
    var visible = true
    var locked = false
    var opacity: Double = 1
    // Keep the native drawing bytes intact, plus the types observed before
    // serialization. iOS 27.1 can decode a saved monoline stroke as a pen.
    var data = Data() { didSet { inkTypes = nil } }
    var inkTypes: [String]? = nil
    var highlights: [HighlighterStroke]? = nil
    var fineliners: [ReferenceFineliner.Stroke]? = nil
    // Imported background marks must stay beneath pre-existing typed notes.
    // Optional for compatibility with every previously saved layer.
    var textBlocks: [PageTextBlock]? = nil
    var belowText: Bool? = nil
    var drawing: PKDrawing { (try? decodedDrawing()) ?? PKDrawing() }

    mutating func setDrawing(_ drawing: PKDrawing) {
        data = drawing.dataRepresentation()
        inkTypes = drawing.strokes.map { $0.ink.inkType.rawValue }
    }
    private static let supportedInkTypes: [PKInkingTool.InkType] = [.pen, .pencil, .marker, .monoline, .fountainPen, .watercolor, .crayon]
    private static let supportedInkNames = Set(supportedInkTypes.map(\.rawValue))

    func validateNativeInk() throws {
        if data.isEmpty {
            guard inkTypes?.isEmpty != false else { throw HighlighterError.invalid }
            return
        }
        let drawing = try PKDrawing(data: data)
        if let inkTypes {
            guard inkTypes.count == drawing.strokes.count, inkTypes.allSatisfy(Self.supportedInkNames.contains)
            else { throw HighlighterError.invalid }
        }
    }

    func decodedDrawing() throws -> PKDrawing {
        var drawing = data.isEmpty ? PKDrawing() : try PKDrawing(data: data)
        guard let inkTypes else { return drawing } // Existing backups remain readable.
        guard inkTypes.count == drawing.strokes.count else { throw HighlighterError.invalid }
        var strokes = drawing.strokes
        for index in strokes.indices {
            guard let type = Self.supportedInkTypes.first(where: { $0.rawValue == inkTypes[index] }) else { throw HighlighterError.invalid }
            if strokes[index].ink.inkType != type {
                // Mutate only the ink. Retain native path, mask, transform,
                // random seed, and any other PencilKit stroke attributes.
                strokes[index].ink = PKInk(type, color: strokes[index].ink.color)
            }
        }
        drawing.strokes = strokes
        return drawing
    }
}

struct NotePage: Identifiable, Codable, Equatable {
    var id = UUID()
    var stickyColor: String? = nil
    var paper: Paper = .ruled
    var layers = [InkLayer()]
    var text = ""
    var recognizedText = ""
    var sourceText: String? = nil
    var background: String? = nil
    // A photo chosen in Still sits over the original paper or imported page.
    var imageBackground: String? = nil
    var bookmarked = false
    var tags: [String] = []
    var inkRevision = 0
    var links: [NotebookLink]? = nil
    var attachments: [PageAttachment]? = nil
    var pageLinks: [NotebookPageLink]? = nil
    var pdf: PDFPageReference? = nil
    var referenceArtwork: ReferenceArtwork? = nil
    // Present only when pdf is a separately preserved template beneath
    // translated ink. A complete-page reference must never hide its ink here.
    var originalTemplateVisible: Bool? = nil
    var textLayout: PageTextLayout? = nil
    var quickNotes: [PlacedQuickNote]? = nil
    var geometry: PageGeometry? = nil
    // Explicit intent for newly created paper. Nil preserves legacy/imported
    // template layout even when its dimensions happen to match this device.
    var sizing: PageSizing? = nil
    var writingHeight: Double? = nil
    // Optional so existing libraries and backups keep their numbered pages.
    var customName: String? = nil

    func displayName(at index: Int) -> String {
        customName ?? "Page \(index + 1)"
    }

    mutating func rename(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        customName = trimmed.isEmpty ? nil : trimmed
    }

    /// Project the selected photo into the renderer's paper slot. The saved
    /// document keeps its source references, navigation, and layer visibility.
    var displayedPaper: NotePage {
        guard let imageBackground else { return self }
        var visible = self
        visible.background = imageBackground
        visible.imageBackground = nil
        visible.pdf = nil
        visible.originalTemplateVisible = nil
        visible.referenceArtwork?.showsPaper = false
        visible.links = nil
        return visible
    }

    var rasterAssets: [String] { [background, imageBackground].compactMap { $0 } }
}

enum PageTextLayout: String, Codable { case preview }

struct PDFPageReference: Codable, Equatable {
    var file: String
    var index: Int
}

struct NotebookLink: Identifiable, Codable, Equatable {
    var id = UUID()
    var label: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var targetPageID: UUID?
    var url: String?
}

struct NotebookOutline: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var pageID: UUID
    var depth: Int = 0
}

enum NotebookCoverPage: String, Codable, CaseIterable, Identifiable {
    case firstPage, lastVisitedPage
    var id: Self { self }
    var title: String { self == .firstPage ? "First page" : "Last visited page" }
}

struct NotebookCoverDesign: Codable, Equatable {
    var enabled = false
    var inscription = ""
    var paperLabel = false
    var photo: String? = nil

    func displayTitle(_ title: String) -> String {
        let trimmed = inscription.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title : trimmed
    }

    static func validPhotoName(_ name: String) -> Bool {
        name.hasSuffix(".jpg") && name.count <= 80 && name.count > 4 &&
            name.dropLast(4).allSatisfy { $0.isHexDigit || $0 == "-" }
    }
}

struct Notebook: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = "Untitled notebook"
    var subtitle = ""
    var color = "#697560"
    var folder: String? = nil
    var folderID: UUID? = nil
    var tags: [String] = []
    var favorite = false
    var deletedAt: Date? = nil
    var createdAt = Date()
    var modifiedAt = Date()
    var lastPage = 0
    var pages = [NotePage()]
    var sourceArchive: String? = nil
    var outline: [NotebookOutline]? = nil
    var kind: NotebookKind? = nil
    var coverPage: NotebookCoverPage? = nil
    var lastOpenedAt: Date? = nil
    var coverDesign: NotebookCoverDesign? = nil

    var usesCustomCover: Bool { coverDesign?.enabled == true }

    mutating func remapCover(_ mapping: [String: String]) throws {
        if let name = coverDesign?.photo {
            guard let target = mapping[name], NotebookCoverDesign.validPhotoName(target) else {
                throw NotebookStore.StoreError.invalidBackup
            }
            coverDesign?.photo = target
        }
    }

    func hasRemovableBackground(on page: NotePage) -> Bool {
        page.imageBackground != nil || hasLegacyImageBackground(on: page)
    }

    // Earlier versions used the same field for a chosen photo, a rendered
    // EPUB page, preview-library artwork, and a physical shred remnant.
    func hasLegacyImageBackground(on page: NotePage) -> Bool {
        guard let image = page.background, page.pdf == nil, page.textLayout != .preview,
              page.sourceText == nil, image != page.geometry?.shredBackdrop?.file else { return false }
        if page.sizing == .device || sourceArchive == nil { return true }
        // Imported PDF and tablet originals use PDF references. A user-applied
        // photo over one of those pages is the only non-remnant raster.
        let ext = sourceArchive.map { URL(fileURLWithPath: $0).pathExtension.lowercased() }
        return ext == "pdf" || ext == "stillremarkable"
    }

    var coverPageIndex: Int {
        coverPage == .firstPage ? 0 : min(max(0, lastPage), max(0, pages.count - 1))
    }

    @discardableResult mutating func renewIdentity() -> NotebookCopyIDs {
        let originalID = id
        id = UUID()
        var mapping: [UUID: UUID] = [:]
        for i in pages.indices {
            let old = pages[i].id, fresh = UUID()
            mapping[old] = fresh; pages[i].id = fresh
            pages[i].layers = pages[i].layers.map { old in var layer = old; layer.id = UUID(); return layer }
            pages[i].renewQuickNoteIdentities()
            pages[i].renewPageLinkIDs()
        }
        for i in pages.indices {
            pages[i].links = pages[i].links?.map { old in
                var link = old; link.id = UUID()
                link.targetPageID = old.targetPageID.flatMap { mapping[$0] }
                return link
            }
        }
        outline = outline?.compactMap { old in
            guard let pageID = mapping[old.pageID] else { return nil }
            return NotebookOutline(title: old.title, pageID: pageID, depth: old.depth)
        }
        let copy = NotebookCopyIDs(notebookID: id, pages: mapping)
        remapPageLinks([originalID: copy])
        return copy
    }

    @discardableResult mutating func removePage(at index: Int) -> Bool {
        guard pages.count > 1, pages.indices.contains(index) else { return false }
        let removedID = pages[index].id
        let activeID = pages[min(max(0, lastPage), pages.count - 1)].id
        pages.remove(at: index)
        lastPage = pages.firstIndex(where: { $0.id == activeID }) ?? min(index, pages.count - 1)
        outline?.removeAll { $0.pageID == removedID }
        for i in pages.indices { pages[i].links?.removeAll { $0.targetPageID == removedID } }
        return true
    }
}

struct Preferences: Codable, Equatable {
    var fingerDrawing = false
    var leftHanded = false
    var pageCurl = true
    var haptics = true
    var appLock = false
    var warmPaper = true
    // Optional so libraries and backups written before tool-size memory decode.
    var toolWidths: [String: Double]? = nil
    var lastNotebookPen: NotebookPenSelection? = nil
    var stickyTools: StickyToolSelection? = nil
    var coverWidthPreset: ToolSizePreset? = nil
    var toolDensities: [String: Double]? = nil
    var toolWidthPresets: [String: ToolWidthPresets]? = nil
}

struct Library: Codable {
    static let currentVersion = 21
    var version = Library.currentVersion
    var notebooks: [Notebook] = []
    var folders: [String] = ["Personal", "Projects", "Work"]
    var folderNodes: [NotebookFolder]? = nil
    // Explicit deletion intent; missing nodes alone never authorize sync deletion.
    var deletedFolderIDs: [UUID]? = nil
    var sourceArchives: [String]? = nil
    var closedStickySlots: ClosedStickySlots? = nil
    var shredder: ShredderLedger? = nil
    var preferences = Preferences()
}

struct PortableBackup: Codable {
    var version = Library.currentVersion
    var library: Library
    var assets: [String: Data]
}

enum InkTool: String, CaseIterable, Identifiable {
    case pen, pencil, marker, monoline, fountain, watercolor, crayon, highlighter, shader, line, rectangle, ellipse, eraser, lasso
    var id: String { rawValue }
    var isShape: Bool { self == .line || self == .rectangle || self == .ellipse }
    var usesFinelinerLayer: Bool { self == .monoline || self == .shader }
    var title: String {
        switch self {
        case .pen: return "Ballpoint"
        case .monoline: return "Fineliner"
        case .fountain: return "Fountain pen"
        case .line: return "Straight line"
        default: return rawValue.capitalized
        }
    }
    var symbol: String {
        switch self {
        case .pencil: return "pencil"
        case .crayon: return "pencil.tip.crop.circle"
        case .highlighter: return "highlighter"
        case .marker: return "paintbrush.pointed"
        case .monoline: return "lineweight"
        case .fountain: return "scribble.variable"
        case .watercolor: return "drop"
        case .shader: return "circle.lefthalf.filled"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        default: return "pencil.tip"
        }
    }
    func pencilTool(color: UIColor, width: CGFloat) -> PKTool {
        let nib = CGFloat(nominalWidth(for: Double(width)))
        switch self {
        case .eraser: return PKEraserTool(.bitmap, width: nib)
        case .lasso: return PKLassoTool()
        case .pencil: return PKInkingTool(.pencil, color: color, width: nib)
        case .marker: return PKInkingTool(.marker, color: color, width: nib)
        case .monoline: return PKInkingTool(.monoline, color: color, width: nib)
        case .fountain: return PKInkingTool(.fountainPen, color: color, width: nib)
        case .watercolor: return PKInkingTool(.watercolor, color: color, width: nib)
        case .crayon: return PKInkingTool(.crayon, color: color, width: nib)
        case .highlighter: return PKInkingTool(.marker, color: color.withAlphaComponent(0.3), width: nib)
        default: return PKInkingTool(.pen, color: color, width: nib)
        }
    }
}

extension UIColor {
    convenience init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x292B27
        self.init(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
extension Color { init(hex: String) { self.init(uiColor: UIColor(hex: hex)) } }

enum Palette {
    static let ink = Color(hex: "#292B27")
    static let muted = Color(hex: "#858779")
    static let paper = Color(hex: "#F9F6EE")
    static let desk = Color(hex: "#EFEEE8")
    static let accent = Color(hex: "#697560")
    static let colors = ["#292B27", "#858779", "#FFFFFF", "#3D628B", "#AC5D50", "#63785B", "#D4B65F", "#6BA2A1", "#966782"]
    static let covers = ["#697560", "#A36551", "#4B6375", "#C1A979", "#787184", "#3D423D"]
}
