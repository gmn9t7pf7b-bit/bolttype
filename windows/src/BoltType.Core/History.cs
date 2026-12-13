using System.Text.Json;
using System.Text.Json.Serialization;

namespace BoltType.Core;

public enum HistoryStatus { Done, Failed }
public enum HistorySource { Dictation, Question, File }

public sealed class HistoryItem
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime Date { get; set; } = DateTime.Now;
    public string Text { get; set; } = "";
    public string? Raw { get; set; }
    public string? ModeId { get; set; }
    public HistoryStatus Status { get; set; } = HistoryStatus.Done;
    public string? Error { get; set; }
    public bool HasAudio { get; set; }
    public int Attempts { get; set; }
    public HistorySource Source { get; set; } = HistorySource.Dictation;
}

/// <summary>How long the history is kept. Seconds; 0 = always.</summary>
public enum HistoryRetention { Day1 = 86400, Hours48 = 172800, Days7 = 604800, Days30 = 2592000, Days90 = 7776000, Forever = 0 }

public static class RetentionInfo
{
    public static TimeSpan? Span(this HistoryRetention r) => r == HistoryRetention.Forever ? null : TimeSpan.FromSeconds((int)r);
    public static string Title(this HistoryRetention r) => r switch
    {
        HistoryRetention.Day1 => "1 Tag",
        HistoryRetention.Hours48 => "48 Stunden",
        HistoryRetention.Days7 => "7 Tage",
        HistoryRetention.Days30 => "30 Tage",
        HistoryRetention.Days90 => "90 Tage",
        _ => "Immer",
    };
}

/// <summary>Encrypts and decrypts file contents (Windows: DPAPI for the current user; tests: anything).</summary>
public interface IProtector
{
    byte[] Protect(byte[] plain);
    byte[]? Unprotect(byte[] cipher);
}

/// <summary>Encrypted files in one folder below the data folder.</summary>
public sealed class Vault(string dir, IProtector protector)
{
    public string Dir { get; } = dir;

    public void Write(byte[] data, string name)
    {
        Directory.CreateDirectory(Dir);
        var path = Path.Combine(Dir, name);
        var tmp = path + ".tmp";
        File.WriteAllBytes(tmp, protector.Protect(data));
        File.Move(tmp, path, overwrite: true);
    }

    public byte[]? Read(string name)
    {
        try
        {
            var path = Path.Combine(Dir, name);
            return File.Exists(path) ? protector.Unprotect(File.ReadAllBytes(path)) : null;
        }
        catch (Exception) { return null; }
    }

    public void Remove(string name) { try { File.Delete(Path.Combine(Dir, name)); } catch (Exception) { } }

    public IEnumerable<string> Names(string ext) =>
        Directory.Exists(Dir) ? Directory.EnumerateFiles(Dir, "*." + ext).Select(Path.GetFileName).OfType<string>() : Enumerable.Empty<string>();

    public void RemoveAll()
    {
        if (!Directory.Exists(Dir)) return;
        foreach (var f in Directory.EnumerateFiles(Dir)) { try { File.Delete(f); } catch (Exception) { } }
    }
}

/// <summary>Encrypted history on disk: one file per entry plus an optional audio file. Expired entries are deleted by Purge.</summary>
public sealed class HistoryStore
{
    readonly Vault _vault;
    static readonly JsonSerializerOptions Json = new() { Converters = { new JsonStringEnumConverter() } };
    public List<HistoryItem> Items { get; } = new();

    public HistoryStore(Vault vault)
    {
        _vault = vault;
        foreach (var n in _vault.Names("entry"))
        {
            var data = _vault.Read(n);
            HistoryItem? item = null;
            try { if (data != null) item = JsonSerializer.Deserialize<HistoryItem>(data, Json); } catch (JsonException) { }
            if (item == null) { _vault.Remove(n); continue; } // unreadable – useless anyway
            Items.Add(item);
        }
        Items.Sort((a, b) => b.Date.CompareTo(a.Date));
    }

    public void Save(HistoryItem item, byte[]? audio = null)
    {
        if (audio != null)
        {
            _vault.Write(audio, item.Id + ".audio");
            item.HasAudio = true;
        }
        _vault.Write(JsonSerializer.SerializeToUtf8Bytes(item, Json), item.Id + ".entry");
        var i = Items.FindIndex(x => x.Id == item.Id);
        if (i >= 0) Items[i] = item; else Items.Insert(0, item);
    }

    public byte[]? Audio(Guid id) => _vault.Read(id + ".audio");

    public void DropAudio(Guid id)
    {
        _vault.Remove(id + ".audio");
        var item = Items.FirstOrDefault(x => x.Id == id);
        if (item != null) { item.HasAudio = false; Save(item); }
    }

    public void Delete(Guid id)
    {
        _vault.Remove(id + ".entry");
        _vault.Remove(id + ".audio");
        Items.RemoveAll(x => x.Id == id);
    }

    public void Clear()
    {
        _vault.RemoveAll();
        Items.Clear();
    }

    public void Purge(TimeSpan? olderThan, DateTime? now = null)
    {
        if (olderThan is not TimeSpan span) return;
        var limit = (now ?? DateTime.Now) - span;
        foreach (var i in Items.Where(i => i.Date < limit).ToList()) Delete(i.Id);
    }

    /// <summary>Background retries after a failure: 15 s, 1 min, 5 min, 15 min, 1 h – then it stays failed.</summary>
    public static TimeSpan? RetryDelay(int attempts) => attempts switch
    {
        <= 1 => TimeSpan.FromSeconds(15),
        2 => TimeSpan.FromMinutes(1),
        3 => TimeSpan.FromMinutes(5),
        4 => TimeSpan.FromMinutes(15),
        5 => TimeSpan.FromHours(1),
        _ => null,
    };
}
