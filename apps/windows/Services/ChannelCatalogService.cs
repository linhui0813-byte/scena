using System.Text.Json;
using Scena.Windows.Models;

namespace Scena.Windows.Services;

/// <summary>
/// Loads Scena's built-in channels (Netflix, Prime Video) plus all 29 bundled declarative
/// <c>plugins/streaming/channels/*/plugin.json</c> manifests validated through Rust core.
/// </summary>
public sealed class ChannelCatalogService
{
    public const string NetflixId = "com.scenaplayer.plugin.netflix";
    public const string PrimeVideoId = "com.scenaplayer.plugin.primevideo";

    private readonly CoreKernelService _kernel;
    private readonly List<ChannelInfo> _channels = [];

    public IReadOnlyList<ChannelInfo> Channels => _channels;
    public List<string> LoadErrors { get; } = [];
    public string? PluginsDirectory { get; private set; }

    public ChannelCatalogService(CoreKernelService kernel)
    {
        _kernel = kernel;
    }

    public static string DefaultUserPluginsDirectory =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Scena",
            "Plugins");

    public void LoadCatalog(
        string? explicitPluginsDir = null,
        string? explicitUserPluginsDir = null,
        IReadOnlyList<WebChannelDescriptor>? customChannels = null)
    {
        _channels.Clear();
        LoadErrors.Clear();

        if (!_kernel.IsAvailable)
        {
            LoadErrors.Add(_kernel.UnavailableReason
                ?? "Native Rust core DLL is unavailable; refusing to load unvalidated channel manifests.");
            return;
        }

        RegisterBuiltIn(BuildNetflixDescriptor(), "netflix", "Built-in cinema streaming channel (PlayReady / Widevine isolated).");
        RegisterBuiltIn(BuildPrimeVideoDescriptor(), "primevideo", "Built-in cinema streaming channel with regional Amazon presets.");

        var candidateDirs = new List<string>();
        PluginsDirectory = explicitPluginsDir ?? LocatePluginsDirectory();
        if (PluginsDirectory is not null && Directory.Exists(PluginsDirectory))
        {
            candidateDirs.Add(PluginsDirectory);
        }

        // Also scan %LOCALAPPDATA%\Scena\Plugins (default Windows install target for plugins/*/scripts/install.sh).
        string? userDir = explicitUserPluginsDir
            ?? (explicitPluginsDir is null ? DefaultUserPluginsDirectory : null);
        if (!string.IsNullOrWhiteSpace(userDir) && Directory.Exists(userDir))
        {
            if (PluginsDirectory is null)
            {
                PluginsDirectory = userDir;
            }
            if (!candidateDirs.Contains(userDir, StringComparer.OrdinalIgnoreCase))
            {
                candidateDirs.Add(userDir);
            }
        }

        if (candidateDirs.Count == 0)
        {
            LoadErrors.Add("Bundled plugins/streaming/channels directory was not found.");
        }
        else
        {
            foreach (string rootDir in candidateDirs)
            {
                LoadManifestsFromDirectory(rootDir);
            }
        }

        if (customChannels is { Count: > 0 })
        {
            foreach (var rawCustom in customChannels)
            {
                RegisterCustom(rawCustom);
            }
        }
    }

    private void RegisterCustom(WebChannelDescriptor raw)
    {
        try
        {
            var descriptor = _kernel.ValidateDescriptor(raw);
            if (FindByPluginId(descriptor.Id) is { IsBuiltIn: true })
            {
                return;
            }
            string slug = MakeSlugFromId(descriptor.Id, descriptor.Name);
            string uuid = _kernel.DeterministicUUID(descriptor.Id);
            string category = ResolveCategory(descriptor);
            var section = ResolveSection(category);
            var re = descriptor.RecentlyEnjoyed;
            var info = new ChannelInfo
            {
                Slug = slug,
                Summary = "Custom user channel",
                DataStoreUuid = uuid,
                IsBuiltIn = false,
                IsCustom = true,
                Section = section,
                Category = category,
                MediaKind = re?.MediaKind ?? "video",
                CoverAspect = re?.CoverAspect ?? "landscape",
                DrmProtected = re?.DrmProtected ?? false,
                Glyph = ResolveGlyph(section, slug),
                Descriptor = descriptor,
            };
            var existing = FindByPluginId(descriptor.Id);
            if (existing is not null)
            {
                int idx = _channels.IndexOf(existing);
                if (idx >= 0) _channels[idx] = info;
            }
            else
            {
                _channels.Add(info);
            }
        }
        catch (Exception ex)
        {
            LoadErrors.Add($"Failed to load custom channel '{raw.Id}': {ex.Message}");
        }
    }

    private static string MakeSlugFromId(string id, string name)
    {
        string raw = id.Contains('.') ? id[(id.LastIndexOf('.') + 1)..] : (string.IsNullOrWhiteSpace(name) ? id : name);
        var chars = raw.Trim().ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) || c == '-' ? c : '-').ToArray();
        string s = new string(chars).Trim('-');
        return string.IsNullOrEmpty(s) ? "custom" : s;
    }

    private void LoadManifestsFromDirectory(string directory)
    {
        foreach (string dir in Directory.GetDirectories(directory).OrderBy(d => d, StringComparer.OrdinalIgnoreCase))
        {
            string manifestPath = Path.Combine(dir, "plugin.json");
            if (!File.Exists(manifestPath))
            {
                continue;
            }

            string slug = Path.GetFileName(dir);
            try
            {
                string rawJson = File.ReadAllText(manifestPath);
                using var doc = JsonDocument.Parse(rawJson);
                string summary = doc.RootElement.TryGetProperty("summary", out var sumEl)
                    ? sumEl.GetString() ?? string.Empty
                    : string.Empty;

                WebChannelDescriptor descriptor = _kernel.ValidateManifest(rawJson);
                var existing = FindByPluginId(descriptor.Id);
                if (existing is not null && existing.IsBuiltIn)
                {
                    continue;
                }

                string uuid = _kernel.DeterministicUUID(descriptor.Id);
                string category = ResolveCategory(descriptor);
                var section = ResolveSection(category);
                var re = descriptor.RecentlyEnjoyed;

                var info = new ChannelInfo
                {
                    Slug = slug,
                    Summary = summary,
                    DataStoreUuid = uuid,
                    ManifestPath = manifestPath,
                    IsBuiltIn = false,
                    Section = section,
                    Category = category,
                    MediaKind = re?.MediaKind ?? (section == ChannelSection.Reading ? "book" : section == ChannelSection.Listening ? "music" : "video"),
                    CoverAspect = re?.CoverAspect ?? (section == ChannelSection.Reading ? "poster" : section == ChannelSection.Listening ? "square" : "landscape"),
                    DrmProtected = re?.DrmProtected ?? false,
                    Glyph = ResolveGlyph(section, slug),
                    Descriptor = descriptor,
                };

                if (existing is not null)
                {
                    int idx = _channels.IndexOf(existing);
                    if (idx >= 0)
                    {
                        _channels[idx] = info;
                    }
                }
                else
                {
                    _channels.Add(info);
                }
            }
            catch (Exception ex)
            {
                LoadErrors.Add($"Failed to validate channel '{slug}': {ex.Message}");
            }
        }
    }

    public ChannelInfo? FindBySlug(string slug) =>
        _channels.FirstOrDefault(c => string.Equals(c.Slug, slug, StringComparison.OrdinalIgnoreCase));

    public ChannelInfo? FindByPluginId(string pluginId) =>
        _channels.FirstOrDefault(c => string.Equals(c.PluginId, pluginId, StringComparison.OrdinalIgnoreCase));

    public static string? LocatePluginsDirectory()
    {
        var roots = new[]
        {
            AppContext.BaseDirectory,
            Directory.GetCurrentDirectory(),
        };

        foreach (string start in roots)
        {
            DirectoryInfo? current = new(start);
            for (int depth = 0; depth < 10 && current is not null; depth++)
            {
                string candidate = Path.Combine(current.FullName, "plugins", "streaming", "channels");
                if (Directory.Exists(candidate))
                {
                    return candidate;
                }
                current = current.Parent;
            }
        }

        return null;
    }

    private void RegisterBuiltIn(WebChannelDescriptor raw, string slug, string summary)
    {
        WebChannelDescriptor validated = _kernel.ValidateDescriptor(raw);
        string uuid = _kernel.DeterministicUUID(validated.Id);

        _channels.Add(new ChannelInfo
        {
            Slug = slug,
            Summary = summary,
            DataStoreUuid = uuid,
            IsBuiltIn = true,
            Section = ChannelSection.Watching,
            Category = "international",
            MediaKind = validated.RecentlyEnjoyed?.MediaKind ?? "movie_or_tv",
            CoverAspect = validated.RecentlyEnjoyed?.CoverAspect ?? "poster",
            DrmProtected = validated.RecentlyEnjoyed?.DrmProtected ?? true,
            Glyph = ResolveGlyph(ChannelSection.Watching, slug),
            Descriptor = validated,
        });
    }

    private static WebChannelDescriptor BuildNetflixDescriptor() => new()
    {
        Id = NetflixId,
        Name = "Netflix",
        SystemImage = "film.stack",
        HomeURL = "https://www.netflix.com/browse",
        AllowedHosts =
        [
            "netflix.com",
            "nflxvideo.net",
            "nflxext.com",
            "nflximg.net",
            "nflxso.net",
        ],
        AuthHosts =
        [
            "netflix.com",
            "help.netflix.com",
            "account.netflix.com",
        ],
        HistoryPatterns = ["/watch/"],
        Category = "international",
        RecentlyEnjoyed = new WebChannelRecentlyEnjoyedConfig
        {
            MediaKind = "movie_or_tv",
            CoverAspect = "poster",
            DrmProtected = true,
            CoverStrategies = ["jsonLD", "ogImage", "catalogEnrich"],
            DomSelectors = new WebChannelDOMSelectors
            {
                Title = ["[data-uia=\"video-title\"] h4", "[data-uia=\"video-title\"]"],
                Subtitle = ["[data-uia=\"video-title\"] span"],
            },
            Enrichment = "imdb",
        },
    };

    private static WebChannelDescriptor BuildPrimeVideoDescriptor() => new()
    {
        Id = PrimeVideoId,
        Name = "Prime Video",
        SystemImage = "tv",
        HomeURL = "https://www.primevideo.com/",
        AllowedHosts =
        [
            "primevideo.com",
            "amazonvideo.com",
            "media-amazon.com",
            "ssl-images-amazon.com",
            "aiv-cdn.net",
            "aiv-delivery.net",
        ],
        AuthHosts =
        [
            "amazon.com",
            "amazon.co.jp",
            "amazon.co.uk",
            "amazon.de",
            "signin.aws.amazon.com",
            "ap.amazon.com",
        ],
        RegionPresets =
        [
            new() { Id = "global", Label = "Global (primevideo.com)", HomeURL = "https://www.primevideo.com/", AllowedHosts = ["primevideo.com"] },
            new() { Id = "us", Label = "United States (amazon.com)", HomeURL = "https://www.amazon.com/gp/video", AllowedHosts = ["amazon.com"] },
            new() { Id = "jp", Label = "Japan (amazon.co.jp)", HomeURL = "https://www.amazon.co.jp/gp/video", AllowedHosts = ["amazon.co.jp"] },
            new() { Id = "uk", Label = "United Kingdom (amazon.co.uk)", HomeURL = "https://www.amazon.co.uk/gp/video", AllowedHosts = ["amazon.co.uk"] },
            new() { Id = "de", Label = "Germany (amazon.de)", HomeURL = "https://www.amazon.de/gp/video", AllowedHosts = ["amazon.de"] },
        ],
        DefaultRegionID = "global",
        HistoryPatterns = ["/detail/", "/gp/video/detail/"],
        Category = "international",
        RecentlyEnjoyed = new WebChannelRecentlyEnjoyedConfig
        {
            MediaKind = "movie_or_tv",
            CoverAspect = "poster",
            DrmProtected = true,
            CoverStrategies = ["jsonLD", "ogImage", "catalogEnrich"],
            DomSelectors = new WebChannelDOMSelectors
            {
                Title = [".atvwebplayersdk-title-text"],
            },
            Enrichment = "imdb",
        },
    };

    private static string ResolveCategory(WebChannelDescriptor desc)
    {
        if (!string.IsNullOrWhiteSpace(desc.Category))
        {
            return desc.Category.Trim().ToLowerInvariant();
        }

        string id = desc.Id.ToLowerInvariant();
        string home = desc.HomeURL.ToLowerInvariant();
        string[] musicKeys = ["spotify", "music", "podcasts", "audible", "netease", "qqmusic", "ximalaya", "soundcloud"];
        if (musicKeys.Any(k => id.Contains(k, StringComparison.Ordinal) || home.Contains(k, StringComparison.Ordinal)))
        {
            return "music";
        }
        string[] readingKeys = ["weread", "kindle", "read.amazon."];
        if (readingKeys.Any(k => id.Contains(k, StringComparison.Ordinal) || home.Contains(k, StringComparison.Ordinal)))
        {
            return "reading";
        }
        string[] cnKeys = ["bilibili", "douyin", "iqiyi", "mgtv", "migu", "mini4k", "tencent", "xigua", "youku"];
        if (cnKeys.Any(k => id.Contains(k, StringComparison.Ordinal) || home.Contains(k, StringComparison.Ordinal)))
        {
            return "cn";
        }
        return "international";
    }

    private static ChannelSection ResolveSection(string category) => category switch
    {
        "music" => ChannelSection.Listening,
        "reading" => ChannelSection.Reading,
        _ => ChannelSection.Watching,
    };

    private static string ResolveGlyph(ChannelSection section, string slug) => section switch
    {
        ChannelSection.Reading => "\uE736",
        ChannelSection.Listening when slug.Contains("podcast", StringComparison.OrdinalIgnoreCase) || slug.Contains("ximalaya", StringComparison.OrdinalIgnoreCase) => "\uE720",
        ChannelSection.Listening => "\uE8D6",
        _ when slug.Contains("netflix", StringComparison.OrdinalIgnoreCase) || slug.Contains("imdb", StringComparison.OrdinalIgnoreCase) => "\uE8B2",
        _ => "\uE7F4",
    };
}
