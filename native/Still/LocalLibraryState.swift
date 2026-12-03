import Foundation

struct SyncCheckpoint: Codable, Equatable {
    var spaceID: UUID
    var snapshotID: String
}

/// One atomic local save contains both the library and its applied sync revision.
/// Portable backups still contain Library only, so restoring one never reconnects
/// a device to another installation's sync session.
struct LocalLibraryState: Codable {
    enum ReadError: LocalizedError {
        case unsupported
        var errorDescription: String? { "This library uses a newer or unsupported Still format. Its saved data has been preserved." }
    }
    var format = "still.local-library"
    var version = 1
    var library: Library
    var checkpoint: SyncCheckpoint? = nil

    // Inspect the envelope and decode its contents using the same JSON parse.
    private struct DiskRecord: Decodable {
        let state: LocalLibraryState

        private enum Keys: String, CodingKey { case format, version }

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Keys.self)
            if let format = try keys.decodeIfPresent(String.self, forKey: .format) {
                guard format == "still.local-library", try keys.decode(Int.self, forKey: .version) == 1 else {
                    throw ReadError.unsupported
                }
                state = try LocalLibraryState(from: decoder)
                if let checkpoint = state.checkpoint, !SyncSnapshot.isDigest(checkpoint.snapshotID) {
                    throw NotebookStore.StoreError.invalidBackup
                }
            } else {
                state = LocalLibraryState(library: try Library(from: decoder))
            }
        }
    }

    static func decode(_ data: Data) throws -> LocalLibraryState {
        var state = try JSONDecoder().decode(DiskRecord.self, from: data).state
        guard (1...Library.currentVersion).contains(state.library.version) else { throw ReadError.unsupported }
        try state.library.prepareFolders()
        return state
    }
}
