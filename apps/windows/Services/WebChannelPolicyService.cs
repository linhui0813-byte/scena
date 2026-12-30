using Scena.Windows.Models;

namespace Scena.Windows.Services;

public enum WebChannelProfileMode
{
    SharedDefault = 0,
    SharedSecret = 1,
    Isolated = 2,
}

/// <summary>
/// Pure WinUI-free policy helpers for Unified Shared Profiles, auth popup routing,
/// cross-plugin link dispatch, and host-scoped session clearing.
/// Mirrors macOS Wave A (#3613) semantics across Windows WebView2 sessions.
/// </summary>
public static class WebChannelPolicyService
{
    public const string SharedDefaultProfileFolder = "Default";
    public const string SharedSecretProfileFolder = "Secret";

    /// <summary>
    /// Explicit approved identity-provider hosts permitted to open inside an OAuth/SSO popup
    /// even when not listed in a channel's primary domains.
    /// Never add consumer content hosts (e.g. open.spotify.com) here.
    /// </summary>
    public static readonly HashSet<string> CommonAuthHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "accounts.google.com",
        "accounts.youtube.com",
        "apis.google.com",
        "oauth2.googleapis.com",
        "gds.google.com",
        "consent.google.com",
        "myaccount.google.com",
        "appleid.apple.com",
        "idmsa.apple.com",
        "open.weixin.qq.com",
        "open.work.weixin.qq.com",
        "login.weixin.qq.com",
        "open.douyin.com",
        "open.weibo.com",
        "graph.qq.com",
        "xui.ptlogin2.qq.com",
        "ptlogin2.qq.com",
        "ssl.ptlogin2.qq.com",
    };

    private static readonly string[] AuthHostPrefixes =
    [
        "signin.", "ap.", "account.", "accounts.", "auth.", "login.",
        "passport.", "id.", "oauth.", "ptlogin2.", "xui.",
        "sso.", "secure.",
    ];

    private static readonly string[] AuthPathTokens =
    [
        "/signin", "/login", "/ap/signin", "/auth", "/oauth", "/sso",
        "/register", "/qrconnect", "/xlogin", "/connect",
    ];

    /// <summary>
    /// Broad parent/shared apexes and multi-tenant CDNs that must NEVER be cleared by a single
    /// channel's host-scoped sign-out and must NEVER claim ownership in cross-plugin link routing.
    /// </summary>
    private static readonly HashSet<string> BroadSharedHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "cloudfront.net",
        "akamaized.net",
        "myqcloud.com",
        "amazonaws.com",
        "googleusercontent.com",
        "googleapis.com",
        "gstatic.com",
        "google.com",
        "youtube.com",
        "apple.com",
        "qq.com",
        "amazon.com",
        "amazon.co.uk",
        "amazon.co.jp",
        "amazon.de",
        "amazon.ca",
        "amazon.com.au",
    };

    private static readonly HashSet<string> KnownResourceCdnHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "media-amazon.com",
        "ssl-images-amazon.com",
        "ytimg.com",
        "googlevideo.com",
        "nflxvideo.net",
        "nflximg.net",
        "nflxext.com",
        "nflxso.net",
        "aiv-cdn.net",
        "aiv-delivery.net",
        "fbcdn.net",
        "cdninstagram.com",
        "bilivideo.com",
        "hdslb.com",
        "gtimg.cn",
        "qpic.cn",
        "iqiyipic.com",
    };

    public static WebChannelProfileMode ResolveProfileMode(bool isSecret, bool useIsolatedProfile)
    {
        if (useIsolatedProfile)
        {
            return WebChannelProfileMode.Isolated;
        }
        if (isSecret)
        {
            return WebChannelProfileMode.SharedSecret;
        }
        return WebChannelProfileMode.SharedDefault;
    }

    public static string ResolveProfileFolder(ChannelInfo channel, bool isSecret, bool useIsolatedProfile) =>
        ResolveProfileMode(isSecret, useIsolatedProfile) switch
        {
            WebChannelProfileMode.Isolated => string.IsNullOrWhiteSpace(channel.DataStoreUuid)
                ? SanitizeFolderSegment(channel.Slug)
                : SanitizeFolderSegment(channel.DataStoreUuid),
            WebChannelProfileMode.SharedSecret => SharedSecretProfileFolder,
            _ => SharedDefaultProfileFolder,
        };

    public static string FormatProfileBadge(ChannelInfo channel, bool isSecret, bool useIsolatedProfile)
    {
        bool zh = LocalizedStrings.IsChinese;
        if (channel.DrmProtected)
        {
            return ResolveProfileMode(isSecret, useIsolatedProfile) switch
            {
                WebChannelProfileMode.Isolated => LocalizedStrings.Get("webChannel_drmIsolatedBadge", zh ? "DRM · 隔离" : "DRM · Isolated"),
                WebChannelProfileMode.SharedSecret => zh ? "DRM · 私密" : "DRM · Secret",
                _ => zh ? "DRM · 共享" : "DRM · Shared",
            };
        }
        return ResolveProfileMode(isSecret, useIsolatedProfile) switch
        {
            WebChannelProfileMode.Isolated => $"{LocalizedStrings.Get("webChannel_profileIsolatedBadge", zh ? "隔离" : "Isolated")} · {(channel.DataStoreUuid.Length >= 8 ? channel.DataStoreUuid[..8] : channel.DataStoreUuid)}",
            WebChannelProfileMode.SharedSecret => LocalizedStrings.Get("webChannel_profileSharedSecret", zh ? "私密配置文件" : "Secret Profile"),
            _ => LocalizedStrings.Get("webChannel_sharedProfileShort", zh ? "共享配置文件" : "Shared Profile"),
        };
    }

    public static bool DetectLegacyPerChannelProfiles(
        string webChannelsRootPath,
        IEnumerable<ChannelInfo> channels,
        ISet<string>? isolatedPluginIds = null)
    {
        if (string.IsNullOrWhiteSpace(webChannelsRootPath) || !Directory.Exists(webChannelsRootPath))
        {
            return false;
        }

        var legacyFolders = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var ch in channels)
        {
            if (isolatedPluginIds is not null && isolatedPluginIds.Contains(ch.PluginId))
            {
                continue;
            }
            if (!string.IsNullOrWhiteSpace(ch.DataStoreUuid))
            {
                legacyFolders.Add(ch.DataStoreUuid.Trim());
            }
            if (!string.IsNullOrWhiteSpace(ch.Slug))
            {
                legacyFolders.Add(ch.Slug.Trim());
            }
        }

        try
        {
            foreach (string dir in Directory.EnumerateDirectories(webChannelsRootPath))
            {
                string name = Path.GetFileName(dir);
                if (string.Equals(name, SharedDefaultProfileFolder, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(name, SharedSecretProfileFolder, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                if (legacyFolders.Contains(name))
                {
                    return true;
                }
            }
        }
        catch
        {
            return false;
        }

        return false;
    }

    /// <summary>
    /// Exact-host check against approved third-party identity providers (never bare prefixes like <c>open.</c>).
    /// Safe to use as an explicit popup allowlist when the kernel does not list the SSO host.
    /// </summary>
    public static bool IsApprovedIdentityProvider(string? rawUri)
    {
        if (string.IsNullOrWhiteSpace(rawUri)
            || !Uri.TryCreate(rawUri.Trim(), UriKind.Absolute, out var uri)
            || !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        string host = NormalizeHost(uri.Host);
        return !string.IsNullOrEmpty(host) && CommonAuthHosts.Contains(host);
    }

    /// <summary>
    /// Classifies HTTPS URLs that match auth hosts, SSO subdomains (excluding bare <c>open.</c>), or auth paths.
    /// Does NOT include <c>about:blank</c> by itself and must NEVER override a rejected kernel navigation decision.
    /// </summary>
    public static bool IsAuthPopupUri(string? rawUri, WebChannelDescriptor? descriptor = null)
    {
        if (string.IsNullOrWhiteSpace(rawUri))
        {
            return false;
        }

        string trimmed = rawUri.Trim();
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)
            || !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        string host = NormalizeHost(uri.Host);
        if (string.IsNullOrEmpty(host))
        {
            return false;
        }

        if (CommonAuthHosts.Contains(host))
        {
            return true;
        }

        if (descriptor is not null)
        {
            foreach (string authHost in descriptor.AuthHosts)
            {
                if (HostMatches(host, authHost))
                {
                    return true;
                }
            }
        }

        if (AuthHostPrefixes.Any(prefix => host.StartsWith(prefix, StringComparison.Ordinal)))
        {
            return true;
        }

        string path = uri.AbsolutePath.ToLowerInvariant();
        return AuthPathTokens.Any(token => path.Contains(token, StringComparison.Ordinal));
    }

    /// <summary>
    /// Determines whether a child popup window request may open.
    /// Strictly admits <c>about:blank</c> bootstrap, kernel-allowed URLs, or exact approved identity providers.
    /// Never lets broad prefix heuristics override a rejected kernel decision.
    /// </summary>
    public static bool CanOpenPopup(string? rawUri, bool kernelAllowed)
    {
        if (string.IsNullOrWhiteSpace(rawUri))
        {
            return false;
        }
        if (string.Equals(rawUri.Trim(), "about:blank", StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }
        return kernelAllowed || IsApprovedIdentityProvider(rawUri);
    }

    /// <summary>
    /// Finds an enabled, non-secret Scena channel that owns the given HTTPS URL based strictly on
    /// primary link hosts (<c>homeURL</c> and <c>regionPresets[].homeURL</c>), never resource CDNs or broad apexes.
    /// </summary>
    public static ChannelInfo? FindCrossPluginTarget(
        string? rawUrl,
        string sourcePluginId,
        IReadOnlyList<ChannelInfo> channels,
        Func<string, bool> isChannelEnabled,
        Func<string, bool>? isChannelSecret = null)
    {
        if (string.IsNullOrWhiteSpace(rawUrl)
            || !Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out var uri)
            || !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        string host = NormalizeHost(uri.Host);
        if (string.IsNullOrEmpty(host) || IsExcludedResourceHost(host))
        {
            return null;
        }

        ChannelInfo? bestChannel = null;
        int bestMatchScore = 0;

        foreach (var ch in channels)
        {
            if (string.Equals(ch.PluginId, sourcePluginId, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            if (!isChannelEnabled(ch.PluginId))
            {
                continue;
            }
            if (isChannelSecret?.Invoke(ch.PluginId) == true)
            {
                continue;
            }

            foreach (string candidate in GetPrimaryRoutingHosts(ch.Descriptor))
            {
                string norm = NormalizeHost(candidate);
                if (string.IsNullOrEmpty(norm) || BroadSharedHosts.Contains(norm) || IsExcludedResourceHost(norm))
                {
                    continue;
                }
                if (HostMatches(host, norm))
                {
                    int score = norm.Length * 10 + (string.Equals(host, norm, StringComparison.Ordinal) ? 5 : 0);
                    if (score > bestMatchScore)
                    {
                        bestMatchScore = score;
                        bestChannel = ch;
                    }
                }
            }
        }

        return bestChannel;
    }

    /// <summary>
    /// Returns true strictly for cookies belonging to a channel's own non-shared primary domains.
    /// NEVER matches parent/shared apex cookies (e.g. <c>.amazon.com</c> for <c>read.amazon.com</c>,
    /// <c>.qq.com</c> for <c>y.qq.com</c>, <c>.google.com</c>, <c>.youtube.com</c>, or <c>.apple.com</c>).
    /// </summary>
    public static bool BelongsToChannelDomains(string? cookieDomain, ChannelInfo channel)
    {
        string normCookie = NormalizeHost(cookieDomain);
        if (string.IsNullOrEmpty(normCookie))
        {
            return false;
        }

        if (BroadSharedHosts.Contains(normCookie)
            || CommonAuthHosts.Contains(normCookie)
            || IsExcludedResourceHost(normCookie))
        {
            return false;
        }

        // Also reject explicit auth hosts configured on the channel unless equal to home host.
        var primaryHosts = GetPrimaryRoutingHosts(channel.Descriptor).ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (primaryHosts.Count == 0)
        {
            return false;
        }

        foreach (string authHost in channel.Descriptor.AuthHosts)
        {
            string normAuth = NormalizeHost(authHost);
            if (!string.IsNullOrEmpty(normAuth)
                && string.Equals(normCookie, normAuth, StringComparison.OrdinalIgnoreCase)
                && !primaryHosts.Contains(StripWwwPrefix(normAuth)))
            {
                return false;
            }
        }

        // Forward match ONLY (cookie domain must equal or be a subdomain of the channel's own primary host).
        foreach (string normOwn in primaryHosts)
        {
            if (BroadSharedHosts.Contains(normOwn) || IsExcludedResourceHost(normOwn))
            {
                continue;
            }
            if (HostMatches(normCookie, normOwn))
            {
                return true;
            }
        }

        return false;
    }

    private static bool IsExcludedResourceHost(string host)
    {
        foreach (string cdn in KnownResourceCdnHosts)
        {
            if (HostMatches(host, cdn))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>
    /// Aligned with Rust <c>primary_link_hosts</c>: derives ownership strictly from <c>homeURL</c>
    /// and <c>regionPresets[].homeURL</c> (stripping leading <c>www.</c>), never resource CDNs or auth hosts.
    /// </summary>
    public static IEnumerable<string> GetPrimaryRoutingHosts(WebChannelDescriptor descriptor)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        if (TryExtractPrimaryHost(descriptor.HomeURL, out string homeHost) && seen.Add(homeHost))
        {
            yield return homeHost;
        }

        foreach (var preset in descriptor.RegionPresets)
        {
            if (TryExtractPrimaryHost(preset.HomeURL, out string presetHost) && seen.Add(presetHost))
            {
                yield return presetHost;
            }
        }
    }

    private static bool TryExtractPrimaryHost(string? rawUrl, out string host)
    {
        host = string.Empty;
        if (string.IsNullOrWhiteSpace(rawUrl)
            || !Uri.TryCreate(rawUrl.Trim(), UriKind.Absolute, out var uri)
            || !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        string rawHost = NormalizeHost(uri.Host);
        if (string.IsNullOrEmpty(rawHost) || CommonAuthHosts.Contains(rawHost) || IsExcludedResourceHost(rawHost))
        {
            return false;
        }

        string stripped = StripWwwPrefix(rawHost);
        if (!string.IsNullOrEmpty(stripped)
            && !BroadSharedHosts.Contains(stripped)
            && !CommonAuthHosts.Contains(stripped)
            && !IsExcludedResourceHost(stripped))
        {
            host = stripped;
            return true;
        }

        // Preserve exact www. host (e.g. www.youtube.com) when the bare apex (youtube.com) is shared
        // so YouTube stays routable and sign-out-able without ever touching music.youtube.com or .youtube.com.
        if (!BroadSharedHosts.Contains(rawHost))
        {
            host = rawHost;
            return true;
        }

        return false;
    }

    private static string StripWwwPrefix(string host)
    {
        string norm = NormalizeHost(host);
        return norm.StartsWith("www.", StringComparison.Ordinal) ? norm[4..] : norm;
    }

    public static bool HostMatches(string host, string pattern)
    {
        string h = NormalizeHost(host);
        string p = NormalizeHost(pattern);
        if (string.IsNullOrEmpty(h) || string.IsNullOrEmpty(p))
        {
            return false;
        }
        return string.Equals(h, p, StringComparison.Ordinal)
            || h.EndsWith("." + p, StringComparison.Ordinal);
    }

    private static string NormalizeHost(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return string.Empty;
        }
        return raw.Trim().TrimStart('.').TrimEnd('.').ToLowerInvariant();
    }

    private static string SanitizeFolderSegment(string raw)
    {
        string trimmed = raw.Trim();
        var invalid = Path.GetInvalidFileNameChars();
        var chars = trimmed.Select(c => invalid.Contains(c) ? '_' : c).ToArray();
        string cleaned = new(chars);
        return string.IsNullOrWhiteSpace(cleaned) ? SharedDefaultProfileFolder : cleaned;
    }
}
