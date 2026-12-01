import OSLog
import Security
import SwiftUI

/// An optional lock for opening a notebook in Still on this device.
enum NotebookPIN {
    private static let log = Logger(subsystem: "com.personal.still.notebook", category: "NotebookPIN")
    enum Failure: LocalizedError {
        case invalid, incorrect, unavailable, wait
        var errorDescription: String? {
            switch self {
            case .invalid: return "Enter a matching PIN with 4 to 8 digits."
            case .incorrect: return "That PIN is incorrect."
            case .unavailable: return "Still could not read the notebook lock from Keychain."
            case .wait: return "Too many attempts. Try again in one minute."
            }
        }
    }

    private struct Entry: Codable {
        var pin: Data
        var failures = 0
        var retryAt: Date?
    }
    private static let service = "com.personal.still.notebook.pin"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    private static func read(_ id: UUID) throws -> Entry? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            log.error("Notebook PIN Keychain read failed with status \(status)")
            throw Failure.unavailable
        }
        guard let data = result as? Data,
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { throw Failure.unavailable }
        return entry
    }

    static func isLocked(_ id: UUID) -> Bool {
        do { return try read(id) != nil } catch { return true }
    }

    /// Read account identifiers in a single query when building the cover shelf.
    /// Returning nil makes callers withhold all previews if the keychain is unavailable.
    static func lockedNotebookIDs() -> Set<UUID>? {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        var ids = Set<UUID>()
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, let id = UUID(uuidString: account) else { return nil }
            ids.insert(id)
        }
        return ids
    }

    private static func write(_ entry: Entry, for id: UUID) throws {
        let data = try JSONEncoder().encode(entry)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(id)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
        } else if status != errSecSuccess { throw Failure.unavailable }
    }

    static func verify(_ pin: String, for id: UUID) throws {
        guard var entry = try read(id) else { return }
        if let retryAt = entry.retryAt {
            guard retryAt <= Date() else { throw Failure.wait }
            entry.failures = 0
            entry.retryAt = nil
        }
        let input = Data(pin.utf8)
        let exact = input.count == entry.pin.count
            && zip(input, entry.pin).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
        if !exact {
            entry.failures += 1
            if entry.failures >= 5 { entry.retryAt = Date().addingTimeInterval(60) }
            try write(entry, for: id)
            throw entry.retryAt == nil ? Failure.incorrect : Failure.wait
        }
        if entry.failures > 0 || entry.retryAt != nil {
            entry.failures = 0
            entry.retryAt = nil
            try write(entry, for: id)
        }
    }

    static func set(_ pin: String, confirmation: String, current: String, for id: UUID) throws {
        guard pin == confirmation, (4...8).contains(pin.utf8.count),
              pin.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Failure.invalid }
        try verify(current, for: id)
        try write(Entry(pin: Data(pin.utf8)), for: id)
    }

    static func remove(current: String, for id: UUID) throws {
        try verify(current, for: id)
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}

struct NotebookPINSettings: View {
    let notebookID: UUID
    let onChange: () -> Void
    @State private var current = ""
    @State private var pin = ""
    @State private var confirmation = ""
    @State private var message: String?

    var body: some View {
        let locked = NotebookPIN.isLocked(notebookID)
        Section {
            if locked { pinField("Current PIN", text: $current) }
            pinField("New PIN", text: $pin)
            pinField("Confirm PIN", text: $confirmation)
            Button(locked ? "Change PIN" : "Set PIN") {
                update { try NotebookPIN.set(pin, confirmation: confirmation, current: current, for: notebookID) }
            }.disabled(pin.isEmpty || confirmation.isEmpty || (locked && current.isEmpty))
            if locked {
                Button("Remove PIN", role: .destructive) {
                    update { try NotebookPIN.remove(current: current, for: notebookID) }
                }.disabled(current.isEmpty)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("Notebook lock")
        } footer: {
            Text("The PIN locks this notebook in Still on this device. Library backups contain the notebook’s data.")
        }
    }

    private func pinField(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text).keyboardType(.numberPad).textContentType(nil)
    }

    private func update(_ change: () throws -> Void) {
        do {
            try change()
            current = ""; pin = ""; confirmation = ""; message = nil
            onChange()
        } catch { message = error.localizedDescription }
    }
}

struct NotebookPINPrompt: View {
    let title: String
    let notebookID: UUID
    var cancel: (() -> Void)? = nil
    let unlock: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Notebook PIN", text: $pin).keyboardType(.numberPad)
                    Button("Unlock") {
                        do { try NotebookPIN.verify(pin, for: notebookID); pin = ""; unlock() }
                        catch { pin = ""; message = error.localizedDescription }
                    }.disabled(pin.isEmpty)
                    if let message { Text(message).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { if let cancel { cancel() } else { dismiss() } }
                }
            }
        }
    }
}
