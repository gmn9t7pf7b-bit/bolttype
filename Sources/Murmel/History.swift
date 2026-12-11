import CryptoKit
import Foundation

/// One entry in the history: a dictation, an answer to a question, an imported file or a failed recording
/// that can be transcribed again.
struct HistoryItem: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case done, failed }
    enum Source: String, Codable { case dictation, question, file }

    var id = UUID()
    var date = Date()
    var text: String
    /// Word-for-word text when a mode changed it (for „Wortgenau statt …“).
    var raw: String?
    var modeID: String?
    var status: Status = .done
    var error: String?
    var hasAudio = false
    var attempts = 0
    var source: Source = .dictation
}

/// Encrypted files in one folder under Application Support (AES-GCM, one key in the keychain, ThisDeviceOnly).
final class Vault {
    let dir: URL
    private let key: SymmetricKey?

    init(folder: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Murmel/\(folder)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        key = Self.loadKey()
    }

    private static func loadKey() -> SymmetricKey? {
        let account = "history.key"
        if let b64 = Keychain.get(account), let data = Data(base64Encoded: b64), data.count == 32 {
            return SymmetricKey(data: data)
        }
        let k = SymmetricKey(size: .bits256)
        let raw = k.withUnsafeBytes { Data($0) }
        guard Keychain.set(raw.base64EncodedString(), account: account) else { return nil }
        return k
    }

    func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    func write(_ data: Data, _ name: String) {
        guard let key, let box = try? AES.GCM.seal(data, using: key), let enc = box.combined else { return }
        let u = url(name)
        try? enc.write(to: u, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    func read(_ name: String) -> Data? {
        guard let key, let enc = try? Data(contentsOf: url(name)),
              let box = try? AES.GCM.SealedBox(combined: enc) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: url(name)) }

    func names(ext: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".\(ext)") }
    }

    func removeAll() {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] { remove(n) }
    }
}

/// Encrypted history on disk. One file per entry plus an optional audio file. Expired entries are deleted by `purge`.
@MainActor
final class HistoryStore {
    private let vault = Vault(folder: "History")
    private(set) var items: [HistoryItem] = []

    init() { load() }

    private func load() {
        var list: [HistoryItem] = []
        for n in vault.names(ext: "entry") {
            guard let data = vault.read(n), let item = try? JSONDecoder().decode(HistoryItem.self, from: data) else {
                vault.remove(n) // unreadable (e.g. key lost) – useless anyway
                continue
            }
            list.append(item)
        }
        items = list.sorted { $0.date > $1.date }
    }

    func save(_ item: HistoryItem, audio: Data? = nil) {
        var item = item
        if let audio {
            vault.write(audio, "\(item.id.uuidString).audio")
            item.hasAudio = true
        }
        if let data = try? JSONEncoder().encode(item) { vault.write(data, "\(item.id.uuidString).entry") }
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item } else { items.insert(item, at: 0) }
    }

    func audio(_ id: UUID) -> Data? { vault.read("\(id.uuidString).audio") }

    func dropAudio(_ id: UUID) {
        vault.remove("\(id.uuidString).audio")
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].hasAudio = false
            save(items[i])
        }
    }

    func delete(_ id: UUID) {
        vault.remove("\(id.uuidString).entry")
        vault.remove("\(id.uuidString).audio")
        items.removeAll { $0.id == id }
    }

    func clear() {
        vault.removeAll()
        items.removeAll()
    }

    func purge(olderThan seconds: TimeInterval?) {
        guard let seconds else { return }
        let limit = Date().addingTimeInterval(-seconds)
        for i in items where i.date < limit { delete(i.id) }
    }
}
