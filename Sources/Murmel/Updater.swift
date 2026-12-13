import AppKit
import CryptoKit
import Foundation
import Security

/// Updates from the project's GitHub releases: checks once a day (if enabled), downloads the macOS DMG,
/// checks the SHA-256 GitHub publishes for the asset and the app's identity, swaps the app and relaunches.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, upToDate, available(String), downloading, installing, failed(String)
    }

    @Published private(set) var state: State = .idle
    private var asset: (url: URL, digest: String?)?
    private var timer: Timer?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start(settings: AppSettings) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { if settings.checkUpdates { Task { await Updater.shared.check(manual: false) } } }
        }
        if settings.checkUpdates {
            let last = UserDefaults.standard.double(forKey: "lastUpdateCheck")
            if Date().timeIntervalSince1970 - last > 20 * 3600 { Task { await check(manual: false) } }
        }
    }

    /// Compares dotted versions numerically („1.10.0“ > „1.9.2“).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    func check(manual: Bool) async {
        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        guard let url = URL(string: "https://api.github.com/repos/\(Brand.updateRepo)/releases/latest") else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else {
                state = manual ? .failed(code == 404 ? "Noch keine Veröffentlichung gefunden." : "Update-Server nicht erreichbar (\(code)).") : .idle
                return
            }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let assets = json["assets"] as? [[String: Any]] ?? []
            let dmg = assets.first { ($0["name"] as? String)?.hasSuffix("-macOS.dmg") == true }
            guard Self.isNewer(version, than: Self.currentVersion),
                  let s = dmg?["browser_download_url"] as? String, let u = URL(string: s), u.scheme == "https",
                  u.host == "github.com" || u.host?.hasSuffix(".githubusercontent.com") == true else {
                state = .upToDate
                return
            }
            asset = (u, (dmg?["digest"] as? String).map { $0.replacingOccurrences(of: "sha256:", with: "") })
            state = .available(version)
        } catch {
            state = manual ? .failed(error.localizedDescription) : .idle
        }
    }

    func install() async {
        guard let asset else { return }
        state = .downloading
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: asset.url)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.download }
            let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
            // GitHub publishes a SHA-256 per asset; a release without it is not installed automatically.
            guard let digest = asset.digest,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest.lowercased() else {
                throw UpdateError.digest
            }
            state = .installing
            let newApp = try await Task.detached { try Self.extractApp(from: tmp) }.value
            try Self.verify(newApp)
            let current = Bundle.main.bundleURL
            defer { try? FileManager.default.removeItem(at: newApp.deletingLastPathComponent()) }
            _ = try FileManager.default.replaceItemAt(current, withItemAt: newApp)
            Self.relaunch(current)
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    enum UpdateError: LocalizedError {
        case download, digest, mount, noApp, identity
        var errorDescription: String? {
            switch self {
            case .download: return "Download fehlgeschlagen."
            case .digest: return "Prüfsumme stimmt nicht – Update abgebrochen."
            case .mount: return "Update-Paket konnte nicht geöffnet werden."
            case .noApp: return "Im Update-Paket fehlt die App."
            case .identity: return "Das Update ist nicht von \(Brand.name) – abgebrochen."
            }
        }
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Mounts the DMG read-only, copies the .app next to a temp folder, unmounts.
    nonisolated private static func extractApp(from dmg: URL) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("bolttype-update-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let dmgCopy = work.appendingPathComponent("update.dmg")
        try fm.copyItem(at: dmg, to: dmgCopy)
        guard try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmgCopy.path]) == 0 else {
            throw UpdateError.mount
        }
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        guard let name = try fm.contentsOfDirectory(atPath: mount.path).first(where: { $0.hasSuffix(".app") }) else {
            throw UpdateError.noApp
        }
        let out = work.appendingPathComponent(name)
        guard try run("/usr/bin/ditto", [mount.appendingPathComponent(name).path, out.path]) == 0 else { throw UpdateError.noApp }
        return out
    }

    /// The new app must carry a valid signature with our bundle identifier.
    private static func verify(_ app: URL) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess else {
            throw UpdateError.identity
        }
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let id = (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
        guard id == Bundle.main.bundleIdentifier else { throw UpdateError.identity }
        // Once BoltType is signed with a Developer ID, an update must come from the same team.
        if let team = teamID(Bundle.main.bundleURL) {
            guard (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String == team else { throw UpdateError.identity }
        }
    }

    private static func teamID(_ app: URL) -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}
