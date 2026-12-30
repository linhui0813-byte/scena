using System.Security.Cryptography;
using System.Text;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

public sealed record ExtractedMediaMetadata(
    double? DurationSeconds,
    uint? Width = null,
    uint? Height = null,
    string? Title = null,
    string? Artist = null,
    string? Album = null,
    int? Year = null,
    string? CachedThumbnailPath = null);

/// <summary>
/// Pure WinUI-free cache-key derivation and metadata merge helper for Local Library items.
/// WinRT <c>StorageFile</c> extraction lives in <c>WindowsMediaPropertyReader.cs</c>.
/// </summary>
public static class LocalMediaMetadataExtractor
{
    public static string GetThumbnailCacheDirectory(AppPreferencesStore prefs) =>
        Path.Combine(prefs.SupportDirectory, "ThumbCache");

    public static string GetThumbnailCachePath(string cacheDir, string filePath, long fileSizeBytes, long modifiedUtcTicks)
    {
        string normalized;
        try
        {
            normalized = Path.GetFullPath(filePath).ToLowerInvariant();
        }
        catch
        {
            normalized = filePath.Trim().ToLowerInvariant();
        }
        string rawKey = $"{normalized}|{fileSizeBytes}|{modifiedUtcTicks}";
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(rawKey));
        return Path.Combine(cacheDir, $"{Convert.ToHexString(hash)[..24].ToLowerInvariant()}.jpg");
    }

    public static void ApplyExtractedMetadata(LocalMediaItem item, ExtractedMediaMetadata meta)
    {
        if (meta.DurationSeconds is > 0 && double.IsFinite(meta.DurationSeconds.Value))
        {
            item.DurationSeconds = meta.DurationSeconds.Value;
        }
        if (meta.Width is > 0)
        {
            item.VideoWidth = meta.Width.Value;
        }
        if (meta.Height is > 0)
        {
            item.VideoHeight = meta.Height.Value;
        }
        if (!string.IsNullOrWhiteSpace(meta.Artist))
        {
            item.EmbeddedArtist = meta.Artist!.Trim();
        }
        if (!string.IsNullOrWhiteSpace(meta.Album))
        {
            item.EmbeddedAlbum = meta.Album!.Trim();
        }
        if (string.IsNullOrWhiteSpace(item.PosterPath)
            && !string.IsNullOrWhiteSpace(meta.CachedThumbnailPath)
            && File.Exists(meta.CachedThumbnailPath))
        {
            item.ThumbnailCachePath = meta.CachedThumbnailPath;
        }
    }
}
