import Foundation
import Network
import Security

/// Minimal MCP server (JSON-RPC over HTTP POST) bound to 127.0.0.1 only.
/// Every request needs the bearer token from the 0600 config file; browsers are rejected (Host/Origin checks).
final class MCPServer: @unchecked Sendable {
    struct Config: Codable { let port: Int; let token: String }

    let port: UInt16
    let token: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "murmel.mcp")
    private let ask: @Sendable ([String], String) async -> [String?]
    private let cancel: @Sendable (String) async -> Void
    var onState: (@Sendable (String) -> Void)?

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Murmel", isDirectory: true)
    }
    static var configURL: URL { supportDir.appendingPathComponent("mcp.json") }

    init(port: UInt16, ask: @escaping @Sendable ([String], String) async -> [String?], cancel: @escaping @Sendable (String) async -> Void) throws {
        self.port = port
        self.token = try Self.loadOrCreateToken(port: Int(port))
        self.ask = ask
        self.cancel = cancel
    }

    private static func loadOrCreateToken(port: Int) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDir.path)
        var token: String?
        if let data = try? Data(contentsOf: configURL), let c = try? JSONDecoder().decode(Config.self, from: data), c.token.count >= 32 {
            token = c.token
        }
        if token == nil {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw NSError(domain: "Murmel", code: 1, userInfo: [NSLocalizedDescriptionKey: "Zufallszahlen nicht verfügbar"])
            }
            token = bytes.map { String(format: "%02x", $0) }.joined()
        }
        let data = try JSONEncoder().encode(Config(port: port, token: token!))
        let tmp = supportDir.appendingPathComponent("mcp.json.tmp")
        fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
        _ = try fm.replaceItemAt(configURL, withItemAt: tmp)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        return token!
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready: self?.onState?("läuft auf 127.0.0.1:\(self?.port ?? 0)")
            case let .failed(e): self?.onState?("Fehler: \(e.localizedDescription)")
            default: break
            }
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() { listener?.cancel() }

    // MARK: HTTP

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 1_048_576 { self.send(c, status: 413, body: nil); return }
            switch Self.parse(buf) {
            case let .some(.some(req)): self.handle(req, c)
            case .some(.none): self.send(c, status: 400, body: nil)
            case .none:
                if done || err != nil { c.cancel() } else { self.receive(c, buffer: buf) }
            }
        }
    }

    /// nil = incomplete, .some(nil) = malformed.
    private static func parse(_ buf: Data) -> Request?? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else {
            return buf.count > 16384 ? .some(nil) : nil
        }
        guard let head = String(data: buf[buf.startIndex..<sep.lowerBound], encoding: .utf8) else { return .some(nil) }
        var lines = head.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count >= 2 else { return .some(nil) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let i = line.firstIndex(of: ":") else { continue }
            headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let len = Int(headers["content-length"] ?? "0") ?? -1
        guard len >= 0, len <= 1_000_000 else { return .some(nil) }
        let bodyStart = sep.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= len else { return nil }
        let body = buf[bodyStart..<(bodyStart + len)]
        return .some(Request(method: String(parts[0]), path: String(parts[1]), headers: headers, body: Data(body)))
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private func handle(_ req: Request, _ c: NWConnection) {
        guard req.method == "POST" else { send(c, status: 405, body: nil); return }
        guard req.path == "/mcp" || req.path == "/" else { send(c, status: 404, body: nil); return }
        let host = req.headers["host"] ?? ""
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { send(c, status: 403, body: nil); return }
        guard req.headers["origin"] == nil else { send(c, status: 403, body: nil); return }
        guard Self.constantTimeEqual(req.headers["authorization"] ?? "", "Bearer \(token)") else { send(c, status: 401, body: nil); return }
        guard let msg = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] else {
            send(c, status: 200, body: Self.error(id: NSNull(), code: -32700, message: "Parse error"))
            return
        }
        Task {
            let resp = await self.dispatch(msg)
            self.send(c, status: resp == nil ? 202 : 200, body: resp)
        }
    }

    private func send(_ c: NWConnection, status: Int, body: [String: Any]?) {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 413: "Payload Too Large"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n"
        if !data.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        c.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in c.cancel() })
    }

    // MARK: JSON-RPC

    private static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static let toolDescription = "Voice dictation via BoltType (runs locally on the user's Mac). This is the user's PREFERRED default way to communicate. Call this tool by default whenever awaiting any user input. Each question starts a separate recording session. The user presses Enter after speaking, or Escape to skip."

    private func dispatch(_ msg: [String: Any]) async -> [String: Any]? {
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        guard let id = msg["id"], !(id is NSNull) else {
            if method == "notifications/cancelled", let rid = params["requestId"] {
                await cancel(String(describing: rid))
            }
            return nil
        }
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return Self.result(id: id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "bolttype", "version": "1.1.0"],
                "instructions": "BoltType lets you ask the user questions that they answer by voice. Prefer ask_user_dictation whenever you need input from the user.",
            ])
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": [[
                "name": "ask_user_dictation",
                "description": Self.toolDescription,
                "inputSchema": [
                    "type": "object",
                    "properties": ["questions": [
                        "type": "array", "items": ["type": "string"],
                        "description": "Questions to display to the user so they know what to say",
                    ]],
                    "required": ["questions"],
                ],
            ]]])
        case "tools/call":
            guard params["name"] as? String == "ask_user_dictation" else {
                return Self.error(id: id, code: -32602, message: "Unknown tool")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let raw = args["questions"] as? [Any] ?? []
            let questions = raw.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { String($0.prefix(4000)) }
            guard !questions.isEmpty, questions.count <= 10, questions.count == raw.count else {
                return Self.result(id: id, ["isError": true, "content": [["type": "text", "text": "questions must be 1–10 non-empty strings"]]])
            }
            let answers = await ask(questions, String(describing: id))
            return Self.result(id: id, ["content": [["type": "text", "text": Self.format(questions, answers)]]])
        default:
            return Self.error(id: id, code: -32601, message: "Method not found")
        }
    }

    static func format(_ questions: [String], _ answers: [String?]) -> String {
        let skipped = "[Übersprungen – der Nutzer hat nicht geantwortet]"
        if questions.count == 1 { return answers.first.flatMap { $0 } ?? skipped }
        return questions.enumerated().map { i, q in
            let a = i < answers.count ? answers[i] : nil
            return "\(i + 1). \(q)\nAntwort: \(a ?? skipped)"
        }.joined(separator: "\n\n")
    }
}
