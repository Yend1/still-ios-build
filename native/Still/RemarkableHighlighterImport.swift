import Foundation
import CryptoKit
import PDFKit
import CoreGraphics

/// Qualified page replacements within a complete preserved notebook. Other
/// pages remain unchanged, including any independently translated fineliner ink.
struct RemarkableHighlighterCandidate: Decodable {
    private struct RawPoint: Decodable { let x: Double; let y: Double; let width: Double }
    private struct RawStroke: Decodable { let points: [RawPoint] }
    private struct RawRecord: Decodable { let native: RawStroke }
    struct Stroke: Decodable {
        var sourceID: String
        var width: Double
        var color: [UInt8]
        var points: [[Double]]
        var originalRecord: Data
    }
    struct Layer: Decodable { var sourceID: String; var name: String; var visible: Bool; var strokes: [Stroke] }
    struct Page: Decodable {
        var sourceID: String
        var referencePageIndex: Int
        var template: String
        var geometry: PageGeometry
        var sourcePaperSize: [Double]
        var referenceCanvasSize: [Double]
        var coordinateScale: Double
        var sourceXOffset: Double
        var referenceFrame: RemarkableEditableCandidate.ReferenceFrame?
        var sourceSceneSHA256: String
        var backgroundPDF: RemarkablePackage.File
        var layers: [Layer]
        var visibleStrokes: Int
        var geometryMatched: Bool
        var pixelToleranceMatched: Bool
    }
    struct PageResult: Decodable {
        var sourceID: String
        var referencePageIndex: Int
        var status: String
        var reason: String?
    }
    private struct Inspection: Decodable { var still_highlighter_candidate: RemarkableHighlighterCandidate? }
    private struct OriginalRecord: Decodable {
        struct ID: Decodable { var part1: UInt64; var part2: UInt64 }
        struct Point: Decodable { var x: Double; var y: Double; var width: Double; var pressure: Double; var speed: Double; var direction: Double }
        struct Line: Decodable { var tool: Int; var color_rgba: [UInt8]; var points: [Point] }
        var sourceID: ID
        var layerPath: [String]
        var native: Line
    }
    var format: String
    var version: Int
    var nativeSHA256: String
    var referencePDFSHA256: String
    var fullFidelityVerified: Bool
    var nativeRenderingVerified: Bool
    var pages: [Page]
    var pageResults: [PageResult]

    static func read(from package: RemarkablePackage, report: RemarkablePreservationReport) throws -> Self? {
        guard let data = package.files["inspection"]?.data else { throw RemarkableImportError.invalid }
        let value = try JSONDecoder().decode(Inspection.self, from: data).still_highlighter_candidate
        try value?.validate(package: package, report: report)
        return value
    }

    func validate(package: RemarkablePackage, report: RemarkablePreservationReport) throws {
        guard format == "still.remarkable-highlighter-candidate", version == 1,
              !fullFidelityVerified, !nativeRenderingVerified,
              nativeSHA256 == package.files["native"]?.sha256,
              referencePDFSHA256 == package.files["referencePDF"]?.sha256,
              let pdfData = package.files["referencePDF"]?.data,
              let pdf = PDFDocument(data: pdfData), !pdf.isLocked,
              (1...500).contains(report.pages.count), pdf.pageCount == report.pages.count,
              report.reference_pdf_page_count == report.pages.count,
              pageResults.count == report.pages.count, !pages.isEmpty, pages.count <= report.pages.count,
              Set(pageResults.map(\.sourceID)).count == pageResults.count,
              Set(pages.map(\.referencePageIndex)).count == pages.count,
              Set(pages.map(\.sourceID)).count == pages.count else { throw RemarkableImportError.invalid }
        let selected = Set(pages.map(\.referencePageIndex))
        for (index, row) in pageResults.enumerated() {
            guard row.referencePageIndex == index, row.sourceID == report.pages[index].id,
                  UUID(uuidString: row.sourceID) != nil,
                  row.status == (selected.contains(index) ? "editable-highlighter" : "reference-only"),
                  (selected.contains(index) ? row.reason == nil : (row.reason?.isEmpty == false && (row.reason?.count ?? 0) <= 4000))
            else { throw RemarkableImportError.invalid }
        }
        var pointBudget = 1_000_000
        for page in pages {
            guard report.pages.indices.contains(page.referencePageIndex) else { throw RemarkableImportError.invalid }
            let source = report.pages[page.referencePageIndex]
            guard page.sourceID == source.id, page.template == source.template.reference,
                  !page.template.isEmpty, page.template.count <= 1000, page.geometry.isValid,
                  page.geometryMatched, page.pixelToleranceMatched,
                  source.ink.count == 1, source.ink[0].page_settings?.template_visible == true,
                  page.sourcePaperSize.count == 2, page.referenceCanvasSize.count == 2,
                  page.sourcePaperSize == source.ink[0].page_settings?.paper_size,
                  (page.sourcePaperSize + page.referenceCanvasSize).allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1_000_000 }),
                  page.coordinateScale.isFinite, page.coordinateScale > 0, page.coordinateScale <= 1,
                  page.sourceXOffset.isFinite,
                  abs(page.sourceXOffset-page.sourcePaperSize[0]/2) <= (page.referenceFrame == nil ? 0.00001 : 0.5),
                  abs(page.geometry.width-page.referenceCanvasSize[0]*page.coordinateScale) < 0.00001,
                  abs(page.geometry.height-page.referenceCanvasSize[1]*page.coordinateScale) < 0.00001,
                  page.sourceSceneSHA256.count == 64, page.sourceSceneSHA256.allSatisfy({ $0.isHexDigit }),
                  let original = pdf.page(at: page.referencePageIndex), original.rotation == 0 else {
                throw RemarkableImportError.invalid
            }
            let media = original.bounds(for: .mediaBox), crop = original.bounds(for: .cropBox)
            guard media == crop, media.origin == .zero, media.width > 0, media.height > 0,
                  abs(page.referenceCanvasSize[0]/page.referenceCanvasSize[1]-Double(media.width/media.height)) < 0.00001 else {
                throw RemarkableImportError.invalid
            }
            if let frame = page.referenceFrame {
                guard frame.source == "pdf-page-transforms", frame.uniformScale.isFinite, frame.uniformScale > 0,
                      frame.sourceXOffset == page.sourceXOffset, frame.edgeBleedSourceUnits == 1,
                      abs(page.referenceCanvasSize[0]*frame.uniformScale-Double(media.width)) < 0.001,
                      abs(page.referenceCanvasSize[1]*frame.uniformScale-Double(media.height)) < 0.001,
                      abs(page.sourcePaperSize[0]*frame.uniformScale-Double(media.width)) < 1,
                      Double(media.height)-page.sourcePaperSize[1]*frame.uniformScale > -1 else { throw RemarkableImportError.invalid }
            }
            let file = page.backgroundPDF
            guard file.byteCount == file.data.count, file.byteCount > 0, file.byteCount <= 100*1024*1024,
                  file.sha256 == SHA256.hash(data: file.data).map({ String(format: "%02x", $0) }).joined(),
                  let paper = PDFDocument(data: file.data), !paper.isLocked, paper.pageCount == 1,
                  let paperPage = paper.page(at: 0), paperPage.rotation == 0,
                  paperPage.bounds(for: .mediaBox) == media, paperPage.bounds(for: .cropBox) == crop else { throw RemarkableImportError.invalid }
            let originalLayers = source.ink[0].groups_in_scene_order
            guard (1...100).contains(page.layers.count), page.layers.count == originalLayers.count,
                  Set(page.layers.map(\.sourceID)).count == page.layers.count else { throw RemarkableImportError.invalid }
            var strokeIDs = Set<String>(), strokeCount = 0
            let bleed = (page.referenceFrame?.edgeBleedSourceUnits ?? 0)*page.coordinateScale
            for (layerIndex, layer) in page.layers.enumerated() {
                let original = originalLayers[layerIndex]
                guard !layer.sourceID.isEmpty, layer.sourceID.count <= 256, layer.name.count <= 1000,
                      layer.sourceID == original.id, layer.name == original.name,
                      layer.visible == original.visible, layer.visible == original.visible_through_ancestors,
                      layer.visible || layer.strokes.isEmpty else { throw RemarkableImportError.invalid }
                for stroke in layer.strokes {
                    guard strokeIDs.insert(stroke.sourceID).inserted, stroke.sourceID.count <= 128,
                          stroke.width.isFinite, stroke.width > 0, stroke.width <= 4096,
                          stroke.color.count == 3, (2...100_000).contains(stroke.points.count),
                          !stroke.originalRecord.isEmpty, stroke.originalRecord.count <= 8*1024*1024 else { throw RemarkableImportError.invalid }
                    pointBudget -= stroke.points.count
                    guard pointBudget >= 0 else { throw RemarkableImportError.tooLarge }
                    let raw = try JSONDecoder().decode(OriginalRecord.self, from: stroke.originalRecord)
                    guard stroke.sourceID == "\(raw.sourceID.part1):\(raw.sourceID.part2)", raw.layerPath == [layer.sourceID],
                          [5,18].contains(raw.native.tool), raw.native.color_rgba == stroke.color+[255],
                          raw.native.points.count == stroke.points.count else { throw RemarkableImportError.invalid }
                    for (point, native) in zip(stroke.points, raw.native.points) {
                        guard point.count == 2, point.allSatisfy(\.isFinite),
                              [native.x,native.y,native.width,native.pressure,native.speed,native.direction].allSatisfy(\.isFinite),
                              (0...255).contains(native.pressure),
                              abs(stroke.width-native.width/4*page.coordinateScale) < 0.00001,
                              abs(point[0]-(native.x+page.sourceXOffset)*page.coordinateScale) < 0.00001,
                              abs(point[1]-native.y*page.coordinateScale) < 0.00001,
                              (-bleed...page.geometry.width+bleed).contains(point[0]),
                              (-bleed...page.geometry.height+bleed).contains(point[1]) else { throw RemarkableImportError.invalid }
                    }
                    strokeCount += 1
                }
            }
            guard strokeCount > 0, strokeCount == page.visibleStrokes else { throw RemarkableImportError.invalid }
        }
    }

    func translatedBackup(from reference: PortableBackup) throws -> PortableBackup {
        guard reference.library.notebooks.count == 1,
              let archive = reference.library.notebooks[0].sourceArchive,
              let archiveData = reference.assets[archive] else { throw RemarkableImportError.invalid }
        let package = try RemarkablePackage.decode(archiveData)
        guard let data = package.files["preservation"]?.data else { throw RemarkableImportError.invalid }
        let report = try JSONDecoder().decode(RemarkablePreservationReport.self, from: data)
        try validate(package: package, report: report)
        guard reference.library.notebooks[0].pages.count == report.pages.count else { throw RemarkableImportError.invalid }
        var result = reference
        result.library.notebooks[0].subtitle = "\(pages.count) pages with translated highlighter ink"
        for source in pages {
            let index = source.referencePageIndex, paperName = "\(UUID().uuidString).pdf"
            var page = result.library.notebooks[0].pages[index]
            page.referenceArtwork = nil
            page.geometry = source.geometry; page.paper = .blank; page.background = nil; page.sourceText = nil
            page.pdf = PDFPageReference(file: paperName, index: 0)
            page.originalTemplateVisible = true
            page.layers = try source.layers.map { layer in
                var translated = InkLayer(name: layer.name, visible: layer.visible, highlights: try layer.strokes.map { stroke in
                    // Keep the signed source coordinates and its original
                    // center translation as separate drawing commands. Moving
                    // the center into each point changes fractional edge pixels.
                    let record = try JSONDecoder().decode(RawRecord.self,from: stroke.originalRecord)
                    guard let first = record.native.points.first else { throw RemarkableImportError.invalid }
                    let basis = HighlighterStroke.RenderBasis(
                        points: record.native.points.map { CGPoint(x: $0.x,y: $0.y) },width: CGFloat(first.width/4),
                        scale: CGFloat(source.coordinateScale),
                        offset: CGPoint(x: source.sourceXOffset*source.coordinateScale,y: 0))
                    let result = HighlighterStroke(points: stroke.points.map { CGPoint(x: $0[0], y: $0[1]) },
                        width: CGFloat(stroke.width),
                        color: .init(red: stroke.color[0], green: stroke.color[1], blue: stroke.color[2]),
                        originalRecord: stroke.originalRecord,renderBasis: basis)
                    guard result.isValid else { throw RemarkableImportError.invalid }
                    return result
                })
                translated.belowText = true
                return translated
            }
            for layer in page.layers { try layer.validateInk() }
            result.library.notebooks[0].pages[index] = page
            result.assets[paperName] = source.backgroundPDF.data
        }
        return result
    }
}
