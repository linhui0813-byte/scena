using System.Text.Json.Serialization;

namespace Scena.Windows.Models;

public sealed class WebChannelCoverURLTemplate
{
    [JsonPropertyName("urlRegex")]
    public string UrlRegex { get; set; } = string.Empty;

    [JsonPropertyName("template")]
    public string Template { get; set; } = string.Empty;
}

public sealed class WebChannelDOMSelectors
{
    [JsonPropertyName("title")]
    public List<string> Title { get; set; } = [];

    [JsonPropertyName("subtitle")]
    public List<string> Subtitle { get; set; } = [];

    [JsonPropertyName("coverImage")]
    public List<string> CoverImage { get; set; } = [];
}

public sealed class WebChannelRecentlyEnjoyedConfig
{
    [JsonPropertyName("mediaKind")]
    public string MediaKind { get; set; } = "video";

    [JsonPropertyName("coverAspect")]
    public string CoverAspect { get; set; } = "landscape";

    [JsonPropertyName("drmProtected")]
    public bool DrmProtected { get; set; }

    [JsonPropertyName("coverStrategies")]
    public List<string> CoverStrategies { get; set; } = ["ogImage"];

    [JsonPropertyName("coverURLTemplates")]
    public List<WebChannelCoverURLTemplate> CoverURLTemplates { get; set; } = [];

    [JsonPropertyName("domSelectors")]
    public WebChannelDOMSelectors DomSelectors { get; set; } = new();

    [JsonPropertyName("carryCoverAcrossRoutes")]
    public bool CarryCoverAcrossRoutes { get; set; }

    [JsonPropertyName("refererPolicy")]
    public string RefererPolicy { get; set; } = "none";

    [JsonPropertyName("enrichment")]
    public string Enrichment { get; set; } = "none";
}

public sealed class WebChannelRegionPreset
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("label")]
    public string Label { get; set; } = string.Empty;

    [JsonPropertyName("homeURL")]
    public string HomeURL { get; set; } = string.Empty;

    [JsonPropertyName("allowedHosts")]
    public List<string> AllowedHosts { get; set; } = [];
}

public sealed class WebChannelDescriptor
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("systemImage")]
    public string SystemImage { get; set; } = "play.tv";

    [JsonPropertyName("homeURL")]
    public string HomeURL { get; set; } = string.Empty;

    [JsonPropertyName("allowedHosts")]
    public List<string> AllowedHosts { get; set; } = [];

    [JsonPropertyName("authHosts")]
    public List<string> AuthHosts { get; set; } = [];

    [JsonPropertyName("regionPresets")]
    public List<WebChannelRegionPreset> RegionPresets { get; set; } = [];

    [JsonPropertyName("defaultRegionID")]
    public string? DefaultRegionID { get; set; }

    [JsonPropertyName("userAgent")]
    public string? UserAgent { get; set; }

    [JsonPropertyName("isolatedDataStoreID")]
    public string? IsolatedDataStoreID { get; set; }

    [JsonPropertyName("userScriptPath")]
    public string? UserScriptPath { get; set; }

    [JsonPropertyName("customCSSPath")]
    public string? CustomCSSPath { get; set; }

    [JsonPropertyName("historyPatterns")]
    public List<string> HistoryPatterns { get; set; } = [];

    [JsonPropertyName("category")]
    public string? Category { get; set; }

    [JsonPropertyName("recentlyEnjoyed")]
    public WebChannelRecentlyEnjoyedConfig? RecentlyEnjoyed { get; set; }
}

public sealed class NavigationDecisionResult
{
    [JsonPropertyName("decision")]
    public string Decision { get; set; } = "block";

    [JsonPropertyName("reason")]
    public string? Reason { get; set; }

    [JsonIgnore]
    public bool IsAllowed => string.Equals(Decision, "allow", StringComparison.OrdinalIgnoreCase);

    [JsonIgnore]
    public bool ShouldOpenExternally => string.Equals(Decision, "openExternally", StringComparison.OrdinalIgnoreCase);
}

public sealed class ParsedWatchItem
{
    [JsonPropertyName("pluginID")]
    public string PluginID { get; set; } = string.Empty;

    [JsonPropertyName("contentID")]
    public string ContentID { get; set; } = string.Empty;

    [JsonPropertyName("canonicalURL")]
    public string CanonicalURL { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("subtitle")]
    public string? Subtitle { get; set; }

    [JsonPropertyName("channelName")]
    public string ChannelName { get; set; } = string.Empty;

    [JsonPropertyName("artworkURL")]
    public string? ArtworkURL { get; set; }

    [JsonPropertyName("artworkStrategy")]
    public string? ArtworkStrategy { get; set; }
}

public sealed class ResolvedCoverResult
{
    [JsonPropertyName("isKnownDRMHost")]
    public bool IsKnownDRMHost { get; set; }

    [JsonPropertyName("allowsWebViewSnapshot")]
    public bool AllowsWebViewSnapshot { get; set; }

    [JsonPropertyName("refererURL")]
    public string? RefererURL { get; set; }

    [JsonPropertyName("templateCoverURL")]
    public string? TemplateCoverURL { get; set; }
}

public sealed class WatchHistoryEntry
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("sourcePluginID")]
    public string SourcePluginID { get; set; } = string.Empty;

    [JsonPropertyName("sourceKind")]
    public string SourceKind { get; set; } = "webChannel";

    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("subtitle")]
    public string? Subtitle { get; set; }

    [JsonPropertyName("resumeTarget")]
    public string ResumeTarget { get; set; } = string.Empty;

    [JsonPropertyName("artworkPathOrURL")]
    public string? ArtworkPathOrURL { get; set; }

    [JsonPropertyName("coverAspect")]
    public string? CoverAspect { get; set; }

    [JsonPropertyName("coverProvenance")]
    public string? CoverProvenance { get; set; }

    [JsonPropertyName("positionSeconds")]
    public double? PositionSeconds { get; set; }

    [JsonPropertyName("durationSeconds")]
    public double? DurationSeconds { get; set; }

    [JsonPropertyName("lastWatchedAt")]
    public string LastWatchedAt { get; set; } = DateTimeOffset.UtcNow.ToString("O");

    [JsonPropertyName("playCount")]
    public long PlayCount { get; set; } = 1;

    [JsonPropertyName("isCompleted")]
    public bool IsCompleted { get; set; }
}

public sealed class WatchHistoryDocument
{
    [JsonPropertyName("schemaVersion")]
    public int SchemaVersion { get; set; } = 1;

    [JsonPropertyName("isHistoryPaused")]
    public bool IsHistoryPaused { get; set; }

    [JsonPropertyName("hiddenFolderPaths")]
    public List<string> HiddenFolderPaths { get; set; } = [];

    [JsonPropertyName("entries")]
    public List<WatchHistoryEntry> Entries { get; set; } = [];
}

public sealed class WatchHistoryLoadResult
{
    [JsonPropertyName("exists")]
    public bool Exists { get; set; }

    [JsonPropertyName("corrupt")]
    public bool Corrupt { get; set; }

    [JsonPropertyName("didMutate")]
    public bool DidMutate { get; set; }

    [JsonPropertyName("backupSucceeded")]
    public bool? BackupSucceeded { get; set; }

    [JsonPropertyName("backupPath")]
    public string? BackupPath { get; set; }

    [JsonPropertyName("error")]
    public string? Error { get; set; }

    [JsonPropertyName("purgedArtwork")]
    public List<string> PurgedArtwork { get; set; } = [];

    [JsonPropertyName("document")]
    public WatchHistoryDocument Document { get; set; } = new();
}

public sealed class CanonicalEntryIdResult
{
    [JsonPropertyName("entryId")]
    public string EntryId { get; set; } = string.Empty;

    [JsonPropertyName("canonicalPath")]
    public string? CanonicalPath { get; set; }
}

public sealed class HiddenPathResult
{
    [JsonPropertyName("hidden")]
    public bool Hidden { get; set; }

    [JsonPropertyName("matchedFolder")]
    public string? MatchedFolder { get; set; }
}

public sealed class CoverMergeResult
{
    [JsonPropertyName("accepted")]
    public bool Accepted { get; set; }

    [JsonPropertyName("artworkPathOrUrl")]
    public string? ArtworkPathOrUrl { get; set; }

    [JsonPropertyName("coverProvenance")]
    public string? CoverProvenance { get; set; }

    [JsonPropertyName("coverAspect")]
    public string? CoverAspect { get; set; }

    [JsonPropertyName("existingRank")]
    public int ExistingRank { get; set; }

    [JsonPropertyName("incomingRank")]
    public int IncomingRank { get; set; }
}

public sealed class ParsedMediaFilename
{
    [JsonPropertyName("kind")]
    public string Kind { get; set; } = "unknown";

    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("year")]
    public int? Year { get; set; }

    [JsonPropertyName("season")]
    public int? Season { get; set; }

    [JsonPropertyName("episode")]
    public int? Episode { get; set; }

    [JsonPropertyName("episodeEnd")]
    public int? EpisodeEnd { get; set; }

    [JsonPropertyName("episodeTitle")]
    public string? EpisodeTitle { get; set; }

    [JsonPropertyName("sourceTags")]
    public List<string> SourceTags { get; set; } = [];
}

public sealed class NFORatingEntry
{
    [JsonPropertyName("source")]
    public string Source { get; set; } = string.Empty;

    [JsonPropertyName("value")]
    public double Value { get; set; }

    [JsonPropertyName("votes")]
    public long? Votes { get; set; }

    [JsonPropertyName("isDefault")]
    public bool IsDefault { get; set; }
}

public sealed class NFOCastMember
{
    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("role")]
    public string? Role { get; set; }
}

public sealed class NFOMetadata
{
    [JsonPropertyName("rootKind")]
    public string RootKind { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string? Title { get; set; }

    [JsonPropertyName("originalTitle")]
    public string? OriginalTitle { get; set; }

    [JsonPropertyName("year")]
    public int? Year { get; set; }

    [JsonPropertyName("plot")]
    public string? Plot { get; set; }

    [JsonPropertyName("legacyRating")]
    public double? LegacyRating { get; set; }

    [JsonPropertyName("ratings")]
    public List<NFORatingEntry> Ratings { get; set; } = [];

    [JsonPropertyName("imdbID")]
    public string? ImdbID { get; set; }

    [JsonPropertyName("tmdbID")]
    public long? TmdbID { get; set; }

    [JsonPropertyName("doubanID")]
    public string? DoubanID { get; set; }

    [JsonPropertyName("genres")]
    public List<string> Genres { get; set; } = [];

    [JsonPropertyName("cast")]
    public List<NFOCastMember> Cast { get; set; } = [];

    [JsonPropertyName("season")]
    public int? Season { get; set; }

    [JsonPropertyName("episode")]
    public int? Episode { get; set; }

    [JsonPropertyName("runtimeMinutes")]
    public int? RuntimeMinutes { get; set; }

    [JsonPropertyName("thumbURLs")]
    public List<string> ThumbURLs { get; set; } = [];

    [JsonPropertyName("fanartURLs")]
    public List<string> FanartURLs { get; set; } = [];
}

public sealed class IMDbRatingRecord
{
    [JsonPropertyName("tconst")]
    public string Tconst { get; set; } = string.Empty;

    [JsonPropertyName("rating")]
    public double Rating { get; set; }

    [JsonPropertyName("votes")]
    public long Votes { get; set; }
}

public sealed class IMDbLookupResult
{
    [JsonPropertyName("found")]
    public bool Found { get; set; }

    [JsonPropertyName("record")]
    public IMDbRatingRecord? Record { get; set; }
}

public sealed class IMDbStatusResult
{
    [JsonPropertyName("exists")]
    public bool Exists { get; set; }

    [JsonPropertyName("dbPath")]
    public string DbPath { get; set; } = string.Empty;

    [JsonPropertyName("rowCount")]
    public long RowCount { get; set; }

    [JsonPropertyName("runDate")]
    public string? RunDate { get; set; }

    [JsonPropertyName("etag")]
    public string? Etag { get; set; }

    [JsonPropertyName("lastModified")]
    public string? LastModified { get; set; }

    [JsonPropertyName("importedAt")]
    public string? ImportedAt { get; set; }

    [JsonPropertyName("lastCheckedAt")]
    public string? LastCheckedAt { get; set; }

    [JsonPropertyName("fileSizeBytes")]
    public long FileSizeBytes { get; set; }
}

public sealed class RatingsCacheOpenResult
{
    [JsonPropertyName("handleId")]
    public string? HandleId { get; set; }

    [JsonPropertyName("readOnlyNewerSchema")]
    public bool ReadOnlyNewerSchema { get; set; }

    [JsonPropertyName("userVersion")]
    public int UserVersion { get; set; }

    [JsonPropertyName("lastError")]
    public string? LastError { get; set; }
}

public sealed class UserPinRecord
{
    [JsonPropertyName("subjectKey")]
    public string SubjectKey { get; set; } = string.Empty;

    [JsonPropertyName("imdbId")]
    public string? ImdbId { get; set; }

    [JsonPropertyName("tmdbId")]
    public long? TmdbId { get; set; }

    [JsonPropertyName("tmdbType")]
    public string? TmdbType { get; set; }

    [JsonPropertyName("doubanId")]
    public string? DoubanId { get; set; }

    [JsonPropertyName("doubanScore")]
    public double? DoubanScore { get; set; }

    [JsonPropertyName("doubanVotes")]
    public long? DoubanVotes { get; set; }

    [JsonPropertyName("lockedAtEpoch")]
    public long LockedAtEpoch { get; set; }
}

public enum ChannelSection
{
    Watching,
    Listening,
    Reading,
}

public sealed class ChannelInfo
{
    public string Slug { get; init; } = string.Empty;
    public string PluginId => Descriptor.Id;
    public string Name => Descriptor.Name;
    public string Summary { get; init; } = string.Empty;
    public string DataStoreUuid { get; init; } = string.Empty;
    public string? ManifestPath { get; init; }
    public bool IsBuiltIn { get; init; }
    public bool IsCustom { get; init; }
    public ChannelSection Section { get; init; }
    public string Category { get; init; } = "custom";
    public string MediaKind { get; init; } = "video";
    public string CoverAspect { get; init; } = "landscape";
    public bool DrmProtected { get; init; }
    public string Glyph { get; init; } = "\uE7F4";
    public WebChannelDescriptor Descriptor { get; init; } = new();
}

public sealed class LocalMediaItem
{
    public string FilePath { get; init; } = string.Empty;
    public string FileName { get; init; } = string.Empty;
    public string DisplayTitle { get; init; } = string.Empty;
    public string? ShowTitle { get; init; }
    public string? ShowDirectory { get; init; }
    public string Kind { get; init; } = "unknown";
    public int? Year { get; init; }
    public int? Season { get; init; }
    public int? Episode { get; init; }
    public string? EpisodeTitle { get; init; }
    public string? Plot { get; init; }
    public string? ImdbId { get; init; }
    public long? TmdbId { get; init; }
    public double? ImdbRating { get; init; }
    public long? ImdbVotes { get; init; }
    public string? PosterPath { get; init; }
    public string? NfoPath { get; init; }
    public double? DurationSeconds { get; set; }
    public uint? VideoWidth { get; set; }
    public uint? VideoHeight { get; set; }
    public string? EmbeddedArtist { get; set; }
    public string? EmbeddedAlbum { get; set; }
    public string? ThumbnailCachePath { get; set; }
    public string? EffectiveArtworkPath => !string.IsNullOrWhiteSpace(PosterPath) ? PosterPath : ThumbnailCachePath;
    public List<string> Genres { get; init; } = [];
    public List<string> SourceTags { get; init; } = [];
    public List<NFOCastMember> Cast { get; init; } = [];
    public long FileSizeBytes { get; init; }
    public DateTimeOffset ModifiedAt { get; init; }

    public string BadgeText => Kind switch
    {
        "episode" when Season is > 0 && Episode is > 0 => $"S{Season:00}E{Episode:00}",
        "movie" when Year is > 0 => Year.Value.ToString(),
        "audio" => Services.LocalizedStrings.Get("inspector_audioTrack", "Audio"),
        "movie" => Services.LocalizedStrings.Get("library_winScenamodelsMovie", "MOVIE"),
        "episode" => Services.LocalizedStrings.Get("library_winScenamodelsEpisode", "EPISODE"),
        _ => Kind.ToUpperInvariant(),
    };

    public string FormattedImdbBadge => ImdbRating is > 0 ? $"IMDb {ImdbRating.Value:0.0}" : string.Empty;
}

public sealed class AppPreferences
{
    public string Theme { get; set; } = Spina.Generated.SpinaDefaults.AppearanceMode;
    public string UiLanguage { get; set; } = "system";

    public static string NormalizeUiLanguage(string? value)
    {
        string norm = (value ?? string.Empty).Trim().Replace('_', '-').ToLowerInvariant();
        if (norm == "en" || norm.StartsWith("en-", StringComparison.Ordinal))
        {
            return "en";
        }
        if (norm is "zh" or "zh-hans" or "zh-cn"
            || norm.StartsWith("zh-hans-", StringComparison.Ordinal)
            || norm.StartsWith("zh-cn-", StringComparison.Ordinal))
        {
            return "zh-Hans";
        }
        return "system";
    }
    public double Volume { get; set; } = Spina.Generated.SpinaDefaults.Volume;
    public double PlaybackSpeed { get; set; } = Spina.Generated.SpinaDefaults.PlaybackSpeed;
    public bool AutoNextEpisode { get; set; } = Spina.Generated.SpinaDefaults.AutoNextEpisode;
    public bool LoopEnabled { get; set; } = Spina.Generated.SpinaDefaults.LoopEnabled;
    public bool DoubanEnabled { get; set; } = false;
    public bool ShowDoubanInToolbar { get; set; } = false;
    public bool DoubanLookupEnabled { get; set; } = false;
    public string DoubanCustomEndpoint { get; set; } = string.Empty;
    public string TmdbLanguage { get; set; } = "auto";
    public bool ImdbAutoRefreshWeekly { get; set; } = true;
    public string ImdbLastAutoRefreshCheckIso { get; set; } = string.Empty;
    public bool AutoCheckUpdates { get; set; } = true;
    public bool CloseToTray { get; set; } = true;
    public bool DockAnimationEnabled { get; set; } = Spina.Generated.SpinaDefaults.DockAnimationEnabled;
    public string? TrayAnimationStyle { get; set; }

    public string ResolveTrayAnimationStyle() => TrayAnimationStyle switch
    {
        "build_echo" => "build_echo",
        "depth_shimmer" => "depth_shimmer",
        "off" => "off",
        _ => DockAnimationEnabled ? "build_echo" : "off",
    };
    public bool MiniPlayerAlwaysOnTop { get; set; } = Spina.Generated.SpinaDefaults.MiniPlayerAlwaysOnTop;
    public bool LegacyProfileNoticeDismissed { get; set; } = false;
    public bool AudioEQEnabled { get; set; } = Spina.Generated.SpinaDefaults.AudioEQEnabled;
    public string AudioEQPreset { get; set; } = Spina.Generated.SpinaDefaults.AudioEQPreset;
    public double[] AudioEQCustomBands { get; set; } = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    public long AudioDelayMs { get; set; } = Spina.Generated.SpinaDefaults.AudioDelayMs;
    public bool CinemaInspectorVisible { get; set; } = Spina.Generated.SpinaDefaults.InspectorVisible;
    public bool WebChannelLightsDown { get; set; } = true;
    public string SubtitleFontFamily { get; set; } = Spina.Generated.SpinaDefaults.SubtitleFontFamily;
    public double SubtitleFontSize { get; set; } = Spina.Generated.SpinaDefaults.SubtitleFontSize;
    public string SubtitleFontWeight { get; set; } = Spina.Generated.SpinaDefaults.SubtitleFontWeight;
    public string SubtitleTextColor { get; set; } = Spina.Generated.SpinaDefaults.SubtitleTextColor;
    public string SubtitleVerticalPosition { get; set; } = Spina.Generated.SpinaDefaults.SubtitleVerticalPosition;
    public double SubtitleVerticalMarginPercent { get; set; } = Spina.Generated.SpinaDefaults.SubtitleVerticalMarginPercent;
    public string SubtitleBackdropStyle { get; set; } = Spina.Generated.SpinaDefaults.SubtitleBackdropStyle;
    public bool SecondarySubtitleTopAnchored { get; set; } = Spina.Generated.SpinaDefaults.SecondarySubtitleTopAnchored;
    public bool ScreenshotIncludeSubtitles { get; set; } = Spina.Generated.SpinaDefaults.ScreenshotIncludeSubtitles;
    public string TubeWallLayoutStyle { get; set; } = Spina.Generated.SpinaDefaults.TubeWallLayoutStyle;
    public string TubeWallDirectorMode { get; set; } = Spina.Generated.SpinaDefaults.TubeWallDirectorMode;
    public double TubeWallMinHoldSec { get; set; } = Spina.Generated.SpinaDefaults.TubeWallMinHoldSec;
    public double TubeWallMaxHoldSec { get; set; } = Spina.Generated.SpinaDefaults.TubeWallMaxHoldSec;
    public double TubeWallCooldownSec { get; set; } = Spina.Generated.SpinaDefaults.TubeWallCooldownSec;
    public bool TubeWallPreCueEnabled { get; set; } = Spina.Generated.SpinaDefaults.TubeWallPreCueEnabled;
    public bool TubeWallAudioCrossfade { get; set; } = Spina.Generated.SpinaDefaults.TubeWallAudioCrossfade;
    public string TubeWallFavoritesDir { get; set; } = Spina.Generated.SpinaDefaults.TubeWallFavoritesDir;
    public bool PodcastVoiceClarityEnabled { get; set; } = false;
    public int? WindowWidth { get; set; }
    public int? WindowHeight { get; set; }
    public int? WindowX { get; set; }
    public int? WindowY { get; set; }
    public List<string> DisabledBuiltInPlugins { get; set; } = [];
    public List<string> LibraryFolders { get; set; } = [];
    public List<string> HiddenFolders { get; set; } = [];
    public List<string> DisabledPluginIds { get; set; } = [];
    public List<string> IsolatedProfilePluginIds { get; set; } = [];
    public List<string> SecretPluginIds { get; set; } = [];
    public Dictionary<string, string> SelectedChannelRegions { get; set; } = [];
    public Dictionary<string, List<string>> ExtraAllowedHosts { get; set; } = [];
}

public sealed class SubtitleCue
{
    [JsonPropertyName("id")]
    public int Id { get; set; }

    [JsonPropertyName("startTime")]
    public double StartTime { get; set; }

    [JsonPropertyName("endTime")]
    public double EndTime { get; set; }

    [JsonPropertyName("text")]
    public string Text { get; set; } = string.Empty;
}

public sealed class MediaTrackInfo
{
    [JsonPropertyName("id")]
    public int Id { get; set; }

    [JsonPropertyName("type")]
    public string Type { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string? Title { get; set; }

    [JsonPropertyName("lang")]
    public string? Language { get; set; }

    [JsonPropertyName("selected")]
    public bool IsSelected { get; set; }

    [JsonPropertyName("external")]
    public bool IsExternal { get; set; }

    [JsonPropertyName("codec")]
    public string? Codec { get; set; }

    [JsonIgnore]
    public string DisplayLabel
    {
        get
        {
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(Title))
            {
                parts.Add(Title!);
            }
            if (!string.IsNullOrWhiteSpace(Language))
            {
                parts.Add(Language!.ToUpperInvariant());
            }
            if (!string.IsNullOrWhiteSpace(Codec))
            {
                parts.Add(Codec!.ToUpperInvariant());
            }
            return parts.Count > 0 ? $"#{Id} · {string.Join(" · ", parts)}" : $"Track #{Id}";
        }
    }
}

public sealed class PodcastEpisode
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("showID")]
    public string ShowId { get; set; } = string.Empty;

    [JsonPropertyName("guid")]
    public string Guid { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("summary")]
    public string Summary { get; set; } = string.Empty;

    [JsonPropertyName("pubDateISO")]
    public string? PubDateIso { get; set; }

    [JsonPropertyName("pubDateEpoch")]
    public long? PubDateEpoch { get; set; }

    [JsonPropertyName("duration")]
    public double? Duration { get; set; }

    [JsonPropertyName("audioURL")]
    public string AudioUrl { get; set; } = string.Empty;

    [JsonPropertyName("artworkURL")]
    public string? ArtworkUrl { get; set; }

    [JsonPropertyName("showNotes")]
    public string? ShowNotes { get; set; }

    [JsonPropertyName("linkURL")]
    public string? LinkUrl { get; set; }

    [JsonIgnore]
    public string DurationLabel
    {
        get
        {
            if (Duration is not > 0 || !double.IsFinite(Duration.Value))
            {
                return string.Empty;
            }
            var ts = TimeSpan.FromSeconds(Duration.Value);
            return ts.TotalHours >= 1
                ? $"{(int)ts.TotalHours}:{ts.Minutes:00}:{ts.Seconds:00}"
                : $"{ts.Minutes}:{ts.Seconds:00}";
        }
    }
}

public sealed class PodcastShow
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = string.Empty;

    [JsonPropertyName("feedURL")]
    public string FeedUrl { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("author")]
    public string Author { get; set; } = string.Empty;

    [JsonPropertyName("summary")]
    public string Summary { get; set; } = string.Empty;

    [JsonPropertyName("artworkURL")]
    public string? ArtworkUrl { get; set; }

    [JsonPropertyName("websiteURL")]
    public string? WebsiteUrl { get; set; }

    public double? PlaybackSpeedOverride { get; set; }

    [JsonPropertyName("episodes")]
    public List<PodcastEpisode> Episodes { get; set; } = [];
}

public sealed class OpmlSubscription
{
    [JsonPropertyName("title")]
    public string Title { get; set; } = string.Empty;

    [JsonPropertyName("feedURL")]
    public string FeedUrl { get; set; } = string.Empty;

    [JsonPropertyName("websiteURL")]
    public string? WebsiteUrl { get; set; }
}

public sealed class PodcastSubscriptionDocument
{
    public int SchemaVersion { get; set; } = 1;
    public List<PodcastShow> Shows { get; set; } = [];
}

public sealed class XiaoyuzhouEpisodeMeta
{
    [JsonPropertyName("audioUrl")]
    public string AudioUrl { get; set; } = string.Empty;

    [JsonPropertyName("title")]
    public string? Title { get; set; }

    [JsonPropertyName("imageUrl")]
    public string? ImageUrl { get; set; }
}

public sealed class VideoWallTileEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..12];
    public string Title { get; set; } = "Untitled Tile";
    public string SourceUri { get; set; } = string.Empty;
    public string Kind { get; set; } = "local"; // local | stream | web
    public int FavoriteLevel { get; set; } = 0; // 0 = none | 1 = favorite | 2 = superFavorite
}

public sealed class VideoWallBookmarkEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..12];
    public string Title { get; set; } = string.Empty;
    public string SourceUri { get; set; } = string.Empty;
    public double PositionSeconds { get; set; }
    public string? CollectionName { get; set; }
    public string CreatedAtIso { get; set; } = DateTimeOffset.UtcNow.ToString("O");

    [JsonIgnore]
    public string PositionLabel => Services.SubtitleOverlayHelper.FormatTimestamp(PositionSeconds);
}

public sealed class VideoWallCollectionEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..12];
    public string Name { get; set; } = string.Empty;
    public List<string> TileIds { get; set; } = [];
}

public sealed class VideoWallFeedEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..12];
    public string Name { get; set; } = string.Empty;
    public string QueryOrUrl { get; set; } = string.Empty;
    public List<string> Tags { get; set; } = [];
    public int DailyCount { get; set; } = 9;
    public int MaxHeight { get; set; } = 1080;
    public string DeliveryMode { get; set; } = "offlineNightly"; // offlineNightly | streamLive
    public int KeepDays { get; set; } = 7;
    public bool Enabled { get; set; } = true;
    public string? LastFetchedAt { get; set; }
}

public sealed class VideoWallDocument
{
    public int SchemaVersion { get; set; } = 1;
    public string Layout { get; set; } = "2x2"; // stageRail | spotlight | 1x2 | 2x2 | 2x3
    public string? ActiveAudioTileId { get; set; }
    public List<VideoWallTileEntry> Tiles { get; set; } = [];
    public List<VideoWallBookmarkEntry> Bookmarks { get; set; } = [];
    public List<VideoWallCollectionEntry> Collections { get; set; } = [];
    public List<VideoWallFeedEntry> Feeds { get; set; } = [];
}

public sealed class ChannelsStateDocument
{
    [JsonPropertyName("schemaVersion")]
    public int SchemaVersion { get; set; } = 1;

    [JsonPropertyName("masterEnabled")]
    public bool MasterEnabled { get; set; } = true;

    [JsonPropertyName("enabledIds")]
    public List<string> EnabledIds { get; set; } = [];

    [JsonPropertyName("disabledIds")]
    public List<string> DisabledIds { get; set; } = [];

    [JsonPropertyName("secretIds")]
    public List<string> SecretIds { get; set; } = [];

    [JsonPropertyName("pinnedIds")]
    public List<string> PinnedIds { get; set; } = [];

    [JsonPropertyName("channelOrder")]
    public List<string> ChannelOrder { get; set; } = [];

    [JsonPropertyName("extraAllowedHosts")]
    public Dictionary<string, List<string>> ExtraAllowedHosts { get; set; } = [];

    [JsonPropertyName("customChannels")]
    public List<WebChannelDescriptor> CustomChannels { get; set; } = [];

    [JsonPropertyName("migratedFromPluginsState")]
    public bool MigratedFromPluginsState { get; set; }
}

public sealed class ChannelsStateLoadResult
{
    [JsonPropertyName("exists")]
    public bool Exists { get; set; }

    [JsonPropertyName("corrupt")]
    public bool Corrupt { get; set; }

    [JsonPropertyName("unsupportedFutureSchema")]
    public bool UnsupportedFutureSchema { get; set; }

    [JsonPropertyName("migratedNow")]
    public bool MigratedNow { get; set; }

    [JsonPropertyName("backupSucceeded")]
    public bool? BackupSucceeded { get; set; }

    [JsonPropertyName("backupPath")]
    public string? BackupPath { get; set; }

    [JsonPropertyName("error")]
    public string? Error { get; set; }

    [JsonPropertyName("state")]
    public ChannelsStateDocument State { get; set; } = new();
}

public sealed class ChannelsStateDelta
{
    [JsonPropertyName("masterEnabled")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? MasterEnabled { get; set; }

    [JsonPropertyName("enableIds")]
    public List<string> EnableIds { get; set; } = [];

    [JsonPropertyName("disableIds")]
    public List<string> DisableIds { get; set; } = [];

    [JsonPropertyName("addSecretIds")]
    public List<string> AddSecretIds { get; set; } = [];

    [JsonPropertyName("removeSecretIds")]
    public List<string> RemoveSecretIds { get; set; } = [];

    [JsonPropertyName("pinIds")]
    public List<string> PinIds { get; set; } = [];

    [JsonPropertyName("unpinIds")]
    public List<string> UnpinIds { get; set; } = [];

    [JsonPropertyName("pinnedIds")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<string>? PinnedIds { get; set; }

    [JsonPropertyName("channelOrder")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<string>? ChannelOrder { get; set; }

    [JsonPropertyName("removeChannelIds")]
    public List<string> RemoveChannelIds { get; set; } = [];

    [JsonPropertyName("addExtraAllowedHosts")]
    public Dictionary<string, List<string>> AddExtraAllowedHosts { get; set; } = [];

    [JsonPropertyName("removeExtraAllowedHosts")]
    public Dictionary<string, List<string>> RemoveExtraAllowedHosts { get; set; } = [];

    [JsonPropertyName("upsertCustomChannels")]
    public List<WebChannelDescriptor> UpsertCustomChannels { get; set; } = [];

    [JsonPropertyName("removeCustomChannelIds")]
    public List<string> RemoveCustomChannelIds { get; set; } = [];

    [JsonPropertyName("migratedFromPluginsState")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public bool? MigratedFromPluginsState { get; set; }
}

public sealed class ChannelsStateMergeResult
{
    [JsonPropertyName("state")]
    public ChannelsStateDocument State { get; set; } = new();

    [JsonPropertyName("changed")]
    public bool Changed { get; set; }
}

public sealed class ChannelEffectiveEnabledResult
{
    [JsonPropertyName("channelId")]
    public string ChannelId { get; set; } = string.Empty;

    [JsonPropertyName("masterEnabled")]
    public bool MasterEnabled { get; set; }

    [JsonPropertyName("isDisabled")]
    public bool IsDisabled { get; set; }

    [JsonPropertyName("isSecret")]
    public bool IsSecret { get; set; }

    [JsonPropertyName("isPinned")]
    public bool IsPinned { get; set; }

    [JsonPropertyName("enabled")]
    public bool Enabled { get; set; }

    [JsonPropertyName("visible")]
    public bool Visible { get; set; }
}

public sealed class RatingsCacheIdMapRecord
{
    [JsonPropertyName("normKey")]
    public string NormKey { get; set; } = string.Empty;

    [JsonPropertyName("imdbId")]
    public string? ImdbId { get; set; }

    [JsonPropertyName("tmdbId")]
    public long? TmdbId { get; set; }

    [JsonPropertyName("source")]
    public string Source { get; set; } = string.Empty;

    [JsonPropertyName("confidence")]
    public double Confidence { get; set; }

    [JsonPropertyName("fetchedAtEpoch")]
    public long FetchedAtEpoch { get; set; }

    [JsonPropertyName("expiresAtEpoch")]
    public long ExpiresAtEpoch { get; set; }

    [JsonPropertyName("posterUrl")]
    public string? PosterUrl { get; set; }
}

public sealed class RatingsCacheDoubanRecord
{
    [JsonPropertyName("normKey")]
    public string NormKey { get; set; } = string.Empty;

    [JsonPropertyName("doubanId")]
    public string? DoubanId { get; set; }

    [JsonPropertyName("title")]
    public string? Title { get; set; }

    [JsonPropertyName("rating")]
    public double? Rating { get; set; }

    [JsonPropertyName("votes")]
    public long? Votes { get; set; }

    [JsonPropertyName("source")]
    public string Source { get; set; } = string.Empty;

    [JsonPropertyName("status")]
    public string Status { get; set; } = string.Empty;

    [JsonPropertyName("fetchedAtEpoch")]
    public long FetchedAtEpoch { get; set; }

    [JsonPropertyName("expiresAtEpoch")]
    public long ExpiresAtEpoch { get; set; }
}

public sealed class RatingsCacheClearExpiredCounts
{
    [JsonPropertyName("idMap")]
    public int IdMap { get; set; }

    [JsonPropertyName("doubanCache")]
    public int DoubanCache { get; set; }

    [JsonPropertyName("tmdbCache")]
    public int TmdbCache { get; set; }
}

public sealed class RatingsCacheClearExpiredResult
{
    [JsonPropertyName("deleted")]
    public RatingsCacheClearExpiredCounts Deleted { get; set; } = new();
}

public enum PlaybackSourceKind
{
    None = 0,
    Cinema = 1,
    Podcast = 2,
    WebChannel = 3,
    VideoWall = 4,
}

public sealed record PlaybackSnapshot(
    PlaybackSourceKind SourceKind,
    string Title,
    string Subtitle,
    string? ArtworkUri,
    bool IsPlaying,
    double PositionSeconds,
    double DurationSeconds,
    double VolumePercent,
    double Speed);
