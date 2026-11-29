import Foundation

struct RecoveryArchiveHeader<Document: Decodable>: Decodable {
    let document: Document

    static func read(at url: URL) -> Document? {
        guard url.pathExtension.lowercased() == "stillremarkable",
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data).document
    }
}

/// Finds potential supplements only. The importer checks their contents and
/// the upgrade stage verifies that they belong to the notebook before applying.
actor RecoveryArchiveIndex {
    private struct Entry {
        let modified: Date
        let size: Int
        let documentID: String
    }

    private let readID: @Sendable (URL) -> String?
    private var entries: [URL: Entry] = [:]

    init(readID: @escaping @Sendable (URL) -> String?) {
        self.readID = readID
    }

    func packages(in directory: URL, for source: URL) throws -> [URL] {
        try Task.checkCancellation()
        let sourceID = readID(source)
        try Task.checkCancellation()
        guard let sourceID else { return [] }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var present = Set<URL>()
        var matches: [URL] = []
        for file in files {
            try Task.checkCancellation()
            guard file.pathExtension.lowercased() == "stillremarkable",
                  let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true, info.isSymbolicLink != true,
                  let modified = info.contentModificationDate, let size = info.fileSize,
                  size > 0, size <= 100 * 1024 * 1024 else { continue }
            present.insert(file)
            if entries[file]?.modified != modified || entries[file]?.size != size {
                // Retain checked headers even if the caller closes its notebook
                // during the scan. Subsequent opens can reuse that work.
                entries[file] = readID(file).map { Entry(modified: modified, size: size, documentID: $0) }
            }
            if entries[file]?.documentID == sourceID { matches.append(file) }
        }
        try Task.checkCancellation()
        entries = entries.filter { present.contains($0.key) }
        return matches.sorted { $0.path < $1.path } + [source]
    }
}
