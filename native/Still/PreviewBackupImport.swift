import Foundation
import PencilKit
import UIKit

enum StillBackupDecoder {
    private struct Format: Decodable {
        let native: Bool
        let preview: Bool
        enum Keys: String, CodingKey { case library, notebooks }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            native = values.contains(.library); preview = values.contains(.notebooks)
        }
    }
    static func decode(_ data: Data) throws -> PortableBackup {
        let format = try JSONDecoder().decode(Format.self, from: data)
        guard format.native != format.preview else { throw PreviewImportError.invalid }
        if format.native { return try JSONDecoder().decode(PortableBackup.self, from: data) }
        return try PreviewBackupImport.convert(data)
    }
}

enum PreviewImportError: LocalizedError {
    case invalid, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalid: return "This preview backup contains invalid or unsupported notebook data. Your existing notes have not changed."
        case .tooLarge: return "This preview backup is too large to convert at once. Export individual notebook backups from Still on Windows."
        }
    }
}

/// Converts the preview's visible vector geometry into editable, constant-width
/// PencilKit ink. The original vectors remain in a per-notebook source backup.
enum PreviewBackupImport {
    private struct Backup: Decodable { var version: Int; var notebooks: [Book]; var folders: [String] }
    private struct Book: Codable {
        var id: String; var title: String; var subtitle: String?; var color: String
        var folder: String?; var tags: [String]; var favorite: Bool
        var deletedAt: Double?; var createdAt: Double?; var modifiedAt: Double?; var lastPage: Int?
        var pages: [Page]
    }
    private struct Page: Codable {
        var id: String; var paper: String; var text: String; var bookmarked: Bool
        var background: String?; var layers: [Layer]; var tags: [String]?
    }
    private struct Layer: Codable {
        var id: String; var name: String; var visible: Bool; var locked: Bool; var opacity: Double
        var strokes: [Stroke]
    }
    private struct Stroke: Codable { var id: String?; var tool: String; var color: String; var width: Double; var points: [[Double]] }
    private struct ArchivedBook: Encodable { var version = 1; var notebooks: [Book]; var folders: [String] }
    private static let tools: Set<String> = ["pen", "fineliner", "pencil", "fountain", "marker", "highlighter", "watercolor", "crayon", "line", "rectangle", "ellipse", "eraser", "select"]

    static func convert(_ data: Data) throws -> PortableBackup {
        guard data.count <= 50 * 1024 * 1024 else { throw PreviewImportError.tooLarge }
        let source = try JSONDecoder().decode(Backup.self, from: data)
        guard source.version == 1, source.notebooks.count <= 5000 else { throw PreviewImportError.invalid }
        var library = Library(), assets: [String: Data] = [:], pointBudget = 1_000_000
        library.folders = source.folders
        for original in source.notebooks {
            guard validColor(original.color), !original.pages.isEmpty, original.pages.count <= 500,
                  [original.createdAt, original.modifiedAt, original.deletedAt].compactMap({ $0 }).allSatisfy(\.isFinite) else { throw PreviewImportError.invalid }
            var book = Notebook(title: original.title, subtitle: original.subtitle ?? "", color: original.color, folder: original.folder, tags: original.tags, favorite: original.favorite)
            book.createdAt = original.createdAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
            book.modifiedAt = original.modifiedAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? book.createdAt
            book.deletedAt = original.deletedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            book.lastPage = min(max(0, original.lastPage ?? 0), original.pages.count - 1)
            book.pages = try original.pages.map { source in
                guard let paper = Paper(rawValue: source.paper), !source.layers.isEmpty, source.layers.count <= 100 else { throw PreviewImportError.invalid }
                var page = NotePage(paper: paper, text: source.text)
                page.textLayout = .preview; page.bookmarked = source.bookmarked; page.tags = source.tags ?? []
                page.layers = try source.layers.map { layer in
                    guard layer.opacity.isFinite, (0...1).contains(layer.opacity) else { throw PreviewImportError.invalid }
                    var ink = InkLayer(name: layer.name, visible: layer.visible, locked: layer.locked, opacity: layer.opacity)
                    let strokes = try layer.strokes.flatMap { try convertStroke($0, budget: &pointBudget) }
                    ink.setDrawing(PKDrawing(strokes: strokes))
                    return ink
                }
                if let background = source.background, !background.isEmpty {
                    let pieces = background.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                    guard pieces.count == 2, ["data:image/png;base64", "data:image/jpeg;base64", "data:image/webp;base64"].contains(String(pieces[0])),
                          let bytes = Data(base64Encoded: String(pieces[1])), bytes.count <= 25 * 1024 * 1024,
                          UIImage(data: bytes) != nil else { throw PreviewImportError.invalid }
                    let ext = pieces[0].contains("jpeg") ? "jpg" : pieces[0].contains("webp") ? "webp" : "png"
                    let name = "\(UUID().uuidString).\(ext)"; assets[name] = bytes; page.background = name
                }
                return page
            }
            let archive = "\(UUID().uuidString).stillbackup"
            assets[archive] = try JSONEncoder().encode(ArchivedBook(notebooks: [original], folders: [original.folder].compactMap { $0 }))
            book.sourceArchive = archive
            library.notebooks.append(book)
        }
        return PortableBackup(library: library, assets: assets)
    }

    private static func validColor(_ color: String) -> Bool {
        color.count == 7 && color.first == "#" && UInt64(color.dropFirst(), radix: 16) != nil
    }
    private static func convertStroke(_ stroke: Stroke, budget: inout Int) throws -> [PKStroke] {
        guard tools.contains(stroke.tool), validColor(stroke.color), stroke.width.isFinite, stroke.width > 0, stroke.width <= 100,
              !stroke.points.isEmpty, stroke.points.count <= 200_000,
              stroke.points.allSatisfy({ $0.count >= 2 && $0.allSatisfy { $0.isFinite && abs($0) <= 1_000_000 } }) else { throw PreviewImportError.invalid }
        let multiplier: CGFloat = ["marker": 3, "highlighter": 9, "watercolor": 6, "crayon": 2][stroke.tool] ?? 1
        let alpha: CGFloat = ["highlighter": 0.32, "watercolor": 0.22, "pencil": 0.72, "crayon": 0.6][stroke.tool] ?? 1
        let color = UIColor(hex: stroke.color).withAlphaComponent(alpha), width = CGFloat(stroke.width) * multiplier
        let points = stroke.points.map { CGPoint(x: $0[0], y: $0[1]) }
        let segments = try PreviewGeometry.segments(tool: stroke.tool, points: points, maxPoints: budget)
        return try segments.map { locations in
            budget -= locations.count
            guard budget >= 0 else { throw PreviewImportError.tooLarge }
            let controls = locations.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) / 120, size: CGSize(width: width, height: width), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: PKInk(.monoline, color: color), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
        }
    }
}

enum PreviewGeometry {
    static func segments(tool: String, points: [CGPoint], maxPoints: Int = 1_000_000) throws -> [[CGPoint]] {
        guard let a = points.first, let b = points.last else { return [] }
        if tool == "rectangle" {
            if a.x == b.x || a.y == b.y { return [] }
            let corners = [CGPoint(x: min(a.x,b.x), y: min(a.y,b.y)), CGPoint(x: max(a.x,b.x), y: min(a.y,b.y)), CGPoint(x: max(a.x,b.x), y: max(a.y,b.y)), CGPoint(x: min(a.x,b.x), y: max(a.y,b.y))]
            let result = (0..<4).map { line(corners[$0], corners[($0 + 1) % 4]) }
            guard result.reduce(0, { $0 + $1.count }) <= maxPoints else { throw PreviewImportError.tooLarge }
            return result
        }
        if tool == "ellipse" {
            if a.x == b.x || a.y == b.y { return [] }
            guard maxPoints >= 193 else { throw PreviewImportError.tooLarge }
            return [(0...192).map { i in let angle = CGFloat(i) / 192 * 2 * .pi; return CGPoint(x: (a.x+b.x)/2 + abs(a.x-b.x)/2 * cos(angle), y: (a.y+b.y)/2 + abs(a.y-b.y)/2 * sin(angle)) }]
        }
        if tool == "line" || points.count == 2 {
            let result = line(a,b)
            guard result.count <= maxPoints else { throw PreviewImportError.tooLarge }
            return [result]
        }
        if points.count == 1 {
            guard maxPoints >= 2 else { throw PreviewImportError.tooLarge }
            return [[a, CGPoint(x: a.x + 0.01, y: a.y)]]
        }
        var result = [a], current = a
        for i in 1..<(points.count - 1) {
            let control = points[i], next = points[i + 1]
            let end = CGPoint(x: (control.x+next.x)/2, y: (control.y+next.y)/2)
            let count = steps(hypot(control.x-current.x, control.y-current.y) + hypot(end.x-control.x, end.y-control.y))
            guard result.count + count <= maxPoints else { throw PreviewImportError.tooLarge }
            for j in 1...count {
                let t = CGFloat(j) / CGFloat(count), s = 1 - t
                result.append(CGPoint(x: s*s*current.x + 2*s*t*control.x + t*t*end.x, y: s*s*current.y + 2*s*t*control.y + t*t*end.y))
            }
            current = end
        }
        let tail = line(current,b).dropFirst()
        guard result.count + tail.count <= maxPoints else { throw PreviewImportError.tooLarge }
        result += tail
        return [result]
    }
    private static func steps(_ length: CGFloat) -> Int { max(1, min(512, Int(ceil(length / 2)))) }
    private static func line(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let count = steps(hypot(b.x-a.x,b.y-a.y))
        return (0...count).map { i in let t = CGFloat(i)/CGFloat(count); return CGPoint(x: a.x+(b.x-a.x)*t, y: a.y+(b.y-a.y)*t) }
    }
}
