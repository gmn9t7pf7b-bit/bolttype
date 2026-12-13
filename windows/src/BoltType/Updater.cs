using System;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using BoltType.Core;

namespace BoltType;

/// <summary>Updates from the project's GitHub releases: checks at most every 20 h (if enabled), downloads the installer,
/// checks the SHA-256 GitHub publishes for it and the product name, then installs silently and restarts.</summary>
internal sealed class Updater
{
    public enum Kind { Idle, Checking, UpToDate, Available, Downloading, Installing, Failed }
    public Kind State { get; private set; } = Kind.Idle;
    public string Message { get; private set; } = "Noch nicht gesucht";
    public event Action? Changed;
    Updates.Release? _release;
    readonly AppSettings _s;
    readonly Action _save;
    System.Windows.Threading.DispatcherTimer? _timer;

    public Updater(AppSettings s, Action save) { _s = s; _save = save; }

    public DateTime LastCheck { get; set; }

    public void Start()
    {
        _timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromHours(6) };
        _timer.Tick += async (_, _) => { if (_s.CheckUpdates) await Check(manual: false); };
        _timer.Start();
        if (_s.CheckUpdates) _ = Check(manual: false);
    }

    void Set(Kind k, string msg) { State = k; Message = msg; Changed?.Invoke(); }

    public async Task Check(bool manual)
    {
        if (!manual && DateTime.Now - LastCheck < TimeSpan.FromHours(20)) return;
        LastCheck = DateTime.Now;
        Set(Kind.Checking, "Suche …");
        try
        {
            var r = await Updates.LatestAsync();
            if (r == null || !Updates.IsNewer(r.Version, Brand.Version)) { _release = null; Set(Kind.UpToDate, "Du hast die neueste Version"); return; }
            _release = r;
            Set(Kind.Available, $"Version {r.Version} ist da");
        }
        catch (TranscriptionException e) when (e.Status == 404) { Set(manual ? Kind.Failed : Kind.Idle, "Noch keine Veröffentlichung gefunden."); }
        catch (Exception) { Set(manual ? Kind.Failed : Kind.Idle, manual ? "Update-Server nicht erreichbar." : "Noch nicht gesucht"); }
    }

    public async Task Install()
    {
        if (_release is not { } r) return;
        if (r.Sha256 is not { Length: 64 }) { Set(Kind.Failed, "Veröffentlichung ohne Prüfsumme – bitte von Hand installieren."); return; }
        Set(Kind.Downloading, "Lädt …");
        var dir = Path.Combine(Path.GetTempPath(), "BoltType-Update-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var file = Path.Combine(dir, "BoltType-Setup.exe");
        try
        {
            using (var http = new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = true, MaxAutomaticRedirections = 5 }) { Timeout = TimeSpan.FromMinutes(10) })
            using (var resp = await http.GetAsync(r.Url, HttpCompletionOption.ResponseHeadersRead))
            {
                resp.EnsureSuccessStatusCode();
                var host = resp.RequestMessage?.RequestUri?.Host ?? "";
                if (resp.RequestMessage?.RequestUri?.Scheme != "https" || !(host == "github.com" || host.EndsWith(".githubusercontent.com")))
                    throw new InvalidOperationException("Download von unerwarteter Adresse.");
                await using var src = await resp.Content.ReadAsStreamAsync();
                await using var dst = File.Create(file);
                await src.CopyToAsync(dst);
            }
            await using (var f = File.OpenRead(file))
            {
                var hash = Convert.ToHexString(await SHA256.HashDataAsync(f)).ToLowerInvariant();
                if (hash != r.Sha256) throw new InvalidOperationException("Prüfsumme stimmt nicht – Update abgebrochen.");
            }
            var info = FileVersionInfo.GetVersionInfo(file);
            if (!string.Equals(info.ProductName, Brand.Name, StringComparison.Ordinal))
                throw new InvalidOperationException($"Das Update ist nicht von {Brand.Name} – abgebrochen.");
            Set(Kind.Installing, $"Installiert – {Brand.Name} startet gleich neu");
            _save();
            var psi = new ProcessStartInfo(file) { UseShellExecute = false };
            foreach (var a in new[] { "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/UPDATE=1" }) psi.ArgumentList.Add(a);
            Process.Start(psi);
            System.Windows.Application.Current.Shutdown();
        }
        catch (Exception e)
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
            Set(Kind.Failed, e is InvalidOperationException ? e.Message : "Download fehlgeschlagen.");
        }
    }
}
