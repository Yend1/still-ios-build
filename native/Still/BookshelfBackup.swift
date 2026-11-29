import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A portable snapshot of one original book and its reader data. The book and
/// annotations stream as separate files so large comics never need base64 copies.
enum BookshelfBackup {
    static let fileExtension = "stillbook"
    static let fileType = UTType(exportedAs: "com.personal.still.book-backup", conformingTo: .data)
    private static let magic = Data("STILLBOOK1\n".utf8)
    private static let maximumHeaderBytes = 8 * 1024 * 1024
    private static let chunkBytes = 1024 * 1024
    private static let digestBytes = 32

    private struct Entry: Codable {
        let name: String
        let byteCount: Int
    }

    private struct Header: Codable {
        let book: ReadingBook
        let files: [Entry]
    }

    private static var damagedBackup: BookError { .invalid("This book backup is damaged or uses an unsupported format.") }

    private static func accepts(_ name: String, for book: ReadingBook) -> Bool {
        if name == "original.\(book.format.rawValue)" || name == "custom-cover.jpg" { return true }
        if book.format == .epub || book.format == .txt { return name == "text-marks.json" }
        guard name.hasPrefix("marks-"), name.hasSuffix(".pkdrawing"),
              let page = Int(name.dropFirst(6).dropLast(10)),
              (0..<book.pageCount).contains(page), name == "marks-\(page).pkdrawing" else { return false }
        return true
    }

    private static func validate(_ header: Header) throws {
        let book = header.book
        let names = Set(header.files.map(\.name))
        guard book.pageCount > 0, (0..<book.pageCount).contains(book.position.section), book.position.offset >= 0,
              (0...1).contains(book.fraction), Set(book.bookmarks.map(\.id)).count == book.bookmarks.count,
              book.bookmarks.allSatisfy({ (0..<book.pageCount).contains($0.position.section)
                  && $0.position.offset >= 0 && (0...1).contains($0.fraction) }),
              names.count == header.files.count, names.contains("original.\(book.format.rawValue)"),
              header.files.allSatisfy({ $0.byteCount > 0 && accepts($0.name, for: book) }) else { throw damagedBackup }
    }

    static func write(_ book: ReadingBook, from directory: URL, to destination: URL) throws {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            .filter { accepts($0.lastPathComponent, for: book) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let entries = try files.map { file -> Entry in
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true, let count = values.fileSize else {
                throw damagedBackup
            }
            return Entry(name: file.lastPathComponent, byteCount: count)
        }
        let header = Header(book: book, files: entries)
        try validate(header)
        let encoded = try JSONEncoder().encode(header)
        guard encoded.count <= maximumHeaderBytes else { throw damagedBackup }

        let output = try createFile(destination)
        var finished = false
        defer {
            try? output.close()
            if !finished { try? manager.removeItem(at: destination) }
        }
        try output.write(contentsOf: magic)
        var length = UInt32(encoded.count).bigEndian
        try output.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
        try output.write(contentsOf: encoded)
        try output.write(contentsOf: Data(SHA256.hash(data: encoded)))
        for (file, entry) in zip(files, entries) {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            let digest = try stream(entry.byteCount, from: input, to: output)
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw damagedBackup }
            try output.write(contentsOf: digest)
        }
        try output.synchronize()
        finished = true
    }

    /// The caller owns the isolated destination and publishes it only after
    /// validating the restored source using its ordinary book importer.
    static func read(_ archive: URL, into directory: URL) throws -> ReadingBook {
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        let lengthOnDisk = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard try readExactly(magic.count, from: input) == magic else { throw damagedBackup }
        let length = try readExactly(4, from: input).withUnsafeBytes {
            Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)))
        }
        guard (1...maximumHeaderBytes).contains(length) else { throw damagedBackup }
        let encoded = try readExactly(length, from: input)
        guard try readExactly(digestBytes, from: input) == Data(SHA256.hash(data: encoded)) else { throw damagedBackup }
        let header = try JSONDecoder().decode(Header.self, from: encoded)
        try validate(header)
        let dataOffset = try input.offset()
        guard dataOffset <= lengthOnDisk else { throw damagedBackup }
        var remaining = lengthOnDisk - dataOffset
        for entry in header.files {
            let needed = UInt64(entry.byteCount) + UInt64(digestBytes)
            guard needed <= remaining else { throw damagedBackup }
            remaining -= needed
        }
        guard remaining == 0 else { throw damagedBackup }
        for entry in header.files {
            let output = try createFile(directory.appendingPathComponent(entry.name))
            defer { try? output.close() }
            let digest = try stream(entry.byteCount, from: input, to: output)
            guard try readExactly(digestBytes, from: input) == digest else { throw damagedBackup }
            try output.synchronize()
        }
        guard try input.read(upToCount: 1)?.isEmpty != false else { throw damagedBackup }
        return header.book
    }

    private static func createFile(_ url: URL) throws -> FileHandle {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: url.path), manager.createFile(atPath: url.path, contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw BookError.invalid("Still couldn’t create the book backup file.")
        }
        do { return try FileHandle(forWritingTo: url) }
        catch { try? manager.removeItem(at: url); throw error }
    }

    private static func readExactly(_ count: Int, from input: FileHandle) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let bytes = try input.read(upToCount: count - data.count), !bytes.isEmpty else { throw damagedBackup }
            data.append(bytes)
        }
        return data
    }

    private static func stream(_ count: Int, from input: FileHandle, to output: FileHandle) throws -> Data {
        var hasher = SHA256()
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: min(remaining, chunkBytes)), !chunk.isEmpty else { throw damagedBackup }
            try output.write(contentsOf: chunk)
            hasher.update(data: chunk)
            remaining -= chunk.count
        }
        return Data(hasher.finalize())
    }
}
