using System.Runtime.InteropServices.WindowsRuntime;
using Scena.Windows.Models;
using Windows.Storage;
using Windows.Storage.FileProperties;

namespace Scena.Windows.Services;

/// <summary>
/// Extracts embedded video/music properties and cached thumbnails asynchronously via WinRT
/// <c>StorageFile.GetVideoPropertiesAsync</c>, <c>GetMusicPropertiesAsync</c>, and <c>GetThumbnailAsync</c>.
/// </summary>
public static class WindowsMediaPropertyReader
{
    public static async Task<ExtractedMediaMetadata?> ReadAsync(
        LocalMediaItem item,
        string thumbnailCacheDir,
        CancellationToken ct = default)
    {
        if (ct.IsCancellationRequested || string.IsNullOrWhiteSpace(item.FilePath) || !File.Exists(item.FilePath))
        {
            return null;
        }

        try
        {
            StorageFile file = await StorageFile.GetFileFromPathAsync(item.FilePath).AsTask(ct).ConfigureAwait(false);
            double? duration = null;
            uint? width = null;
            uint? height = null;
            string? title = null;
            string? artist = null;
            string? album = null;
            int? year = null;

            bool isAudio = string.Equals(item.Kind, "audio", StringComparison.OrdinalIgnoreCase);
            if (isAudio)
            {
                var music = await file.Properties.GetMusicPropertiesAsync().AsTask(ct).ConfigureAwait(false);
                if (music.Duration > TimeSpan.Zero) duration = music.Duration.TotalSeconds;
                if (!string.IsNullOrWhiteSpace(music.Title)) title = music.Title.Trim();
                if (!string.IsNullOrWhiteSpace(music.Artist)) artist = music.Artist.Trim();
                if (!string.IsNullOrWhiteSpace(music.Album)) album = music.Album.Trim();
                if (music.Year > 0) year = (int)music.Year;
            }
            else
            {
                var video = await file.Properties.GetVideoPropertiesAsync().AsTask(ct).ConfigureAwait(false);
                if (video.Duration > TimeSpan.Zero) duration = video.Duration.TotalSeconds;
                if (video.Width > 0) width = video.Width;
                if (video.Height > 0) height = video.Height;
                if (!string.IsNullOrWhiteSpace(video.Title)) title = video.Title.Trim();
                if (video.Year > 0) year = (int)video.Year;
            }

            string? cachedThumb = null;
            if (string.IsNullOrWhiteSpace(item.PosterPath))
            {
                string cachePath = LocalMediaMetadataExtractor.GetThumbnailCachePath(
                    thumbnailCacheDir,
                    item.FilePath,
                    item.FileSizeBytes,
                    item.ModifiedAt.UtcTicks);
                if (File.Exists(cachePath))
                {
                    cachedThumb = cachePath;
                }
                else
                {
                    var mode = isAudio ? ThumbnailMode.MusicView : ThumbnailMode.VideosView;
                    using var thumb = await file.GetThumbnailAsync(mode, 320, ThumbnailOptions.ResizeThumbnail)
                        .AsTask(ct).ConfigureAwait(false);
                    if (thumb is not null && thumb.Size > 0)
                    {
                        Directory.CreateDirectory(thumbnailCacheDir);
                        using var inputStream = thumb.AsStreamForRead();
                        string tmp = $"{cachePath}.{Guid.NewGuid():N}.tmp";
                        try
                        {
                            using (var fs = File.Create(tmp))
                            {
                                await inputStream.CopyToAsync(fs, ct).ConfigureAwait(false);
                            }
                            File.Move(tmp, cachePath, overwrite: true);
                            cachedThumb = cachePath;
                        }
                        catch
                        {
                            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                        }
                    }
                }
            }

            return new ExtractedMediaMetadata(duration, width, height, title, artist, album, year, cachedThumb);
        }
        catch (OperationCanceledException)
        {
            return null;
        }
        catch
        {
            return null;
        }
    }
}
