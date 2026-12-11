namespace Riffex.Core;

/// <summary>Per-user data folder: %APPDATA%\Riffex (Windows). Inherits the user-only ACL of the profile.</summary>
public static class Paths
{
    public static string DataDir =>
        Environment.GetEnvironmentVariable("RIFFEX_DATA_DIR") is { Length: > 0 } d ? d
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), Brand.Name);

    public static string SettingsFile => Path.Combine(DataDir, "settings.json");
    public static string McpConfigFile => Path.Combine(DataDir, "mcp.json");
}
