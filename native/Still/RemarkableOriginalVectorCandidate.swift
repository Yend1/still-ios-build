import CoreGraphics
import Foundation
import PDFKit

/// Named, editable ink recovered from the exported paint program. The source
/// archive remains authoritative for individual strokes merged by the exporter.
struct RemarkableOriginalVectorCandidate: Decodable {
    struct StrokeID: Codable, Hashable {
        let part1: UInt64
        let part2: UInt64
    }

    struct Paint: Decodable {
        struct SourceSpace {
            let pdfHeight: CGFloat
            let matrices: [ReferenceFineliner.SourceBasis.Matrix]
        }
        let order: Int?
        let rgb: [Double]
        let sourceStrokeIDs: [StrokeID]?
        let points: [[Double]]?
        let contours: [[[Double]]]?
        let width: Double?
        let contourData: Data?
        var darkenOpacity: CGFloat? = nil

        func stroke(scale: Double, budget: inout Int, layerOrder: Int? = nil,
                    sourceSpace: SourceSpace? = nil, usesWitnessOrder: Bool = false) throws -> ReferenceFineliner.Stroke {
            let ids = sourceStrokeIDs ?? []
            let validAttribution: Bool
            if usesWitnessOrder {
                validAttribution = sourceStrokeIDs == nil && layerOrder == nil && sourceSpace != nil && darkenOpacity == nil
            } else if layerOrder != nil {
                validAttribution = sourceStrokeIDs == nil && order == nil && (sourceSpace != nil || contours == nil)
            } else {
                validAttribution = contourData == nil && (1...1000).contains(ids.count) && Set(ids).count == ids.count
            }
            guard rgb.count == 3, rgb.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  let rank = layerOrder ?? order, (0..<1_000_000).contains(rank), validAttribution
            else { throw RemarkableImportError.invalid }
            func coordinates(_ rows: [[Double]]) throws -> [CGPoint] {
                guard rows.count <= budget else { throw RemarkableImportError.tooLarge }
                budget -= rows.count
                return try rows.map { point in
                    guard point.count == 2, point.allSatisfy({ $0.isFinite && abs($0) <= 100_000 }) else {
                        throw RemarkableImportError.invalid
                    }
                    let factor = sourceSpace == nil ? scale : 1
                    return CGPoint(x: point[0] * factor, y: point[1] * factor)
                }
            }

            let color = ReferenceFineliner.RGB(red: rgb[0], green: rgb[1], blue: rgb[2])
            let ink: ReferenceFineliner.Stroke
            if let sourceSpace {
                guard contourData == nil else { throw RemarkableImportError.invalid }
                let paths: [[CGPoint]]
                if let contours, points == nil, width == nil, (1...16_384).contains(contours.count) {
                    paths = try contours.map { try coordinates($0) }
                } else if let points, contours == nil, width != nil {
                    paths = [try coordinates(points)]
                } else { throw RemarkableImportError.invalid }
                let basis = ReferenceFineliner.SourceBasis(pdfHeight: sourceSpace.pdfHeight, pageScale: CGFloat(scale),
                    matrices: sourceSpace.matrices, paths: paths, lineWidth: width.map { CGFloat($0) })
                guard basis.isValid else { throw RemarkableImportError.invalid }
                let projected = basis.projectedPaths
                ink = .init(points: width == nil ? [] : projected[0], width: basis.projectedWidth, color: color,
                    contours: width == nil ? projected : nil, originalPaintOrder: rank, sourceBasis: basis)
            } else if let contourData, contours == nil, points == nil, width == nil {
                ink = .init(points: [], width: 1, color: color, contours: try unpackContours(contourData, scale: scale, budget: &budget),
                            originalPaintOrder: rank)
            } else if let contours, contourData == nil, points == nil, width == nil {
                guard (1...16_384).contains(contours.count), contours.allSatisfy({ $0.count >= 3 }) else {
                    throw RemarkableImportError.invalid
                }
                ink = .init(points: [], width: 1, color: color,
                            contours: try contours.map { try coordinates($0) }, originalPaintOrder: rank)
            } else if let points, let width, contours == nil, contourData == nil,
                      points.count >= 2, layerOrder != nil || ids.count == 1 {
                ink = .init(points: try coordinates(points), width: CGFloat(width * scale),
                            color: color, originalPaintOrder: rank)
            } else {
                throw RemarkableImportError.invalid
            }
            var styled = ink
            styled.darkenOpacity = darkenOpacity
            guard styled.isValid else { throw RemarkableImportError.invalid }
            return styled
        }

        private func unpackContours(_ data: Data, scale: Double, budget: inout Int) throws -> [[CGPoint]] {
            // Each ring starts with a little-endian point count, followed by pairs
            // of Float32 coordinates copied exactly from the PDF renderer.
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var offset = 0
                var rings: [[CGPoint]] = []
                func word() -> UInt32 {
                    defer { offset += 4 }
                    return UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                }
                while offset < bytes.count {
                    guard bytes.count - offset >= 4, rings.count < 16_384 else { throw RemarkableImportError.invalid }
                    let count = Int(word())
                    guard count >= 3, count <= (bytes.count - offset) / 8 else { throw RemarkableImportError.invalid }
                    guard count <= budget else { throw RemarkableImportError.tooLarge }
                    budget -= count
                    var ring: [CGPoint] = []
                    ring.reserveCapacity(count)
                    for _ in 0..<count {
                        let x = Float(bitPattern: word()), y = Float(bitPattern: word())
                        guard x.isFinite, y.isFinite, abs(x) <= 100_000, abs(y) <= 100_000 else {
                            throw RemarkableImportError.invalid
                        }
                        ring.append(CGPoint(x: Double(x) * scale, y: Double(y) * scale))
                    }
                    rings.append(ring)
                }
                return rings
            }
        }
    }

    struct Layer: Decodable {
        let id: String
        let name: String
        let visible: Bool
        let strokes: [Paint]
    }

    struct LayerWitness: Decodable {
        let id: String
        let inkSHA256: String
        let sceneSHA256: String
        var isValid: Bool {
            [inkSHA256, sceneSHA256].allSatisfy { $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) }
        }
    }

    struct Page: Decodable {
        let layerWitnesses: [LayerWitness]?
        let sourceID: String
        let referencePageIndex: Int
        let sceneSHA256: String
        let pdfSize: [Double]
        let sourceTransforms: [ReferenceFineliner.SourceBasis.Matrix]?
        let layers: [Layer]

        var sourceSpace: Paint.SourceSpace? {
            guard let sourceTransforms, pdfSize.count == 2 else { return nil }
            return Paint.SourceSpace(pdfHeight: CGFloat(pdfSize[1]), matrices: sourceTransforms)
        }
    }

    private struct Inspection: Decodable {
        struct Member: Decodable { let name: String; let sha256: String }
        let members: [Member]?
        let still_vector_layer_candidate: RemarkableOriginalVectorCandidate?
    }

    /// Check recovered blank-page owners against the native tree. For multiple
    /// painted layers the producer also binds a separate tablet export to each.
    struct SourceLayers: Decodable {
        struct Scene: Decodable { let layer_tree: Node? }
        struct Node: Decodable {
            struct Sequence: Decodable { let deleted_length: Int? }
            let type: String?
            let id: String?
            let name: String?
            let visible: Bool?
            let children_in_order: [Node]?
            let sequence: Sequence?

            func containsInk(depth: Int) throws -> Bool {
                guard depth <= 100 else { throw RemarkableImportError.invalid }
                switch type {
                case "Line": return true
                case "NoneType" where (sequence?.deleted_length ?? 0) > 0: return false
                case "group":
                    guard let children_in_order, let visible, depth == 0 || name == "" else {
                        throw RemarkableImportError.invalid
                    }
                    var painted = false
                    for child in children_in_order {
                        if try child.containsInk(depth: depth + 1) { painted = true }
                    }
                    guard visible || !painted else { throw RemarkableImportError.invalid }
                    return painted
                default: throw RemarkableImportError.invalid
                }
            }
        }
        let scenes: [String: Scene]
        func validate(_ entry: Page, scene: String, allowsIsolatedExports: Bool) throws {
            guard let root = scenes[scene]?.layer_tree, root.visible == true,
                  let groups = root.children_in_order, groups.count > 1, groups.count == entry.layers.count
            else { throw RemarkableImportError.invalid }
            let owners = entry.layers.filter { !$0.strokes.isEmpty }
            if owners.count != 1 || entry.layerWitnesses != nil {
                guard allowsIsolatedExports, owners.count > 1, let witnesses = entry.layerWitnesses,
                      witnesses.map(\.id) == owners.map(\.id), witnesses.allSatisfy(\.isValid),
                      Set(witnesses.map(\.sceneSHA256)).count == owners.count
                else { throw RemarkableImportError.invalid }
            }
            for (group, layer) in zip(groups, entry.layers) {
                guard group.type == "group", group.id == layer.id, group.name == layer.name,
                      group.visible == layer.visible, try group.containsInk(depth: 0) == !layer.strokes.isEmpty
                else { throw RemarkableImportError.invalid }
            }
        }
    }

    let schema: Int
    let nativeSHA256: String
    let displayPDFSHA256: String
    let pages: [Page]
    private var usesLayerPaintOrder: Bool { (2...4).contains(schema) }
    private var requiresSourceSpace: Bool { (3...8).contains(schema) }
    private var usesWitnessOrder: Bool { schema == 5 || schema == 7 || schema == 8 }

    private func supportsPackageVersion(_ version: Int) -> Bool {
        switch schema {
        case 1, 6, 7, 8: return version == 2
        case 2: return version == 1 || version == 2
        case 3...5: return version == 1
        default: return false
        }
    }

    static func read(from package: RemarkablePackage, report: RemarkablePreservationReport,
                     separatedReference: RemarkableReferenceCandidate?) throws -> Self? {
        guard let bytes = package.files["inspection"]?.data else { throw RemarkableImportError.invalid }
        // Older stillremarkable packages may use a smaller inspection object.
        let inspection = try JSONDecoder().decode(Inspection.self, from: bytes)
        guard let candidate = inspection.still_vector_layer_candidate else { return nil }
        guard candidate.supportsPackageVersion(package.version),
              candidate.nativeSHA256 == package.files["native"]?.sha256,
              candidate.displayPDFSHA256 == package.displayReferencePDF?.sha256,
              let pdfFile = package.displayReferencePDF, let pdf = PDFDocument(data: pdfFile.data),
              (1...500).contains(candidate.pages.count),
              candidate.pages.map(\.referencePageIndex) == Array(Set(candidate.pages.map(\.referencePageIndex))).sorted(),
              let members = inspection.members, Set(members.map(\.name)).count == members.count
        else { throw RemarkableImportError.invalid }
        let archiveMembers = Dictionary(uniqueKeysWithValues: members.map { ($0.name, $0.sha256) })
        let referencePages = Dictionary(uniqueKeysWithValues: (separatedReference?.pages ?? []).map {
            ($0.referencePageIndex, $0)
        })

        let sourceLayers = (7...8).contains(candidate.schema) ? try JSONDecoder().decode(SourceLayers.self, from: bytes) : nil
        var budget = 1_000_000
        for entry in candidate.pages {
            let index = entry.referencePageIndex
            guard report.pages.indices.contains(index), let originalPage = pdf.page(at: index),
                  let reference = originalPage.pageRef, originalPage.rotation == 0,
                  let canvas = NotebookPDF.canvasGeometry(reference),
                  entry.pdfSize.count == 2, entry.pdfSize.allSatisfy({ $0.isFinite && $0 > 0 }),
                  entry.pdfSize == [Double(originalPage.bounds(for: .cropBox).width),
                                    Double(originalPage.bounds(for: .cropBox).height)],
                  entry.sceneSHA256 == archiveMembers[package.document.id + "/" + entry.sourceID + ".rm"],
                  candidate.requiresSourceSpace == (entry.sourceSpace != nil)
            else { throw RemarkableImportError.invalid }
            let source = report.pages[index]
            let sceneGroups = source.ink.flatMap(\.groups_in_scene_order)
            let groups = sceneGroups.filter { $0.path?.count == 1 }
            guard source.id == entry.sourceID,
                  (1...100).contains(entry.layers.count), entry.layers.count == groups.count,
                  Set(entry.layers.map(\.id)).count == entry.layers.count,
                  zip(entry.layers, groups).allSatisfy({ layer, group in
                      layer.id == group.id && layer.name == group.name && layer.name.count <= 1000
                          && layer.visible == group.visible_through_ancestors
                          && (layer.visible || layer.strokes.isEmpty)
                  }) else { throw RemarkableImportError.invalid }
            if package.version == 1 {
                guard let saved = referencePages[index], saved.sourceID == entry.sourceID,
                      saved.proof.source_scene_sha256 == entry.sceneSHA256 else { throw RemarkableImportError.invalid }
            } else if source.template.reference != "Blank" {
                throw RemarkableImportError.invalid
            }
            // With a single visible source layer, the export establishes layer
            // ownership without claiming which source stroke formed a contour.
            if candidate.usesLayerPaintOrder {
                guard source.ink.count == 1, groups.count == 1, let owner = groups.first,
                      let ownerID = owner.id, owner.visible_through_ancestors,
                      sceneGroups.allSatisfy({ group in
                          guard let path = group.path, path.first == ownerID,
                                group.visible_through_ancestors else { return false }
                          return path.count == 1 || group.name.isEmpty
                      }) else { throw RemarkableImportError.invalid }
            }

            let paints = entry.layers.flatMap(\.strokes)
            guard !paints.isEmpty, candidate.schema == 4 || paints.allSatisfy({ $0.darkenOpacity == nil })
            else { throw RemarkableImportError.invalid }
            if !candidate.usesLayerPaintOrder {
                let orders = paints.compactMap(\.order).sorted()
                guard orders.elementsEqual(0..<paints.count) else { throw RemarkableImportError.invalid }
            }
            try sourceLayers?.validate(entry, scene: package.document.id + "/" + entry.sourceID + ".rm",
                                       allowsIsolatedExports: candidate.schema == 8)
            if candidate.usesWitnessOrder {
                let owners = Set(groups.compactMap(\.id))
                guard source.ink.count == 1, owners.count == groups.count,
                      sceneGroups.allSatisfy({ group in
                          guard let path = group.path, let owner = path.first, owners.contains(owner) else { return false }
                          return path.count == 1 || group.name.isEmpty
                      }) else { throw RemarkableImportError.invalid }
            }
            for layer in entry.layers {
                guard layer.strokes.count <= 100_000 else { throw RemarkableImportError.tooLarge }
                for (order, paint) in layer.strokes.enumerated() {
                    _ = try paint.stroke(scale: canvas.width / entry.pdfSize[0], budget: &budget,
                                         layerOrder: candidate.usesLayerPaintOrder ? order : nil,
                                         sourceSpace: entry.sourceSpace, usesWitnessOrder: candidate.usesWitnessOrder)
                }
            }
        }
        return candidate
    }

    func translatedBackup(from backup: PortableBackup) throws -> PortableBackup {
        guard backup.library.notebooks.count == 1 else { throw RemarkableImportError.invalid }
        var result = backup
        var budget = 1_000_000
        for entry in pages {
            let index = entry.referencePageIndex
            guard result.library.notebooks[0].pages.indices.contains(index) else { throw RemarkableImportError.invalid }
            var page = result.library.notebooks[0].pages[index]
            guard let paper = page.referenceArtwork?.paper else { throw RemarkableImportError.invalid }
            let scale = page.canvas.width / entry.pdfSize[0]
            guard abs(page.canvas.height - entry.pdfSize[1] * scale) < 0.0001 else { throw RemarkableImportError.invalid }
            let layers = try entry.layers.map { layer in
                InkLayer(name: layer.name, visible: layer.visible,
                         fineliners: try layer.strokes.enumerated().map { order, paint in
                             try paint.stroke(scale: scale, budget: &budget, layerOrder: usesLayerPaintOrder ? order : nil,
                                              sourceSpace: entry.sourceSpace, usesWitnessOrder: usesWitnessOrder)
                         },
                         belowText: true)
            }
            page.layers = layers
            page.pdf = paper
            page.referenceArtwork = nil
            page.originalTemplateVisible = true
            result.library.notebooks[0].pages[index] = page
        }
        return result
    }
}
