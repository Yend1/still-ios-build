import Foundation
import ImageIO
import PDFKit
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

enum BookFormat: String, Codable {
    case epub, pdf, txt, cbz

    static let comicType = UTType(importedAs: "com.personal.still.cbz")
    static let fileTypes: [UTType] = [.epub, .pdf, .plainText, comicType, .zip, BookshelfBackup.fileType]

    static func sourceFormat(for url: URL) -> Self? {
        let suffix = url.pathExtension.lowercased()
        return suffix == "zip" ? .cbz : Self(rawValue: suffix)
    }

    static func accepts(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return sourceFormat(for: url) != nil || url.pathExtension.lowercased() == BookshelfBackup.fileExtension
    }
}

enum BookSample: String, CaseIterable {
    case hokusaiManga = "sample-hokusai-manga"
    case littleNemo = "sample-little-nemo"

    var title: String {
        switch self {
        case .hokusaiManga: return "Hokusai Manga"
        case .littleNemo: return "Little Nemo in Slumberland"
        }
    }

    var detail: String {
        switch self {
        case .hokusaiManga: return "Japanese sketchbook · Right to left"
        case .littleNemo: return "Color comic · Left to right"
        }
    }

    var bookID: UUID {
        switch self {
        case .hokusaiManga: return UUID(uuidString: "9E2F01AA-B328-4576-80CE-8E130647A859")!
        case .littleNemo: return UUID(uuidString: "972CDFA9-CF55-433B-83C0-5FC005102DD3")!
        }
    }
}

struct ReadingPosition: Codable, Equatable, Hashable {
    var section = 0
    var offset = 0
}

struct ReadingBookmark: Codable, Identifiable {
    var id = UUID()
    var position: ReadingPosition
    var fraction: Double
}

enum ShelfCategory: String, Codable, CaseIterable {
    case books = "Books", manga = "Manga", comics = "Comics"
}

struct ReadingBook: Codable, Identifiable {
    let id: UUID
    let format: BookFormat
    var title: String
    var author = ""
    var pageCount: Int
    var position = ReadingPosition()
    var fraction = 0.0
    var bookmarks: [ReadingBookmark] = []
    var rightToLeft = false
    var twoPageSpread = false
    var landscapePages: [Int]?
    var originalColor = true
    var tags: [String]?
    var addedAt: Date?
    var category: ShelfCategory?
    var shelfCategory: ShelfCategory {
        category ?? (id == BookSample.hokusaiManga.bookID ? .manga : format == .cbz ? .comics : .books)
    }
    var lastRead: Date?
}

struct ReadingTextMark: Codable, Equatable {
    let section: Int
    let start: Int
    let end: Int
    let tool: ReadingTool
}

enum BookError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

@MainActor
final class Bookshelf: ObservableObject {
    @Published private(set) var books: [ReadingBook] = []
    @Published private(set) var coverRevisions: [UUID: Int] = [:]
    @Published var error: String?
    private let root: URL
    private let manager = FileManager.default
    private let activeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    init(root: URL? = nil) {
        let support = URL.applicationSupportDirectory
        self.root = root ?? Self.defaultRoot(in: support)
        do {
            try manager.createDirectory(at: self.root, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let folders = try manager.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            var broken = false
            books = folders.compactMap { folder in
                guard let id = UUID(uuidString: folder.lastPathComponent) else { return nil }
                do {
                    var book = try JSONDecoder().decode(ReadingBook.self, from: Data(contentsOf: folder.appendingPathComponent("book.json")))
                    if book.addedAt == nil { book.addedAt = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate }
                    guard book.id == id, book.pageCount > 0 else { throw BookError.invalid("Invalid book record.") }
                    return book
                } catch {
                    broken = true
                    return nil
                }
            }
            if broken { self.error = "Some books couldn’t be loaded." }
        } catch { self.error = error.localizedDescription }
    }

    private static func defaultRoot(in support: URL) -> URL {
        return support.appendingPathComponent("StillBooks", isDirectory: true)
    }


    func book(_ id: UUID) -> ReadingBook? { books.first { $0.id == id } }

    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func source(_ book: ReadingBook) -> URL {
        directory(book.id).appendingPathComponent("original.\(book.format.rawValue)")
    }

    func cover(_ book: ReadingBook) -> UIImage? { Self.cover(in: directory(book.id)) }

    func coverLocation(for id: UUID) -> URL { directory(id) }

    nonisolated static func cover(in folder: URL) -> UIImage? {
        return UIImage(contentsOfFile: folder.appendingPathComponent("custom-cover.jpg").path)
            ?? UIImage(contentsOfFile: folder.appendingPathComponent("cover.jpg").path)
    }

    func comicPage(_ book: ReadingBook, _ index: Int) -> URL {
        directory(book.id).appendingPathComponent("page-\(index)")
    }

    func textMarks(_ bookID: UUID) -> [ReadingTextMark] {
        let url = directory(bookID).appendingPathComponent("text-marks.json")
        guard manager.fileExists(atPath: url.path) else { return [] }
        do { return try JSONDecoder().decode([ReadingTextMark].self, from: Data(contentsOf: url)) }
        catch { self.error = error.localizedDescription; return [] }
    }

    func saveTextMarks(_ marks: [ReadingTextMark], bookID: UUID) throws {
        let url = directory(bookID).appendingPathComponent("text-marks.json")
        try JSONEncoder().encode(marks).write(to: url, options: activeOptions)
    }

    func saveDrawing(_ data: Data, bookID: UUID, page: Int) throws {
        try data.write(to: drawingURL(bookID, page), options: activeOptions)
    }

    func drawing(_ bookID: UUID, page: Int) -> Data? { try? Data(contentsOf: drawingURL(bookID, page)) }

    private func drawingURL(_ bookID: UUID, _ page: Int) -> URL {
        directory(bookID).appendingPathComponent("marks-\(page).pkdrawing")
    }

    func edit(_ id: UUID, _ update: (inout ReadingBook) -> Void) {
        guard let index = books.firstIndex(where: { $0.id == id }) else { return }
        var book = books[index]
        update(&book)
        do {
            try persist(book, in: directory(id))
            books[index] = book
        } catch { self.error = error.localizedDescription }
    }

    func setCover(_ data: Data, for id: UUID) throws {
        guard book(id) != nil else { return }
        guard let thumbnail = Self.thumbnail(data), let jpeg = thumbnail.jpegData(compressionQuality: 0.88) else {
            throw BookError.invalid("Choose a readable image for the cover.")
        }
        try jpeg.write(to: directory(id).appendingPathComponent("custom-cover.jpg"), options: activeOptions)
        coverRevisions[id, default: 0] += 1
    }

    func resetCover(_ id: UUID) {
        let url = directory(id).appendingPathComponent("custom-cover.jpg")
        guard manager.fileExists(atPath: url.path) else { return }
        do {
            try manager.removeItem(at: url)
            coverRevisions[id, default: 0] += 1
        } catch { self.error = error.localizedDescription }
    }

    func exportBackups() async throws -> [URL] {
        let ordered = books.sorted { $0.id.uuidString < $1.id.uuidString }
        guard !ordered.isEmpty else { return [] }
        let originals = ordered.map { ($0, directory($0.id)) }
        let target = manager.temporaryDirectory.appendingPathComponent("Still-Books-\(UUID().uuidString)", isDirectory: true)
        let writing = Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            try manager.createDirectory(at: target, withIntermediateDirectories: false,
                                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            do {
                return try originals.map { book, directory in
                    try Task.checkCancellation()
                    let cleaned = book.title.unicodeScalars.prefix(40).map { scalar in
                        CharacterSet.alphanumerics.contains(scalar) || scalar == " " || scalar == "-" ? Character(scalar) : "-"
                    }
                    let label = String(cleaned).trimmingCharacters(in: .whitespaces)
                    let url = target.appendingPathComponent("\(label.isEmpty ? "Book" : label)-\(book.id.uuidString)")
                        .appendingPathExtension(BookshelfBackup.fileExtension)
                    try BookshelfBackup.write(book, from: directory, to: url)
                    return url
                }
            } catch {
                try? manager.removeItem(at: target)
                throw error
            }
        }
        return try await withTaskCancellationHandler(operation: { try await writing.value }, onCancel: { writing.cancel() })
    }

    @discardableResult
    func importBook(_ url: URL) async throws -> ReadingBook {
        try await importBook(url, id: UUID())
    }

    func openSample(_ sample: BookSample) async throws -> ReadingBook {
        if let existing = book(sample.bookID) { return existing }
        guard let url = Bundle.main.url(forResource: sample.rawValue, withExtension: BookFormat.cbz.rawValue) else {
            throw BookError.invalid("This sample is missing from the app.")
        }
        return try await importBook(url, id: sample.bookID)
    }

    private func importBook(_ url: URL, id: UUID) async throws -> ReadingBook {
        guard BookFormat.accepts(url) else {
            throw BookError.invalid("Choose an EPUB, PDF, TXT, CBZ, ZIP comic, or Still book backup.")
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let plainFormat = BookFormat.sourceFormat(for: url)
        let existing = books.filter { $0.format == plainFormat }
            .sorted { ($0.lastRead ?? .distantPast) > ($1.lastRead ?? .distantPast) }
            .map { (id: $0.id, original: source($0)) }
        let staging = root.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        defer { try? manager.removeItem(at: staging) }
        typealias SourceRead = (backup: ReadingBook?, existingID: UUID?)
        let loading = Task.detached(priority: .userInitiated) { () throws -> SourceRead in
            var accessError: NSError?
            var operation: Result<SourceRead, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &accessError) { readable in
                operation = Result {
                    guard let plainFormat else { return (try BookshelfBackup.read(readable, into: staging), nil) }
                    let copy = staging.appendingPathComponent("original.\(plainFormat.rawValue)")
                    try FileManager.default.copyItem(at: readable, to: copy)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                          ofItemAtPath: copy.path)
                    return (nil, nil)
                }
            }
            if let accessError { throw accessError }
            guard let operation else { throw BookError.invalid("Still could not read this file.") }
            let read = try operation.get()
            if let plainFormat {
                let staged = staging.appendingPathComponent("original.\(plainFormat.rawValue)")
                for candidate in existing {
                    try Task.checkCancellation()
                    if FileManager.default.contentsEqual(atPath: candidate.original.path, andPath: staged.path) {
                        return (nil, candidate.id)
                    }
                }
            }
            return read
        }
        let read = try await withTaskCancellationHandler(operation: { try await loading.value }, onCancel: { loading.cancel() })
        try Task.checkCancellation()
        if let id = read.existingID, let existing = book(id) { return existing }
        let backup = read.backup
        guard let format = plainFormat ?? backup?.format else { throw BookError.invalid("The book format is missing.") }
        let copy = staging.appendingPathComponent("original.\(format.rawValue)")

        var book = ReadingBook(id: id, format: format, title: url.deletingPathExtension().lastPathComponent, pageCount: 1)
        var cover: UIImage?
        switch format {
        case .pdf:
            guard let pdf = PDFDocument(url: copy), !pdf.isLocked, pdf.pageCount > 0 else {
                throw BookError.invalid("This PDF is empty, damaged, or password protected.")
            }
            book.pageCount = pdf.pageCount
            if let title = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String,
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { book.title = title }
            cover = pdf.page(at: 0)?.thumbnail(of: CGSize(width: 480, height: 672), for: .cropBox)
        case .txt:
            guard try !Self.text(at: copy).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BookError.invalid("This text file is empty.")
            }
        case .epub:
            let bridge = try await BookArchive.open(copy, format: .epub)
            let metadata = try await bridge.epubMetadata()
            book.title = metadata.title
            book.author = metadata.author
            book.pageCount = metadata.chapters.count
            book.rightToLeft = metadata.rightToLeft
            if let bytes = metadata.cover.flatMap({ Data(base64Encoded: $0) }) { cover = Self.thumbnail(bytes) }
        case .cbz:
            let bridge = try await BookArchive.open(copy, format: .cbz)
            let metadata = try await bridge.comicMetadata()
            guard metadata.count > 0 else { throw BookError.invalid("This comic has no pages.") }
            book.pageCount = metadata.count
            if !metadata.title.isEmpty { book.title = metadata.title }
            book.author = metadata.author
            book.rightToLeft = metadata.rightToLeft
            if metadata.manga == true { book.category = .manga }
            var landscapePages = Set(metadata.doublePageIndexes)
            for index in 0..<metadata.count {
                try Task.checkCancellation()
                let data = try await bridge.comicPage(index)
                guard let size = Self.imageSize(data) else { throw BookError.invalid("A comic page could not be opened.") }
                if size.width > size.height * 1.15 { landscapePages.insert(index) }
                try data.write(to: staging.appendingPathComponent("page-\(index)"), options: activeOptions)
                if index == 0 || index == metadata.frontCoverIndex, let thumbnail = Self.thumbnail(data) {
                    cover = thumbnail
                }
            }
            book.landscapePages = landscapePages.sorted()
        }
        if let jpeg = cover?.jpegData(compressionQuality: 0.88) {
            try jpeg.write(to: staging.appendingPathComponent("cover.jpg"), options: activeOptions)
        }
        if let backup {
            guard book.pageCount == backup.pageCount else { throw BookError.invalid("The backup’s page count does not match the original book.") }
            try validateRestoredAnnotations(in: staging, book: backup)
            // Restore as a copy. A book already on the shelf may contain newer
            // annotations, even when its original file is byte-identical.
            let originalID = backup.id
            let targetID = manager.fileExists(atPath: directory(originalID).path) ? id : originalID
            book = ReadingBook(id: targetID, format: book.format, title: backup.title, author: backup.author,
                pageCount: book.pageCount, position: backup.position, fraction: backup.fraction, bookmarks: backup.bookmarks,
                rightToLeft: backup.rightToLeft, twoPageSpread: backup.twoPageSpread, landscapePages: book.landscapePages,
                originalColor: backup.originalColor, tags: backup.tags, addedAt: backup.addedAt, category: backup.category, lastRead: backup.lastRead)
        }
        try Task.checkCancellation()
        if let existing = self.book(id) { return existing }
        if let plainFormat {
            // Another import may have finished while this one was decoding. Check
            // only those new entries before committing, on the shelf's actor.
            let checked = Set(existing.map(\.id))
            if let duplicate = books.first(where: { candidate in
                candidate.format == plainFormat && !checked.contains(candidate.id)
                    && manager.contentsEqual(atPath: source(candidate).path, andPath: copy.path)
            }) { return duplicate }
        }
        book.addedAt = book.addedAt ?? Date()
        try persist(book, in: staging)
        try manager.moveItem(at: staging, to: directory(book.id))
        books.append(book)
        return book
    }

    private func validateRestoredAnnotations(in staging: URL, book: ReadingBook) throws {
        let files = try manager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        for file in files {
            switch file.lastPathComponent {
            case "custom-cover.jpg":
                guard Self.imageSize(try Data(contentsOf: file, options: .mappedIfSafe)) != nil else {
                    throw BookError.invalid("The backup contains a damaged book cover.")
                }
            case "text-marks.json":
                let marks = try JSONDecoder().decode([ReadingTextMark].self, from: Data(contentsOf: file))
                guard marks.allSatisfy({ (0..<book.pageCount).contains($0.section) && $0.start >= 0
                    && $0.end > $0.start && [.highlight, .underline].contains($0.tool) }) else {
                    throw BookError.invalid("The backup contains an invalid reading highlight.")
                }
            default:
                if file.pathExtension == "pkdrawing" { _ = try PKDrawing(data: Data(contentsOf: file)) }
            }
        }
    }

    private func persist(_ book: ReadingBook, in directory: URL) throws {
        try JSONEncoder().encode(book).write(to: directory.appendingPathComponent("book.json"), options: activeOptions)
    }

    nonisolated static func text(at url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 10 * 1024 * 1024 else { throw BookError.invalid("Choose a text file under 10 MB.") }
        let data = try Data(contentsOf: url)
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]),
           let text = String(data: data, encoding: .utf16) { return text }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw BookError.invalid("This text file uses an unsupported encoding.")
        }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func imageSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 12000, height <= 12000,
              width * height <= 48_000_000 else { return nil }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: CGFloat(height), height: CGFloat(width))
            : CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    private static func thumbnail(_ data: Data) -> UIImage? {
        guard imageSize(data) != nil, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
