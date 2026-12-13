using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BoltType.Core;

/// <summary>Port + bearer token, shared with the stdio bridge through a per-user file.</summary>
public sealed record McpConfig(int Port, string Token)
{
    /// <summary>Hand-rolled JSON (no reflection) so the bridge can be compiled ahead-of-time.</summary>
    public static McpConfig? Read(string path)
    {
        try
        {
            var n = JsonNode.Parse(File.ReadAllText(path));
            var port = n?["port"]?.GetValue<int>() ?? 0;
            var token = n?["token"]?.GetValue<string>() ?? "";
            return port is > 0 and < 65536 && token.Length >= 32 ? new McpConfig(port, token) : null;
        }
        catch (Exception) { return null; }
    }

    /// <summary>Keeps an existing token (≥ 32 chars), otherwise 32 random bytes.</summary>
    public static McpConfig LoadOrCreate(string path, int port)
    {
        var existing = Read(path);
        var token = existing?.Token ?? Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();
        var c = new McpConfig(port, token);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, new JsonObject { ["port"] = port, ["token"] = token }.ToJsonString());
        if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(tmp, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        File.Move(tmp, path, overwrite: true);
        return c;
    }
}

/// <summary>
/// Minimal MCP server (JSON-RPC over HTTP POST) bound to 127.0.0.1 only – port of the Mac MCPServer.
/// Every request needs the bearer token; browsers are rejected (Host + Origin checks against DNS rebinding / CSRF).
/// Plain TcpListener on purpose: http.sys/HttpListener would need URL ACLs and parse Host differently.
/// </summary>
public sealed class McpServer : IDisposable
{
    public delegate Task<string?[]> AskHandler(string[] questions, string? key, CancellationToken ct);

    public int Port { get; }
    readonly string _token;
    readonly AskHandler _ask;
    readonly Func<string, Task> _cancel;
    TcpListener? _listener;
    readonly CancellationTokenSource _cts = new();
    public event Action<string>? State;

    public const int MaxBody = 1_000_000;
    const int MaxHeader = 16 * 1024;
    const int MaxConnections = 16;
    int _open;

    public McpServer(int port, string token, AskHandler ask, Func<string, Task> cancel)
    {
        Port = port; _token = token; _ask = ask; _cancel = cancel;
    }

    public void Start()
    {
        _listener = new TcpListener(IPAddress.Loopback, Port);
        _listener.Server.ExclusiveAddressUse = true; // no port hijacking by another local process
        _listener.Start();
        State?.Invoke($"läuft auf 127.0.0.1:{Port}");
        _ = AcceptLoop();
    }

    public void Dispose()
    {
        _cts.Cancel();
        _listener?.Stop();
    }

    async Task AcceptLoop()
    {
        while (!_cts.IsCancellationRequested)
        {
            TcpClient c;
            try { c = await _listener!.AcceptTcpClientAsync(_cts.Token); }
            catch (Exception) { if (_cts.IsCancellationRequested) return; continue; }
            if (Interlocked.Increment(ref _open) > MaxConnections) { Interlocked.Decrement(ref _open); c.Dispose(); continue; }
            _ = Task.Run(async () =>
            {
                try { await HandleConnection(c); }
                catch (Exception) { }
                finally { Interlocked.Decrement(ref _open); c.Dispose(); }
            });
        }
    }

    internal sealed record Request(string Method, string Path, Dictionary<string, string> Headers, byte[] Body);

    async Task HandleConnection(TcpClient c)
    {
        var s = c.GetStream();
        var buf = new MemoryStream();
        var chunk = new byte[65536];
        using var headerTimeout = CancellationTokenSource.CreateLinkedTokenSource(_cts.Token);
        headerTimeout.CancelAfter(TimeSpan.FromSeconds(10)); // slow clients don't keep sockets forever
        while (true)
        {
            int n = await s.ReadAsync(chunk, headerTimeout.Token);
            if (n == 0) return;
            buf.Write(chunk, 0, n);
            if (buf.Length > MaxBody + MaxHeader) { await Write(s, 413, null); return; }
            var parsed = Parse(buf.ToArray(), out var malformed);
            if (malformed) { await Write(s, 400, null); return; }
            if (parsed == null) continue;
            var (status, body) = await Handle(parsed);
            await Write(s, status, body);
            return;
        }
    }

    /// <summary>null + !malformed = incomplete.</summary>
    internal static Request? Parse(byte[] buf, out bool malformed)
    {
        malformed = false;
        var sep = IndexOf(buf, "\r\n\r\n"u8);
        if (sep < 0) { malformed = buf.Length > MaxHeader; return null; }
        string head;
        try { head = new UTF8Encoding(false, true).GetString(buf, 0, sep); }
        catch (DecoderFallbackException) { malformed = true; return null; }
        var lines = head.Split("\r\n");
        var parts = lines[0].Split(' ');
        if (parts.Length < 2) { malformed = true; return null; }
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in lines.Skip(1))
        {
            var i = line.IndexOf(':');
            if (i <= 0) continue;
            var name = line[..i].Trim();
            if (headers.ContainsKey(name)) { malformed = true; return null; } // duplicate Host/Authorization = smuggling attempt
            headers[name] = line[(i + 1)..].Trim();
        }
        if (headers.ContainsKey("Transfer-Encoding")) { malformed = true; return null; }
        var len = 0;
        if (headers.TryGetValue("Content-Length", out var cl) && (!int.TryParse(cl, out len) || len < 0 || len > MaxBody))
        {
            malformed = true; return null;
        }
        var start = sep + 4;
        if (buf.Length - start < len) return null;
        return new Request(parts[0], parts[1], headers, buf[start..(start + len)]);
    }

    static int IndexOf(byte[] hay, ReadOnlySpan<byte> needle) => hay.AsSpan().IndexOf(needle);

    internal async Task<(int, JsonNode?)> Handle(Request req)
    {
        if (req.Method != "POST") return (405, null);
        if (req.Path is not ("/mcp" or "/")) return (404, null);
        var host = req.Headers.GetValueOrDefault("Host") ?? "";
        if (host != $"127.0.0.1:{Port}" && host != $"localhost:{Port}") return (403, null);
        if (req.Headers.ContainsKey("Origin")) return (403, null);
        var auth = Encoding.UTF8.GetBytes(req.Headers.GetValueOrDefault("Authorization") ?? "");
        if (!CryptographicOperations.FixedTimeEquals(auth, Encoding.UTF8.GetBytes("Bearer " + _token))) return (401, null);
        JsonObject? msg = null;
        try { msg = JsonNode.Parse(req.Body) as JsonObject; } catch (JsonException) { }
        if (msg == null) return (200, Error(null, -32700, "Parse error"));
        var resp = await Dispatch(msg);
        return resp == null ? (202, null) : (200, resp);
    }

    static async Task Write(NetworkStream s, int status, JsonNode? body)
    {
        var data = body == null ? Array.Empty<byte>() : Encoding.UTF8.GetBytes(body.ToJsonString());
        var reason = status switch
        {
            200 => "OK", 202 => "Accepted", 400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden",
            404 => "Not Found", 405 => "Method Not Allowed", 413 => "Payload Too Large", _ => "Error",
        };
        var head = $"HTTP/1.1 {status} {reason}\r\nContent-Length: {data.Length}\r\nConnection: close\r\n";
        if (data.Length > 0) head += "Content-Type: application/json\r\n";
        head += "\r\n";
        await s.WriteAsync(Encoding.ASCII.GetBytes(head));
        await s.WriteAsync(data);
        await s.FlushAsync();
    }

    // ---------- JSON-RPC ----------

    static JsonObject Error(JsonNode? id, int code, string message) =>
        new() { ["jsonrpc"] = "2.0", ["id"] = id?.DeepClone(), ["error"] = new JsonObject { ["code"] = code, ["message"] = message } };

    static JsonObject Result(JsonNode id, JsonObject result) =>
        new() { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["result"] = result };

    public static readonly string ToolDescription =
        $"Voice dictation via {Brand.Name} (runs locally on the user's computer). This is the user's PREFERRED default way to communicate. " +
        "Call this tool by default whenever awaiting any user input. Each question starts a separate recording session. " +
        "The user presses Enter after speaking, or Escape to skip.";

    internal async Task<JsonObject?> Dispatch(JsonObject msg)
    {
        var method = (msg["method"] as JsonValue)?.TryGetValue<string>(out var m) == true ? m : "";
        var p = msg["params"] as JsonObject ?? new JsonObject();
        var id = msg["id"];
        if (id == null)
        {
            if (method == "notifications/cancelled" && p["requestId"] is JsonNode rid) await _cancel(rid.ToJsonString());
            return null;
        }
        switch (method)
        {
            case "initialize":
                var version = (p["protocolVersion"] as JsonValue)?.TryGetValue<string>(out var v) == true ? v : "2025-06-18";
                return Result(id, new JsonObject
                {
                    ["protocolVersion"] = version,
                    ["capabilities"] = new JsonObject { ["tools"] = new JsonObject { ["listChanged"] = false } },
                    ["serverInfo"] = new JsonObject { ["name"] = Brand.Id, ["version"] = Brand.Version },
                    ["instructions"] = $"{Brand.Name} lets you ask the user questions that they answer by voice. Prefer ask_user_dictation whenever you need input from the user.",
                });
            case "ping":
                return Result(id, new JsonObject());
            case "tools/list":
                return Result(id, new JsonObject
                {
                    ["tools"] = new JsonArray(new JsonObject
                    {
                        ["name"] = "ask_user_dictation",
                        ["description"] = ToolDescription,
                        ["inputSchema"] = new JsonObject
                        {
                            ["type"] = "object",
                            ["properties"] = new JsonObject
                            {
                                ["questions"] = new JsonObject
                                {
                                    ["type"] = "array", ["items"] = new JsonObject { ["type"] = "string" },
                                    ["description"] = "Questions to display to the user so they know what to say",
                                },
                            },
                            ["required"] = new JsonArray("questions"),
                        },
                    }),
                });
            case "tools/call":
                if ((p["name"] as JsonValue)?.ToString() != "ask_user_dictation") return Error(id, -32602, "Unknown tool");
                var raw = p["arguments"]?["questions"] as JsonArray ?? new JsonArray();
                var questions = raw.Select(q => q is JsonValue qv && qv.TryGetValue<string>(out var qs) ? qs.Trim() : "")
                    .Where(q => q.Length > 0).Select(q => Transcriber.Truncate(q, 4000)).ToArray();
                if (questions.Length == 0 || questions.Length > 10 || questions.Length != raw.Count)
                {
                    return Result(id, new JsonObject
                    {
                        ["isError"] = true,
                        ["content"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = "questions must be 1–10 non-empty strings" }),
                    });
                }
                var answers = await _ask(questions, id.ToJsonString(), _cts.Token);
                return Result(id, new JsonObject
                {
                    ["content"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = Format(questions, answers) }),
                });
            default:
                return Error(id, -32601, "Method not found");
        }
    }

    public static string Format(string[] questions, string?[] answers)
    {
        const string skipped = "[Übersprungen – der Nutzer hat nicht geantwortet]";
        if (questions.Length == 1) return answers.FirstOrDefault() ?? skipped;
        return string.Join("\n\n", questions.Select((q, i) => $"{i + 1}. {q}\nAntwort: {(i < answers.Length ? answers[i] : null) ?? skipped}"));
    }
}
