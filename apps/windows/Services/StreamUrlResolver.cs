using System.Text.Json;

namespace Scena.Windows.Services;

public sealed record ResolvedStreamResult(
    bool Ok,
    string? StreamUrl,
    string? OriginalUrl,
    string? Title,
    string? ThumbnailUrl,
    double? DurationSeconds,
    bool UsedYtDlp,
    string? Error);

/// <summary>
/// Pure WinUI-free stream URL validator and resolver backed by <see cref="ExternalStdioPluginService"/>.
/// Validates <c>http://</c>/<c>https://</c> URLs, resolves direct streams via <c>yt-dlp</c> when available
/// on <c>https://</c>, and degrades gracefully to direct playback when <c>yt-dlp</c> is absent or fails.
/// </summary>
public static class StreamUrlResolver
{
    public static bool ValidateStreamUrl(string? rawUrl, out Uri? uri, out string? error)
    {
        uri = null;
        error = null;
        string trimmed = rawUrl?.Trim() ?? string.Empty;
        if (string.IsNullOrEmpty(trimmed))
        {
            error = "Enter an http:// or https:// stream URL.";
            return false;
        }
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var parsed)
            || (!string.Equals(parsed.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                && !string.Equals(parsed.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase))
            || string.IsNullOrWhiteSpace(parsed.Host))
        {
            error = "Only valid http:// or https:// URLs are supported.";
            return false;
        }
        if (!string.IsNullOrEmpty(parsed.UserInfo))
        {
            error = "Stream URLs containing embedded credentials are not supported.";
            return false;
        }
        uri = parsed;
        return true;
    }

    public static ResolvedStreamResult ExtractFromMetadataJson(string originalUrl, JsonElement root)
    {
        string? directUrl = null;
        if (root.TryGetProperty("url", out var urlEl) && urlEl.ValueKind == JsonValueKind.String)
        {
            string? candidate = urlEl.GetString()?.Trim();
            if (ValidateStreamUrl(candidate, out var validUri, out _) && validUri is not null)
            {
                directUrl = validUri.AbsoluteUri;
            }
        }

        if (directUrl is null
            && root.TryGetProperty("requested_formats", out var reqFormats)
            && reqFormats.ValueKind == JsonValueKind.Array)
        {
            foreach (var fmt in reqFormats.EnumerateArray())
            {
                if (fmt.TryGetProperty("url", out var fUrlEl) && fUrlEl.ValueKind == JsonValueKind.String)
                {
                    string? candidate = fUrlEl.GetString()?.Trim();
                    if (ValidateStreamUrl(candidate, out var validUri, out _) && validUri is not null)
                    {
                        directUrl = validUri.AbsoluteUri;
                        break;
                    }
                }
            }
        }

        string? title = root.TryGetProperty("title", out var titleEl) && titleEl.ValueKind == JsonValueKind.String
            ? titleEl.GetString()?.Trim()
            : null;
        string? thumb = root.TryGetProperty("thumbnail", out var thumbEl) && thumbEl.ValueKind == JsonValueKind.String
            ? thumbEl.GetString()?.Trim()
            : null;
        if (!string.IsNullOrWhiteSpace(thumb)
            && (!Uri.TryCreate(thumb, UriKind.Absolute, out var thumbUri)
                || !string.Equals(thumbUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)))
        {
            thumb = null;
        }

        double? duration = root.TryGetProperty("duration", out var durEl)
            && durEl.ValueKind == JsonValueKind.Number
            && durEl.TryGetDouble(out double d)
            && double.IsFinite(d)
            && d >= 0
            ? d
            : null;

        return new ResolvedStreamResult(
            Ok: true,
            StreamUrl: directUrl ?? originalUrl,
            OriginalUrl: originalUrl,
            Title: string.IsNullOrWhiteSpace(title) ? null : title,
            ThumbnailUrl: thumb,
            DurationSeconds: duration,
            UsedYtDlp: directUrl is not null,
            Error: null);
    }

    public static async Task<ResolvedStreamResult> ResolveAsync(
        string? rawUrl,
        bool preferYtDlp = true,
        Func<CancellationToken, Task<YtDlpProbeResult>>? probeOverride = null,
        Func<string, TimeSpan?, CancellationToken, Task<(bool Ok, JsonDocument? Metadata, string? Error)>>? fetchOverride = null,
        TimeSpan? timeout = null,
        CancellationToken ct = default,
        Func<string, Models.XiaoyuzhouEpisodeMeta>? parseXiaoyuzhouHtml = null,
        HttpClient? xiaoyuzhouHttpClient = null)
    {
        if (!ValidateStreamUrl(rawUrl, out var uri, out string? err) || uri is null)
        {
            return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, err ?? "Invalid URL.");
        }

        string normalized = uri.AbsoluteUri;
        bool isHttps = string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase);

        if (isHttps && parseXiaoyuzhouHtml is not null && XiaoyuzhouEpisodeResolver.IsXiaoyuzhouEpisodeUrl(normalized))
        {
            var xyz = await XiaoyuzhouEpisodeResolver.ResolveAsync(normalized, parseXiaoyuzhouHtml, xiaoyuzhouHttpClient, ct).ConfigureAwait(false);
            if (xyz.Ok)
            {
                return xyz;
            }
        }

        if (preferYtDlp && isHttps)
        {
            var probeFn = probeOverride ?? ExternalStdioPluginService.ProbeYtDlpAsync;
            var fetchFn = fetchOverride ?? ExternalStdioPluginService.FetchMetadataJsonAsync;

            YtDlpProbeResult probe;
            try
            {
                probe = await probeFn(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch
            {
                probe = new YtDlpProbeResult(false, null, null, "Probe failed.");
            }

            if (probe.Available)
            {
                var (ok, doc, _) = await fetchFn(normalized, timeout ?? TimeSpan.FromSeconds(20), ct).ConfigureAwait(false);
                if (ok && doc is not null)
                {
                    using (doc)
                    {
                        return ExtractFromMetadataJson(normalized, doc.RootElement);
                    }
                }
            }
        }

        return new ResolvedStreamResult(
            Ok: true,
            StreamUrl: normalized,
            OriginalUrl: normalized,
            Title: null,
            ThumbnailUrl: null,
            DurationSeconds: null,
            UsedYtDlp: false,
            Error: null);
    }
}
