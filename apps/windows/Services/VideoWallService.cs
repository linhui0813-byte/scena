using System.Text;
using System.Text.Json;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Manages multi-tile Video Wall state with strict single-active-audio invariant.
/// Persists atomically under a scoped named mutex and fails closed on corrupt JSON.
/// </summary>
public sealed class VideoWallService
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
    };

    private readonly AppPreferencesStore _prefs;
    private readonly string _mutexName;
    private readonly TimeSpan _mutexTimeout;

    public string StorePath => _prefs.VideoWallLayoutPath;
    public VideoWallDocument Document { get; private set; } = new();
    public string? StatusMessage { get; private set; }
    public bool IsCorruptStore { get; private set; }

    public VideoWallService(AppPreferencesStore prefs, TimeSpan? mutexTimeout = null)
    {
        _prefs = prefs;
        _mutexTimeout = mutexTimeout ?? TimeSpan.FromSeconds(5);
        _mutexName = AppPreferencesStore.BuildScopedMutexName("Scena.VideoWall", StorePath);
    }

    private bool WithStoreMutex(Func<bool> action)
    {
        using var mutex = new Mutex(false, _mutexName);
        bool acquired = false;
        try
        {
            try
            {
                acquired = mutex.WaitOne(_mutexTimeout);
            }
            catch (AbandonedMutexException)
            {
                acquired = true;
            }
            if (!acquired)
            {
                StatusMessage = "Video wall layout is locked by another Scena window; skipped write.";
                return false;
            }
            return action();
        }
        finally
        {
            if (acquired)
            {
                mutex.ReleaseMutex();
            }
        }
    }

    private bool TryReadFromDiskUnlocked(out VideoWallDocument doc)
    {
        doc = new VideoWallDocument();
        try
        {
            string raw = File.ReadAllText(StorePath);
            var parsed = JsonSerializer.Deserialize<VideoWallDocument>(raw, JsonOptions);
            if (parsed is null || parsed.Tiles is null)
            {
                StatusMessage = $"Video wall layout '{StorePath}' is corrupt. Preserving existing file.";
                IsCorruptStore = true;
                return false;
            }
            doc = parsed;
            IsCorruptStore = false;
            return true;
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            doc = new VideoWallDocument();
            IsCorruptStore = false;
            return true;
        }
        catch (Exception ex)
        {
            StatusMessage = $"Video wall layout could not be read ({ex.Message}). Preserving existing file.";
            IsCorruptStore = true;
            return false;
        }
    }

    private bool WriteToDiskUnlocked(VideoWallDocument value)
    {
        string? dir = Path.GetDirectoryName(StorePath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }
        string temp = $"{StorePath}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(temp, JsonSerializer.Serialize(value, JsonOptions), Encoding.UTF8);
            File.Move(temp, StorePath, overwrite: true);
            return true;
        }
        catch (Exception ex)
        {
            StatusMessage = $"Failed to save video-wall.json: {ex.Message}";
            try
            {
                if (File.Exists(temp))
                {
                    File.Delete(temp);
                }
            }
            catch
            {
                // Ignore temp cleanup failure.
            }
            return false;
        }
    }

    public bool Load()
    {
        VideoWallDocument loaded = new();
        bool ok = WithStoreMutex(() => TryReadFromDiskUnlocked(out loaded));
        if (ok)
        {
            Document = loaded;
        }
        return ok;
    }

    public bool Update(Action<VideoWallDocument> mutate)
    {
        return WithStoreMutex(() =>
        {
            if (!TryReadFromDiskUnlocked(out var latest))
            {
                return false;
            }
            mutate(latest);
            if (!WriteToDiskUnlocked(latest))
            {
                return false;
            }
            Document = latest;
            return true;
        });
    }

    public static bool ValidateSource(string? rawSource, out string normalizedUri, out string detectedKind, out string suggestedTitle, out string? error)
    {
        normalizedUri = string.Empty;
        detectedKind = "local";
        suggestedTitle = "Untitled Tile";
        error = null;

        string trimmed = rawSource?.Trim().Trim('"') ?? string.Empty;
        if (string.IsNullOrEmpty(trimmed))
        {
            error = "Enter a valid http:// or https:// stream URL or an existing local video path.";
            return false;
        }

        if (File.Exists(trimmed))
        {
            normalizedUri = Path.GetFullPath(trimmed);
            detectedKind = "local";
            suggestedTitle = Path.GetFileNameWithoutExtension(normalizedUri);
            return true;
        }

        if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri))
        {
            if (uri.IsFile)
            {
                if (!File.Exists(uri.LocalPath))
                {
                    error = $"Local video file not found: {uri.LocalPath}";
                    return false;
                }
                normalizedUri = Path.GetFullPath(uri.LocalPath);
                detectedKind = "local";
                suggestedTitle = Path.GetFileNameWithoutExtension(normalizedUri);
                return true;
            }
            if ((string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                 || string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase))
                && !string.IsNullOrWhiteSpace(uri.Host))
            {
                normalizedUri = uri.AbsoluteUri;
                detectedKind = "stream";
                suggestedTitle = uri.Host;
                return true;
            }
            error = $"Unsupported URL scheme '{uri.Scheme}'. Use http://, https://, or a local video path.";
            return false;
        }

        error = "Enter a valid http:// or https:// stream URL or an existing local video path.";
        return false;
    }

    public static bool IsWebTile(VideoWallTileEntry? entry) =>
        entry is not null && string.Equals(entry.Kind, "web", StringComparison.OrdinalIgnoreCase);

    public VideoWallTileEntry? AddTile(string title, string sourceUri, string kind = "local")
    {
        string trimmed = sourceUri?.Trim() ?? string.Empty;
        if (string.IsNullOrEmpty(trimmed))
        {
            StatusMessage = "Enter a valid http:// or https:// stream URL or an existing local video path.";
            return null;
        }

        if (string.Equals(kind, "stream", StringComparison.OrdinalIgnoreCase)
            || string.Equals(kind, "web", StringComparison.OrdinalIgnoreCase))
        {
            bool wasWeb = string.Equals(kind, "web", StringComparison.OrdinalIgnoreCase);
            if (!ValidateSource(trimmed, out string normalized, out string resolvedKind, out string suggested, out string? err))
            {
                StatusMessage = err;
                return null;
            }
            if (wasWeb && !string.Equals(resolvedKind, "stream", StringComparison.OrdinalIgnoreCase))
            {
                StatusMessage = "Web tiles require an http:// or https:// URL.";
                return null;
            }
            trimmed = normalized;
            kind = wasWeb ? "web" : resolvedKind;
            if (string.IsNullOrWhiteSpace(title))
            {
                title = suggested;
            }
        }
        else if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)
                 && !uri.IsFile
                 && !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                 && !string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase))
        {
            // Do not reject drive-letter paths (C:\...) — Uri.TryCreate parses Windows paths with scheme == drive letter.
            if (uri.Scheme.Length != 1)
            {
                StatusMessage = $"Unsupported URL scheme '{uri.Scheme}'. Use http://, https://, or a local video path.";
                return null;
            }
        }

        var tile = new VideoWallTileEntry
        {
            Id = Guid.NewGuid().ToString("N")[..12],
            Title = string.IsNullOrWhiteSpace(title) ? Path.GetFileName(trimmed) : title.Trim(),
            SourceUri = trimmed,
            Kind = string.IsNullOrWhiteSpace(kind) ? "local" : kind.Trim().ToLowerInvariant(),
        };
        bool saved = Update(doc =>
        {
            doc.Tiles.Add(tile);
            doc.ActiveAudioTileId ??= tile.Id;
        });
        if (saved)
        {
            StatusMessage = null;
        }
        return saved ? tile : null;
    }

    public bool RemoveTile(string tileId)
    {
        return Update(doc =>
        {
            doc.Tiles.RemoveAll(t => string.Equals(t.Id, tileId, StringComparison.OrdinalIgnoreCase));
            if (string.Equals(doc.ActiveAudioTileId, tileId, StringComparison.OrdinalIgnoreCase))
            {
                doc.ActiveAudioTileId = doc.Tiles.FirstOrDefault()?.Id;
            }
        });
    }

    /// <summary>
    /// Ensures strictly one tile (or none when <paramref name="tileId"/> is null) carries active audio.
    /// </summary>
    public bool SetActiveAudioTile(string? tileId)
    {
        return Update(doc =>
        {
            if (tileId is null)
            {
                doc.ActiveAudioTileId = null;
                return;
            }
            bool exists = doc.Tiles.Any(t => string.Equals(t.Id, tileId, StringComparison.OrdinalIgnoreCase));
            if (exists)
            {
                doc.ActiveAudioTileId = tileId;
            }
        });
    }

    public bool SetLayout(string layout)
    {
        string normalized = layout is "1x2" or "2x2" or "2x3" ? layout : "2x2";
        return Update(doc => doc.Layout = normalized);
    }

    public bool IsTileAudioActive(string tileId) =>
        string.Equals(Document.ActiveAudioTileId, tileId, StringComparison.OrdinalIgnoreCase);
}
