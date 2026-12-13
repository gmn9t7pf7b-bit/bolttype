using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;
using BoltType.Core;

// stdio ⇄ HTTP bridge that Claude Code starts. Forwards each JSON-RPC line to the BoltType app on 127.0.0.1
// (same design as the Mac bridge). Starts the app if it isn't running.

var stdout = Console.OpenStandardOutput();
var outLock = new SemaphoreSlim(1, 1);
var http = new HttpClient(new SocketsHttpHandler { UseProxy = false, UseCookies = false, AllowAutoRedirect = false })
{
    Timeout = TimeSpan.FromHours(1), // a spoken answer can take a while
};

async Task Emit(string json)
{
    var line = Encoding.UTF8.GetBytes(json.TrimEnd('\r', '\n') + "\n");
    await outLock.WaitAsync();
    try { await stdout.WriteAsync(line); await stdout.FlushAsync(); }
    finally { outLock.Release(); }
}

Task EmitError(JsonNode id, string message) => Emit(new JsonObject
{
    ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(),
    ["error"] = new JsonObject { ["code"] = -32000, ["message"] = message },
}.ToJsonString());

void LaunchApp()
{
    // Only ever the app that sits next to this bridge – never something found via PATH.
    var exe = Path.Combine(AppContext.BaseDirectory, Brand.Name + ".exe");
    if (!File.Exists(exe)) return;
    try { Process.Start(new ProcessStartInfo(exe, "--background") { UseShellExecute = false }); } catch (Exception) { }
}

async Task Forward(string line)
{
    JsonNode? id = null;
    try { id = JsonNode.Parse(line)?["id"]; } catch (Exception) { }
    var launched = false;
    for (var attempt = 0; attempt < 20; attempt++)
    {
        var cfg = McpConfig.Read(Paths.McpConfigFile);
        if (cfg == null)
        {
            if (!launched) { LaunchApp(); launched = true; }
            await Task.Delay(500);
            continue;
        }
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{cfg.Port}/mcp")
            {
                Content = new StringContent(line, Encoding.UTF8, "application/json"),
            };
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", cfg.Token);
            using var resp = await http.SendAsync(req);
            var body = await resp.Content.ReadAsStringAsync();
            if (resp.StatusCode == HttpStatusCode.OK && body.Length > 0) await Emit(body);
            else if (resp.StatusCode != HttpStatusCode.Accepted && id != null) await EmitError(id, $"{Brand.Name} antwortete mit HTTP {(int)resp.StatusCode}");
            return;
        }
        catch (HttpRequestException)
        {
            if (!launched) { LaunchApp(); launched = true; }
            if (attempt < 19) await Task.Delay(500);
        }
    }
    if (id != null) await EmitError(id, $"{Brand.Name} läuft nicht – bitte die {Brand.Name}-App starten.");
}

var stdin = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
var pending = new List<Task>();
string? l;
while ((l = await stdin.ReadLineAsync()) != null)
{
    if (string.IsNullOrWhiteSpace(l)) continue;
    if (l.Length > McpServer.MaxBody) continue;
    pending.Add(Forward(l));
    pending.RemoveAll(t => t.IsCompleted);
}
await Task.WhenAll(pending);
