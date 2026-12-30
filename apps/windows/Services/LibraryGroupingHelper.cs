using Scena.Windows.Models;

namespace Scena.Windows.Services;

public sealed record LibraryCardProgress(
    double? PositionSeconds,
    double? DurationSeconds,
    bool IsCompleted,
    bool IsPinned)
{
    public double ProgressFraction =>
        !IsCompleted && DurationSeconds is > 0 && PositionSeconds is > 0
            ? Math.Clamp(PositionSeconds.Value / DurationSeconds.Value, 0.0, 1.0)
            : 0.0;

    public bool HasProgressBar => ProgressFraction > 0.01 && ProgressFraction < 0.99 && !IsCompleted;
}

public sealed class LibraryCardEntry
{
    public bool IsShowGroup { get; init; }
    public string GroupKey { get; init; } = string.Empty;
    public string DisplayTitle { get; init; } = string.Empty;
    public string? PosterPath { get; init; }
    public string TopRightBadge { get; init; } = string.Empty;
    public string ImdbBadge { get; init; } = string.Empty;
    public string DurationBadge { get; init; } = string.Empty;
    public string UnwatchedPill { get; init; } = string.Empty;
    public bool HasUnwatchedPill => !string.IsNullOrEmpty(UnwatchedPill);
    public bool HasDurationBadge => !string.IsNullOrEmpty(DurationBadge);
    public bool IsWatched { get; init; }
    public bool IsPinned { get; init; }
    public double ProgressFraction { get; init; }
    public bool HasProgressBar => ProgressFraction > 0.01 && !IsWatched;
    public double ProgressTrackWidth { get; init; } = 168;
    public double ProgressFillWidth => Math.Round(ProgressTrackWidth * Math.Clamp(ProgressFraction, 0, 1));
    public int EpisodeCount { get; init; }
    public int UnwatchedCount { get; init; }
    public int SeasonCount { get; init; }
    public bool IsAllWatched => IsShowGroup && EpisodeCount > 0 && UnwatchedCount == 0;
    public LocalMediaItem? PrimaryItem { get; init; }
    public IReadOnlyList<LocalMediaItem> ShowEpisodes { get; init; } = [];
    public string? FilePath => PrimaryItem?.FilePath;
}

/// <summary>
/// Pure WinUI-free TV show grouping, progress/watched lookup, and relative-time localization helpers
/// shared across LibraryViewModel, RecentlyEnjoyedViewModel, and headless xUnit tests.
/// </summary>
public static class LibraryGroupingHelper
{
    public static string NormalizeMediaKey(string? path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return string.Empty;
        }
        try
        {
            return Path.GetFullPath(path.Trim()).ToLowerInvariant();
        }
        catch
        {
            return path.Trim().ToLowerInvariant();
        }
    }

    public static Dictionary<string, WatchHistoryEntry> BuildLocalHistoryLookup(IEnumerable<WatchHistoryEntry> entries)
    {
        var map = new Dictionary<string, WatchHistoryEntry>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in entries)
        {
            if (string.IsNullOrWhiteSpace(entry.ResumeTarget))
            {
                continue;
            }
            bool isLocal = string.Equals(entry.SourceKind, "localFile", StringComparison.OrdinalIgnoreCase)
                || string.Equals(entry.SourcePluginID, "com.scenaplayer.plugin.library", StringComparison.OrdinalIgnoreCase);
            if (!isLocal)
            {
                continue;
            }
            string key = NormalizeMediaKey(entry.ResumeTarget);
            if (!string.IsNullOrEmpty(key) && !map.ContainsKey(key))
            {
                map[key] = entry;
            }
        }
        return map;
    }

    public static string FormatShortDuration(double? durationSeconds)
    {
        if (durationSeconds is not > 0 || !double.IsFinite(durationSeconds.Value))
        {
            return string.Empty;
        }
        var ts = TimeSpan.FromSeconds(durationSeconds.Value);
        if (ts.TotalHours >= 1)
        {
            return $"{(int)ts.TotalHours}:{ts.Minutes:00}:{ts.Seconds:00}";
        }
        return $"{ts.Minutes}:{ts.Seconds:00}";
    }

    public static string FormatLocalizedRelativeTime(string iso, DateTimeOffset? nowOverride = null, bool? isChineseOverride = null)
    {
        if (!DateTimeOffset.TryParse(iso, out var ts))
        {
            return string.Empty;
        }
        bool zh = isChineseOverride ?? LocalizedStrings.IsChinese;
        var now = nowOverride ?? DateTimeOffset.UtcNow;
        var age = now - ts;
        if (age.TotalMinutes < 1)
        {
            return isChineseOverride.HasValue
                ? (zh ? "刚刚" : "Just now")
                : LocalizedStrings.Get("history_justNow", zh ? "刚刚" : "Just now");
        }
        if (age.TotalHours < 1)
        {
            int m = Math.Max(1, (int)age.TotalMinutes);
            return isChineseOverride.HasValue
                ? (zh ? $"{m} 分钟前" : $"{m}m ago")
                : LocalizedStrings.Format("history_minutesAgo", zh ? "{0} 分钟前" : "{0}m ago", m);
        }
        if (age.TotalDays < 1)
        {
            int h = Math.Max(1, (int)age.TotalHours);
            return isChineseOverride.HasValue
                ? (zh ? $"{h} 小时前" : $"{h}h ago")
                : LocalizedStrings.Format("history_hoursAgo", zh ? "{0} 小时前" : "{0}h ago", h);
        }
        if (age.TotalDays < 14)
        {
            int d = Math.Max(1, (int)age.TotalDays);
            return isChineseOverride.HasValue
                ? (zh ? $"{d} 天前" : $"{d}d ago")
                : LocalizedStrings.Format("history_daysAgo", zh ? "{0} 天前" : "{0}d ago", d);
        }
        int w = Math.Max(1, (int)(age.TotalDays / 7));
        return isChineseOverride.HasValue
            ? (zh ? $"{w} 周前" : $"{w}w ago")
            : LocalizedStrings.Format("history_weeksAgo", zh ? "{0} 周前" : "{0}w ago", w);
    }

    public static IReadOnlyList<LibraryCardEntry> BuildLibraryCards(
        IEnumerable<LocalMediaItem> items,
        IReadOnlyDictionary<string, WatchHistoryEntry> historyLookup,
        ISet<string>? pinnedPaths,
        string filter,
        string searchQuery,
        string? activeShowTitle,
        int? activeSeasonFilter = null,
        bool? isChineseOverride = null)
    {
        bool zh = isChineseOverride ?? LocalizedStrings.IsChinese;
        string query = searchQuery.Trim();
        var filtered = items.Where(item =>
        {
            if (filter == "movies" && item.Kind != "movie") return false;
            if (filter == "tv" && item.Kind != "episode") return false;
            if (filter == "audio" && item.Kind != "audio") return false;
            if (!string.IsNullOrEmpty(query)
                && !item.DisplayTitle.Contains(query, StringComparison.OrdinalIgnoreCase)
                && !item.FileName.Contains(query, StringComparison.OrdinalIgnoreCase)
                && !(item.EpisodeTitle?.Contains(query, StringComparison.OrdinalIgnoreCase) ?? false))
            {
                return false;
            }
            return true;
        }).ToList();

        // Drill-in mode: return sorted episodes for the active show (filtered by optional season).
        if (!string.IsNullOrWhiteSpace(activeShowTitle))
        {
            var episodes = filtered
                .Where(i => i.Kind == "episode" && string.Equals(i.DisplayTitle.Trim(), activeShowTitle.Trim(), StringComparison.OrdinalIgnoreCase))
                .Where(i => !activeSeasonFilter.HasValue || (i.Season ?? 0) == activeSeasonFilter.Value)
                .OrderBy(i => i.Season ?? int.MaxValue)
                .ThenBy(i => i.Episode ?? int.MaxValue)
                .ThenBy(i => i.FileName, StringComparer.OrdinalIgnoreCase);

            return episodes.Select(ep => BuildItemCard(ep, historyLookup, pinnedPaths)).ToList();
        }

        // Top-level view: group TV episodes into Show cards when browsing All or TV Shows.
        bool shouldGroupShows = filter is "all" or "tv";
        if (!shouldGroupShows)
        {
            return filtered.Select(item => BuildItemCard(item, historyLookup, pinnedPaths)).ToList();
        }

        var cards = new List<LibraryCardEntry>();
        var showBuckets = new Dictionary<string, List<LocalMediaItem>>(StringComparer.OrdinalIgnoreCase);
        var showOrder = new List<string>();

        foreach (var item in filtered)
        {
            if (item.Kind == "episode")
            {
                string key = item.DisplayTitle.Trim();
                if (string.IsNullOrEmpty(key))
                {
                    key = item.FileName;
                }
                if (!showBuckets.TryGetValue(key, out var list))
                {
                    list = [];
                    showBuckets[key] = list;
                    showOrder.Add(key);
                }
                list.Add(item);
            }
            else
            {
                cards.Add(BuildItemCard(item, historyLookup, pinnedPaths));
            }
        }

        foreach (string showKey in showOrder.OrderBy(s => s, StringComparer.OrdinalIgnoreCase))
        {
            var eps = showBuckets[showKey]
                .OrderBy(e => e.Season ?? int.MaxValue)
                .ThenBy(e => e.Episode ?? int.MaxValue)
                .ToList();
            if (eps.Count == 0)
            {
                continue;
            }

            int watchedCount = 0;
            int anyPinned = 0;
            double? bestImdb = null;
            string? poster = null;
            var seasons = new HashSet<int>();
            foreach (var ep in eps)
            {
                if (poster is null && !string.IsNullOrWhiteSpace(ep.PosterPath))
                {
                    poster = ep.PosterPath;
                }
                if (ep.ImdbRating is > 0 && (bestImdb is null || ep.ImdbRating > bestImdb))
                {
                    bestImdb = ep.ImdbRating;
                }
                seasons.Add(ep.Season ?? 1);
                string norm = NormalizeMediaKey(ep.FilePath);
                if (historyLookup.TryGetValue(norm, out var h) && h.IsCompleted)
                {
                    watchedCount++;
                }
                if (pinnedPaths is not null && pinnedPaths.Contains(norm))
                {
                    anyPinned++;
                }
            }

            int unwatched = eps.Count - watchedCount;
            string unwatchedPill = unwatched > 0
                ? (isChineseOverride.HasValue
                    ? (zh ? $"未看 {unwatched} 集" : $"{unwatched} left")
                    : LocalizedStrings.Format("library_unwatchedCountFormat", zh ? "未看 {0} 集" : "{0} left", unwatched))
                : string.Empty;
            string seasonBadge = seasons.Count > 1
                ? (zh ? $"{seasons.Count} 季" : $"{seasons.Count}S")
                : (zh ? $"第 {seasons.First()} 季" : $"S{seasons.First():00}");
            string epBadge = zh ? $"{seasonBadge} · {eps.Count} 集" : $"{seasonBadge} · {eps.Count} ep";

            cards.Add(new LibraryCardEntry
            {
                IsShowGroup = true,
                GroupKey = showKey,
                DisplayTitle = eps[0].DisplayTitle,
                PosterPath = poster,
                TopRightBadge = epBadge,
                ImdbBadge = bestImdb is > 0 ? $"IMDb {bestImdb.Value:0.0}" : string.Empty,
                UnwatchedPill = unwatchedPill,
                IsWatched = unwatched == 0,
                IsPinned = anyPinned > 0,
                EpisodeCount = eps.Count,
                UnwatchedCount = unwatched,
                SeasonCount = seasons.Count,
                PrimaryItem = eps[0],
                ShowEpisodes = eps,
            });
        }

        // Show cards first on TV tab; on All tab sort nicely with shows grouped alphabetically then movies by modified date.
        if (filter == "tv")
        {
            return cards.OrderBy(c => c.DisplayTitle, StringComparer.OrdinalIgnoreCase).ToList();
        }
        return cards;
    }

    public static LibraryCardEntry BuildItemCard(
        LocalMediaItem item,
        IReadOnlyDictionary<string, WatchHistoryEntry> historyLookup,
        ISet<string>? pinnedPaths)
    {
        string norm = NormalizeMediaKey(item.FilePath);
        historyLookup.TryGetValue(norm, out var h);
        bool isCompleted = h?.IsCompleted == true;
        double progress = !isCompleted && h?.DurationSeconds is > 0 && h.PositionSeconds is > 0
            ? Math.Clamp(h.PositionSeconds.Value / h.DurationSeconds.Value, 0.0, 1.0)
            : 0.0;
        bool isPinned = pinnedPaths is not null && pinnedPaths.Contains(norm);

        return new LibraryCardEntry
        {
            IsShowGroup = false,
            GroupKey = item.FilePath,
            DisplayTitle = item.Kind == "episode" && !string.IsNullOrWhiteSpace(item.EpisodeTitle)
                ? $"E{item.Episode ?? 0:00} · {item.EpisodeTitle}"
                : item.DisplayTitle,
            PosterPath = item.PosterPath,
            TopRightBadge = item.BadgeText,
            ImdbBadge = item.FormattedImdbBadge,
            DurationBadge = FormatShortDuration(h?.DurationSeconds),
            IsWatched = isCompleted,
            IsPinned = isPinned,
            ProgressFraction = progress,
            PrimaryItem = item,
        };
    }

    public static IReadOnlyList<int> GetSeasonsForShow(IEnumerable<LocalMediaItem> items, string showTitle) =>
        items
            .Where(i => i.Kind == "episode" && string.Equals(i.DisplayTitle.Trim(), showTitle.Trim(), StringComparison.OrdinalIgnoreCase))
            .Select(i => i.Season ?? 1)
            .Distinct()
            .OrderBy(s => s)
            .ToList();
}
