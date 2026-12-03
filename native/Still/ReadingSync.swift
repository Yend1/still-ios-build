import CryptoKit
import SwiftUI

struct ReadingSyncAnchor: Codable {
    let offset: Int
    let length: Int
    let signature: String
}

struct ReadingSyncBookmark: Codable {
    let offset: Int
    let length: Int
    let signature: String
    let changedAt: Int64

    init(anchor: ReadingSyncAnchor, changedAt: Int64) {
        offset = anchor.offset
        length = anchor.length
        signature = anchor.signature
        self.changedAt = changedAt
    }

    var arguments: [String: Any] { ["offset": offset, "length": length, "signature": signature] }
}

struct ReadingSyncMove: Codable, Equatable {
    let position: ReadingPosition
    let changedAt: Int64
}

struct ReadingSyncState: Codable {
    var lastSync: Int64 = 0
    var pending: ReadingSyncMove?

    static let keyPrefix = "books.reading-sync.state."

    static func load(book: UUID, pairedCode: String) -> Self {
        let key = keyPrefix + book.uuidString
        guard !pairedCode.isEmpty, let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save(book: UUID) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.keyPrefix + book.uuidString)
        }
    }

    static func clearAll() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

enum ReadingSyncService {
    static let pairingKey = "books.reading-sync.pairing"
    static let addressKey = "books.reading-sync.address"

    struct Pairing: Equatable {
        let base: URL
        let code: String
    }

    struct Envelope<Value: Decodable>: Decodable {
        let value: Value?
    }

    private struct Response: Decodable {
        let bookmark: ReadingSyncBookmark
    }

    private struct Health: Decodable {
        let version: Int
    }

    enum ConnectionError: LocalizedError {
        case rejected, unavailable
        var errorDescription: String? {
            switch self {
            case .rejected: return "The pairing code was rejected."
            case .unavailable: return "Check Tailscale and the bookmark service on your PC."
            }
        }
    }

    static var code: String { UserDefaults.standard.string(forKey: pairingKey) ?? "" }

    static var pairing: Pairing? {
        pair(address: UserDefaults.standard.string(forKey: addressKey) ?? "", code: code)
    }

    static func pair(address: String, code: String) -> Pairing? {
        guard isPairingCode(code),
              var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.path
        parts.path = path.hasSuffix("/") ? path + "v1/" : path + "/v1/"
        guard let base = parts.url else { return nil }
        return Pairing(base: base, code: code)
    }

    static func isPairingCode(_ code: String) -> Bool {
        code.range(of: "^[A-Za-z0-9_-]{32}$", options: .regularExpression) != nil
    }

    static func fingerprint(_ url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                hash.update(data: bytes)
            }
            return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    static func check(_ pairing: Pairing) async throws {
        let data = try await request(path: "health", pairing: pairing, bookmark: nil)
        guard (try? JSONDecoder().decode(Health.self, from: data))?.version == 1 else {
            throw ConnectionError.unavailable
        }
    }

    static func exchange(id: String, pairing: Pairing, bookmark: ReadingSyncBookmark) async throws -> ReadingSyncBookmark {
        let data = try await request(path: "books/" + id, pairing: pairing, bookmark: bookmark)
        return try JSONDecoder().decode(Response.self, from: data).bookmark
    }

    private static func request(path: String, pairing: Pairing, bookmark: ReadingSyncBookmark?) async throws -> Data {
        guard let url = URL(string: path, relativeTo: pairing.base)?.absoluteURL else { throw ConnectionError.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 2.5)
        request.setValue("Bearer " + pairing.code, forHTTPHeaderField: "Authorization")
        if let bookmark {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(bookmark)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401: throw ConnectionError.rejected
        default: throw ConnectionError.unavailable
        }
    }
}

struct ReadingSyncSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReadingSyncService.pairingKey) private var code = ""
    @AppStorage(ReadingSyncService.addressKey) private var savedAddress = ""
    @State private var entered = ""
    @State private var address = ""
    @State private var status = ""
    @State private var connecting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if code.isEmpty {
                        TextField("Bookmark service URL", text: $address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Pairing code", text: $entered)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Connect") { connect() }
                            .disabled(connecting || candidate == nil)
                    } else {
                        Label("Connected", systemImage: "checkmark.circle")
                        Button("Disconnect", role: .destructive) {
                            code = ""
                            savedAddress = ""
                            status = ""
                            ReadingSyncState.clearAll()
                        }
                    }
                    if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                } footer: {
                    Text("Use the same DRM-free EPUB in Still and PageLock. Your bookmark service stores the book fingerprint and reading position.")
                }
            }
            .navigationTitle("PageLock sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var candidate: ReadingSyncService.Pairing? {
        ReadingSyncService.pair(address: address, code: entered.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func connect() {
        guard let candidate else { return }
        let chosenAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        connecting = true
        status = "Connecting…"
        Task {
            defer { connecting = false }
            do {
                try await ReadingSyncService.check(candidate)
                savedAddress = chosenAddress
                code = candidate.code
                address = ""
                entered = ""
                status = ""
            } catch {
                status = (error as? ReadingSyncService.ConnectionError)?.localizedDescription
                    ?? "Check Tailscale and the bookmark service on your PC."
            }
        }
    }
}
