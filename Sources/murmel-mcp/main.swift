import Foundation

// stdio ⇄ HTTP bridge that Claude Code starts. Forwards each JSON-RPC line to the Murmel app on 127.0.0.1.

struct Config: Decodable { let port: Int; let token: String }

let configURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Murmel/mcp.json")

let outLock = NSLock()
func emit(_ data: Data) {
    outLock.lock()
    defer { outLock.unlock() }
    var line = data
    while line.last == 0x0A || line.last == 0x0D { line.removeLast() }
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

func emitError(id: Any, _ message: String) {
    let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": message]]
    if let d = try? JSONSerialization.data(withJSONObject: obj) { emit(d) }
}

let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 3600
    c.timeoutIntervalForResource = 3600
    c.connectionProxyDictionary = [:]
    return URLSession(configuration: c)
}()

func loadConfig() -> Config? {
    guard let d = try? Data(contentsOf: configURL) else { return nil }
    return try? JSONDecoder().decode(Config.self, from: d)
}

func launchApp() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-g", "-b", "com.jojuworld.murmel"]
    try? p.run()
    p.waitUntilExit()
}

func post(_ body: Data, config: Config) async throws -> (Data, Int) {
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(config.port)/mcp")!)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
    req.httpBody = body
    let (data, resp) = try await session.data(for: req)
    return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
}

func forward(_ line: String) async {
    let body = Data(line.utf8)
    let id = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["id"]
    var launched = false
    for attempt in 0..<20 {
        guard let config = loadConfig() else {
            if !launched { launchApp(); launched = true }
            try? await Task.sleep(nanoseconds: 500_000_000)
            continue
        }
        do {
            let (data, status) = try await post(body, config: config)
            if status == 200, !data.isEmpty { emit(data) }
            else if status != 202, let id { emitError(id: id, "BoltType antwortete mit HTTP \(status)") }
            return
        } catch {
            if !launched { launchApp(); launched = true }
            if attempt < 19 { try? await Task.sleep(nanoseconds: 500_000_000) }
        }
    }
    if let id { emitError(id: id, "BoltType läuft nicht – bitte die BoltType-App starten.") }
}

let group = DispatchGroup()
while let line = readLine(strippingNewline: true) {
    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    group.enter()
    Task {
        await forward(line)
        group.leave()
    }
}
group.wait()
