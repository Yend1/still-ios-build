import Foundation
import PencilKit
import UIKit
import PDFKit
import CryptoKit

/// A translated copy. Exact source bytes remain in the notebook's archive.
/// Geometry comparison on the PC does not prove PencilKit brush equivalence.
struct RemarkableEditableCandidate: Decodable {
    struct Stroke: Decodable {
        var sourceID: String
        var sourceTool: Int
        var width: Double
        var color: [Double]
        var points: [[Double]] // Saved canvas x/y, followed by normalized pressure.
        var originalRecord: Data? = nil
    }
    struct Layer: Decodable { var sourceID: String; var name: String; var visible: Bool; var strokes: [Stroke] }
    struct Background: Decodable {
        var pageIndex: Int
        var backgroundPathCount: Int
        var removedInkPathCount: Int
        var vectorGeometryMatched: Bool
        var serializationPixelsMatched: Bool
    }
    struct ReferenceFrame: Decodable {
        var source: String
        var uniformScale: Double
        var sourceXOffset: Double
        var edgeBleedSourceUnits: Double
    }
    struct Page: Decodable {
        var sourceID: String
        var referencePageIndex: Int
        var template: String
        var geometry: PageGeometry
        var layers: [Layer]
        var visibleGeometryMatched: Bool
        var blankReferenceMatched: Bool
        var hiddenStrokesUnverified: Int
        var sourcePaperSize: [Double]?
        var referenceCanvasSize: [Double]?
        var coordinateScale: Double?
        var sourceXOffset: Double?
        var referenceBackground: Background?
        var referenceFrame: ReferenceFrame?
    }
    struct Inspection: Decodable { var still_editable_candidate: RemarkableEditableCandidate? }
    var format: String
    var version: Int
    var nativeSHA256: String
    var referencePDFSHA256: String
    var fullFidelityVerified: Bool
    var nativeRenderingVerified: Bool
    var pages: [Page]
    var backgroundPDF: RemarkablePackage.File?

    static func read(from package: RemarkablePackage, report: RemarkablePreservationReport) throws -> Self? {
        guard let data = package.files["inspection"]?.data else { throw RemarkableImportError.invalid }
        let value = try JSONDecoder().decode(Inspection.self, from: data).still_editable_candidate
        try value?.validate(package: package, report: report)
        return value
    }

    func validate(package: RemarkablePackage, report: RemarkablePreservationReport) throws {
        guard format == "still.remarkable-editable-candidate", (1...6).contains(version),
              !fullFidelityVerified, !nativeRenderingVerified,
              nativeSHA256 == package.files["native"]?.sha256,
              referencePDFSHA256 == package.files["referencePDF"]?.sha256,
              (1...500).contains(pages.count), report.pages.count <= 500,
              (version >= 5 ? pages.count <= report.pages.count : pages.count == report.pages.count),
              report.pages.count == report.reference_pdf_page_count,
              Set(pages.map(\.sourceID)).count == pages.count,
              pages.map(\.referencePageIndex) == Array(Set(pages.map(\.referencePageIndex))).sorted() else { throw RemarkableImportError.invalid }
        let reference = try required(PDFDocument(data: required(package.files["referencePDF"]?.data)))
        var background: PDFDocument?
        if version == 3 || (version >= 4 && backgroundPDF != nil) {
            let file = try required(backgroundPDF)
            guard file.byteCount == file.data.count, file.byteCount <= 100 * 1024 * 1024,
                  file.sha256 == SHA256.hash(data: file.data).map({ String(format: "%02x", $0) }).joined(),
                  let pdf = PDFDocument(data: file.data), !pdf.isLocked, pdf.pageCount == report.pages.count,
                  pages.contains(where: { $0.referenceBackground != nil }) else { throw RemarkableImportError.invalid }
            background = pdf
        } else if backgroundPDF != nil || pages.contains(where: { $0.referenceBackground != nil }) {
            throw RemarkableImportError.invalid
        }
        var budget = 1_000_000
        for (position, page) in pages.enumerated() {
            let index = version >= 5 ? page.referencePageIndex : position
            guard report.pages.indices.contains(index) else { throw RemarkableImportError.invalid }
            let source = report.pages[index]
            let archivedLayers = source.ink.flatMap(\.groups_in_scene_order)
            guard page.sourceID == source.id, UUID(uuidString: page.sourceID) != nil,
                  page.referencePageIndex == index, !page.template.isEmpty, page.template.count <= 1000,
                  page.template == source.template.reference,
                  page.template == "Blank" || (version >= 3 && page.referenceBackground != nil),
                  page.geometry.isValid, (1...100).contains(page.layers.count),
                  Set(page.layers.map(\.sourceID)).count == page.layers.count,
                  archivedLayers.count == page.layers.count else { throw RemarkableImportError.invalid }
            if version >= 2 {
                guard let nominal = page.sourcePaperSize, nominal.count == 2,
                      let full = page.referenceCanvasSize, full.count == 2,
                      (nominal + full).allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1_000_000 }),
                      source.ink.count == 1, nominal == source.ink[0].page_settings?.paper_size,
                      let scale = page.coordinateScale, scale.isFinite, scale > 0, scale <= 1,
                      let offset = page.sourceXOffset, offset.isFinite,
                      abs(offset - nominal[0]/2) <= (version >= 4 && page.referenceFrame != nil ? 0.5 : 0.00001),
                      abs(page.geometry.width - full[0]*scale) < 0.00001,
                      abs(page.geometry.height - full[1]*scale) < 0.00001,
                      let pdfPage = reference.page(at: index), pdfPage.rotation == 0 else {
                    throw RemarkableImportError.invalid
                }
                let media = pdfPage.bounds(for: .mediaBox), crop = pdfPage.bounds(for: .cropBox)
                guard media == crop, media.origin == .zero, media.width > 0, media.height > 0,
                      abs(full[0]/full[1] - Double(media.width/media.height)) < 0.00001 else {
                    throw RemarkableImportError.invalid
                }
                if let frame = page.referenceFrame {
                    guard version >= 4, frame.source == "pdf-page-transforms",
                          frame.uniformScale.isFinite, frame.uniformScale > 0,
                          frame.sourceXOffset == offset, frame.edgeBleedSourceUnits == 1,
                          abs(full[0]*frame.uniformScale - Double(media.width)) < 0.001,
                          abs(full[1]*frame.uniformScale - Double(media.height)) < 0.001,
                          abs(nominal[0]*frame.uniformScale - Double(media.width)) < 1,
                          Double(media.height) - nominal[1]*frame.uniformScale > -1 else {
                        throw RemarkableImportError.invalid
                    }
                }
                if let background {
                    guard let paper = background.page(at: index), paper.rotation == 0,
                          paper.bounds(for: .mediaBox) == media,
                          paper.bounds(for: .cropBox) == crop else { throw RemarkableImportError.invalid }
                }
            }
            guard version >= 4 || page.referenceFrame == nil else { throw RemarkableImportError.invalid }
            let bleed = (page.referenceFrame?.edgeBleedSourceUnits ?? 0) * (page.coordinateScale ?? 1)
            var ids = Set<String>(), visibleStrokes = 0, hiddenStrokes = 0
            for (layerIndex, layer) in page.layers.enumerated() {
                let original = archivedLayers[layerIndex]
                guard !layer.sourceID.isEmpty, layer.sourceID.count <= 256, layer.name.count <= 1000,
                      original.id == layer.sourceID, original.name == layer.name,
                      original.visible == layer.visible,
                      original.visible_through_ancestors == layer.visible else { throw RemarkableImportError.invalid }
                for stroke in layer.strokes {
                    guard !stroke.sourceID.isEmpty, stroke.sourceID.count <= 128,
                          ids.insert(stroke.sourceID).inserted, [4, 17].contains(stroke.sourceTool),
                          stroke.width.isFinite, stroke.width > 0, stroke.width <= 100,
                          stroke.color.count == 4, stroke.color.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                          stroke.color[3] == 1, (2...200_000).contains(stroke.points.count) else {
                        throw RemarkableImportError.invalid
                    }
                    budget -= stroke.points.count
                    guard budget >= 0 else { throw RemarkableImportError.tooLarge }
                    for point in stroke.points {
                        guard point.count == 3, point.allSatisfy(\.isFinite),
                              (-bleed...page.geometry.width+bleed).contains(point[0]),
                              (-bleed...page.geometry.height+bleed).contains(point[1]), (0...1).contains(point[2]) else {
                            throw RemarkableImportError.invalid
                        }
                    }
                    if version == 6 { try validateOriginal(stroke, layer: layer, page: page) }
                    else if stroke.originalRecord != nil { throw RemarkableImportError.invalid }
                }
                if layer.visible { visibleStrokes += layer.strokes.count } else { hiddenStrokes += layer.strokes.count }
            }
            guard page.hiddenStrokesUnverified == hiddenStrokes,
                  page.blankReferenceMatched == (visibleStrokes == 0),
                  page.visibleGeometryMatched == (visibleStrokes > 0) else { throw RemarkableImportError.invalid }
            if let paper = page.referenceBackground {
                guard version >= 3, page.template != "Blank", paper.pageIndex == index,
                      paper.backgroundPathCount > 0, paper.removedInkPathCount == visibleStrokes,
                      paper.vectorGeometryMatched, paper.serializationPixelsMatched,
                      source.ink[0].page_settings?.template_visible == true else {
                    throw RemarkableImportError.invalid
                }
            }
        }
    }

    private struct OriginalRecord: Decodable {
        struct ID: Decodable { var part1: UInt64; var part2: UInt64 }
        struct Point: Decodable { var x: Double; var y: Double; var width: Double; var pressure: Double; var speed: Double; var direction: Double }
        struct Line: Decodable { var tool: Int; var points: [Point] }
        var sourceID: ID
        var layerPath: [String]
        var native: Line
    }
    private func validateOriginal(_ stroke: Stroke, layer: Layer, page: Page) throws {
        guard let data = stroke.originalRecord, !data.isEmpty, data.count <= 8*1024*1024,
              let scale = page.coordinateScale, let offset = page.sourceXOffset else { throw RemarkableImportError.invalid }
        let raw = try JSONDecoder().decode(OriginalRecord.self, from: data)
        guard stroke.sourceID == "\(raw.sourceID.part1):\(raw.sourceID.part2)", raw.layerPath == [layer.sourceID],
              raw.native.tool == stroke.sourceTool, raw.native.points.count == stroke.points.count else { throw RemarkableImportError.invalid }
        for (point, native) in zip(stroke.points, raw.native.points) {
            guard [native.x, native.y, native.width, native.pressure, native.speed, native.direction].allSatisfy(\.isFinite),
                  (0...255).contains(native.pressure),
                  abs(point[0]-(native.x+offset)*scale) < 0.00001,
                  abs(point[1]-native.y*scale) < 0.00001,
                  abs(point[2]-native.pressure/255) < 0.00001,
                  abs(stroke.width-native.width/4*scale) < 0.00001 else { throw RemarkableImportError.invalid }
        }
    }

    func translatedBackup(from reference: PortableBackup) throws -> PortableBackup {
        guard reference.library.notebooks.count == 1,
              (version >= 5 ? reference.library.notebooks[0].pages.count >= pages.count : reference.library.notebooks[0].pages.count == pages.count),
              let archive = reference.library.notebooks[0].sourceArchive,
              let archiveData = reference.assets[archive] else { throw RemarkableImportError.invalid }
        // Recheck this source binding at the conversion boundary as well as review.
        let package = try RemarkablePackage.decode(archiveData)
        let reportData = try required(package.files["preservation"]?.data)
        let report = try JSONDecoder().decode(RemarkablePreservationReport.self, from: reportData)
        try validate(package: package, report: report)
        guard reference.library.notebooks[0].pages.count == report.pages.count else { throw RemarkableImportError.invalid }
        var result = reference
        let backgroundName = backgroundPDF.map { _ in "\(UUID().uuidString).pdf" }
        result.library.notebooks[0].subtitle = "Translated reMarkable handwriting"
        for source in pages {
            let index = source.referencePageIndex
            var page = result.library.notebooks[0].pages[index]
            page.referenceArtwork = nil
            page.geometry = source.geometry; page.paper = .blank
            page.pdf = nil; page.background = nil; page.sourceText = nil
            if let paper = source.referenceBackground, let backgroundName {
                page.pdf = PDFPageReference(file: backgroundName, index: paper.pageIndex)
            }
            page.originalTemplateVisible = page.pdf == nil ? nil : true
            page.layers = source.layers.map { layer in
                if version == 6 {
                    return InkLayer(name: layer.name, visible: layer.visible, fineliners: layer.strokes.map { stroke in
                        ReferenceFineliner.Stroke(points: stroke.points.map { CGPoint(x: $0[0], y: $0[1]) },
                            width: CGFloat(stroke.width),
                            color: .init(red: stroke.color[0], green: stroke.color[1], blue: stroke.color[2]),
                            originalRecord: stroke.originalRecord)
                    })
                }
                var ink = InkLayer(name: layer.name, visible: layer.visible)
                let strokes = layer.strokes.map { stroke in
                    let color = UIColor(red: CGFloat(stroke.color[0]), green: CGFloat(stroke.color[1]),
                                        blue: CGFloat(stroke.color[2]), alpha: 1)
                    let points = stroke.points.enumerated().map { pointIndex, point in
                        PKStrokePoint(location: CGPoint(x: point[0], y: point[1]), timeOffset: Double(pointIndex) / 120,
                                      size: CGSize(width: stroke.width, height: stroke.width), opacity: 1,
                                      force: CGFloat(point[2]), azimuth: 0, altitude: .pi / 2)
                    }
                    return PKStroke(ink: PKInk(.monoline, color: color),
                                    path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0)))
                }
                ink.setDrawing(PKDrawing(strokes: strokes))
                return ink
            }
            result.library.notebooks[0].pages[index] = page
        }
        // Keep the original capsule and, when present, the separately derived
        // vector paper. The original flattened ink is not behind editable ink.
        if version < 5 { result.assets = [archive: archiveData] }
        if let backgroundName, let backgroundPDF { result.assets[backgroundName] = backgroundPDF.data }
        return result
    }

    private func required<T>(_ value: T?) throws -> T {
        guard let value else { throw RemarkableImportError.invalid }; return value
    }
}
