using System.Text;
using System.Text.Json;

namespace Scena.Windows.Services;

public sealed class UpdateCheckCacheEntry
{
    public string? ETag { get; set; }
    public string? LastCheckedIso { get; set; }
    public string? LastTagName { get; set; }
    public string? LastReleaseUrl { get; set; }
}

/// <summary>
/// Persists conditional HTTP <c>ETag</c> metadata for background GitHub release update checks
/// so startup checks send <c>If-None-Match</c> and respect rate-limiting intervals.
/// </summary>
public static class UpdateCheckCache
{
    public const string FileName = "update-check-cache.json";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
    };

    public static string GetCachePath(string supportDir) => Path.Combine(supportDir, FileName);

    public static UpdateCheckCacheEntry? Load(string supportDir)
    {
        try
        {
            string path = GetCachePath(supportDir);
            if (!File.Exists(path)) return null;
            return JsonSerializer.Deserialize<UpdateCheckCacheEntry>(File.ReadAllText(path), JsonOptions);
        }
        catch
        {
            return null;
        }
    }

    public static bool Save(string supportDir, UpdateCheckCacheEntry entry)
    {
        try
        {
            Directory.CreateDirectory(supportDir);
            string path = GetCachePath(supportDir);
            string temp = $"{path}.{Guid.NewGuid():N}.tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(entry, JsonOptions), Encoding.UTF8);
            File.Move(temp, path, overwrite: true);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsDue(UpdateCheckCacheEntry? entry, DateTimeOffset nowUtc, TimeSpan minInterval)
    {
        if (entry is null || string.IsNullOrWhiteSpace(entry.LastCheckedIso))
        {
            return true;
        }
        if (!DateTimeOffset.TryParse(entry.LastCheckedIso, out var lastChecked))
        {
            return true;
        }
        return (nowUtc - lastChecked) >= minInterval;
    }
}
