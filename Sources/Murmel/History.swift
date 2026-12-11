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

/// Encrypted history on disk (AES-GCM, key only in the keychain, ThisDeviceOnly).
/// One file per entry plus an optional audio file. Expired entries are deleted by `purge`.
@MainActor
final class HistoryStore {
    private let dir: URL
    private let key: SymmetricKey?
    private(set) var items: [HistoryItem] = []

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Murmel/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        key = Self.loadKey()
        load()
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

    private func url(_ id: UUID, _ ext: String) -> URL { dir.appendingPathComponent("\(id.uuidString).\(ext)") }

    private func seal(_ data: Data) -> Data? {
        guard let key, let box = try? AES.GCM.seal(data, using: key) else { return nil }
        return box.combined
    }

    private func open(_ data: Data) -> Data? {
        guard let key, let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    private func write(_ data: Data, to u: URL) {
        guard let enc = seal(data) else { return }
        try? enc.write(to: u, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var list: [HistoryItem] = []
        for f in files where f.pathExtension == "entry" {
            guard let enc = try? Data(contentsOf: f), let data = open(enc),
                  let item = try? JSONDecoder().decode(HistoryItem.self, from: data) else {
                try? FileManager.default.removeItem(at: f) // unreadable (e.g. key lost) – useless anyway
                continue
            }
            list.append(item)
        }
        items = list.sorted { $0.date > $1.date }
    }

    func save(_ item: HistoryItem, audio: Data? = nil) {
        var item = item
        if let audio {
            write(audio, to: url(item.id, "audio"))
            item.hasAudio = true
        }
        if let data = try? JSONEncoder().encode(item) { write(data, to: url(item.id, "entry")) }
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item } else { items.insert(item, at: 0) }
    }

    func audio(_ id: UUID) -> Data? {
        guard let enc = try? Data(contentsOf: url(id, "audio")) else { return nil }
        return open(enc)
    }

    func dropAudio(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(id, "audio"))
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].hasAudio = false
            save(items[i])
        }
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(id, "entry"))
        try? FileManager.default.removeItem(at: url(id, "audio"))
        items.removeAll { $0.id == id }
    }

    func clear() {
        for i in items { delete(i.id) }
        // Also remove leftovers that no longer decrypt.
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        items.removeAll()
    }

    func purge(olderThan seconds: TimeInterval?) {
        guard let seconds else { return }
        let limit = Date().addingTimeInterval(-seconds)
        for i in items where i.date < limit { delete(i.id) }
    }
}
