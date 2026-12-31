using System.Net;
using System.Text;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Resolves Xiaoyuzhou (小宇宙) episode page URLs by fetching HTTPS HTML capped at 1 MB
/// (refusing non-HTTPS redirects fail-closed) and extracting audio metadata via the shared
/// Rust core op <c>podcast.parse_xiaoyuzhou_html</c>.
/// </summary>
public static class XiaoyuzhouEpisodeResolver
{
    public const int MaxHtmlBytes = 1_048_576;
    public const int MaxRedirects = 5;

    private static readonly HashSet<string> AllowedHosts = new(
        ["www.xiaoyuzhoufm.com", "xiaoyuzhoufm.com"],
        StringComparer.OrdinalIgnoreCase);

    private static readonly HttpClient SharedHttp = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
    })
    {
        Timeout = TimeSpan.FromSeconds(20),
    };

    public static bool IsXiaoyuzhouEpisodeUrl(string? rawUrl)
    {
        if (string.IsNullOrWhiteSpace(rawUrl))
        {
            return false;
        }
        if (!Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out var uri))
        {
            return false;
        }
        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
            || !string.IsNullOrEmpty(uri.UserInfo)
            || !AllowedHosts.Contains(uri.Host))
        {
            return false;
        }
        const string prefix = "/episode/";
        return uri.AbsolutePath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)
            && uri.AbsolutePath.Length > prefix.Length
            && !string.IsNullOrWhiteSpace(uri.AbsolutePath[prefix.Length..].Trim('/'));
    }

    public static bool IsAllowedHttpsRedirect(Uri currentUri, Uri? locationUri, out Uri? resolved)
    {
        resolved = null;
        if (locationUri is null)
        {
            return false;
        }
        Uri candidate = locationUri.IsAbsoluteUri ? locationUri : new Uri(currentUri, locationUri);
        if (!string.Equals(candidate.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
            || string.IsNullOrWhiteSpace(candidate.Host)
            || !string.IsNullOrEmpty(candidate.UserInfo))
        {
            return false;
        }
        resolved = candidate;
        return true;
    }

    public static async Task<ResolvedStreamResult> ResolveAsync(
        string? rawUrl,
        Func<string, XiaoyuzhouEpisodeMeta> parseHtml,
        HttpClient? httpClient = null,
        CancellationToken ct = default)
    {
        if (!IsXiaoyuzhouEpisodeUrl(rawUrl) || !Uri.TryCreate(rawUrl!.Trim(), UriKind.Absolute, out var initialUri))
        {
            return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Enter a valid https://www.xiaoyuzhoufm.com/episode/... URL.");
        }

        HttpClient client = httpClient ?? SharedHttp;
        Uri currentUri = initialUri;
        try
        {
            for (int hop = 0; hop <= MaxRedirects; hop++)
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, currentUri);
                req.Headers.UserAgent.ParseAdd("Mozilla/5.0 Scena/1.0");
                using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);

                if (IsRedirectStatus(resp.StatusCode))
                {
                    if (hop == MaxRedirects)
                    {
                        return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Too many redirects while resolving Xiaoyuzhou episode.");
                    }
                    if (!IsAllowedHttpsRedirect(currentUri, resp.Headers.Location, out var nextUri) || nextUri is null)
                    {
                        return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Refused non-HTTPS or invalid redirect while resolving Xiaoyuzhou episode.");
                    }
                    currentUri = nextUri;
                    continue;
                }

                if (!resp.IsSuccessStatusCode)
                {
                    return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, $"Xiaoyuzhou page returned HTTP {(int)resp.StatusCode}.");
                }

                if (resp.Content.Headers.ContentLength is > MaxHtmlBytes)
                {
                    return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, $"Xiaoyuzhou page exceeds 1 MB limit ({resp.Content.Headers.ContentLength.Value} bytes).");
                }

                byte[]? bytes = await ReadCappedBytesAsync(resp.Content, MaxHtmlBytes, ct).ConfigureAwait(false);
                if (bytes is null)
                {
                    return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Xiaoyuzhou page exceeds 1 MB limit.");
                }

                string html = Encoding.UTF8.GetString(bytes);
                XiaoyuzhouEpisodeMeta meta = parseHtml(html);
                if (!StreamUrlResolver.ValidateStreamUrl(meta.AudioUrl, out var audioUri, out _)
                    || audioUri is null
                    || !string.Equals(audioUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                {
                    return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Xiaoyuzhou resolver returned an invalid or non-HTTPS audio URL.");
                }

                return new ResolvedStreamResult(
                    Ok: true,
                    StreamUrl: audioUri.AbsoluteUri,
                    OriginalUrl: initialUri.AbsoluteUri,
                    Title: string.IsNullOrWhiteSpace(meta.Title) ? null : meta.Title.Trim(),
                    ThumbnailUrl: string.IsNullOrWhiteSpace(meta.ImageUrl) ? null : meta.ImageUrl.Trim(),
                    DurationSeconds: null,
                    UsedYtDlp: false,
                    Error: null);
            }

            return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, "Failed to resolve Xiaoyuzhou episode.");
        }
        catch (CoreKernelException ex)
        {
            return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, ex.Message);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            return new ResolvedStreamResult(false, null, rawUrl, null, null, null, false, $"Failed to fetch Xiaoyuzhou episode: {ex.Message}");
        }
    }

    private static bool IsRedirectStatus(HttpStatusCode code) =>
        code is HttpStatusCode.MovedPermanently
            or HttpStatusCode.Found
            or HttpStatusCode.SeeOther
            or HttpStatusCode.TemporaryRedirect
            or HttpStatusCode.PermanentRedirect;

    private static async Task<byte[]?> ReadCappedBytesAsync(HttpContent content, int maxBytes, CancellationToken ct)
    {
        await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var ms = new MemoryStream();
        byte[] buffer = new byte[16 * 1024];
        int total = 0;
        while (true)
        {
            int read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false);
            if (read == 0)
            {
                return ms.ToArray();
            }
            total += read;
            if (total > maxBytes)
            {
                return null;
            }
            ms.Write(buffer, 0, read);
        }
    }
}
