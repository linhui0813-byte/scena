using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class HistoryCardItem : ObservableObject
{
    private string? _artworkUrl;
    private string _imdbBadge = string.Empty;

    public string Id { get; init; } = string.Empty;
    public string Title { get; init; } = string.Empty;
    public string Subtitle { get; init; } = string.Empty;
    public string SourcePluginId { get; init; } = string.Empty;
    public string SourceKind { get; init; } = "webChannel";
    public string ChannelSlug { get; init; } = string.Empty;
    public string ChannelDisplayName { get; init; } = string.Empty;
    public string ResumeTarget { get; init; } = string.Empty;
    public double? PositionSeconds { get; init; }
    public double? DurationSeconds { get; init; }
    public bool IsCompleted { get; init; }
    public bool IsLocalFile { get; init; }
    public double? ResumePositionSeconds => WatchHistoryService.ResolveResumePosition(PositionSeconds, IsCompleted);
    public string? ArtworkUrl
    {
        get => _artworkUrl;
        set
        {
            if (SetProperty(ref _artworkUrl, value))
            {
                OnPropertyChanged(nameof(HasArtwork));
                OnPropertyChanged(nameof(ShowLandscapeArtwork));
                OnPropertyChanged(nameof(ShowPosterArtwork));
                OnPropertyChanged(nameof(ShowSquareArtwork));
                OnPropertyChanged(nameof(ShowEmblemFallback));
            }
        }
    }
    public string CoverAspect { get; init; } = "landscape";
    public string CategoryGroup { get; init; } = "watching";
    public string RelativeTime { get; init; } = string.Empty;
    public string ImdbBadge
    {
        get => _imdbBadge;
        set
        {
            if (SetProperty(ref _imdbBadge, value))
            {
                OnPropertyChanged(nameof(HasImdbBadge));
            }
        }
    }
    public bool HasImdbBadge => !string.IsNullOrEmpty(ImdbBadge);
    public double ProgressFraction =>
        !IsCompleted && DurationSeconds is > 0 && PositionSeconds is > 0
            ? Math.Clamp(PositionSeconds.Value / DurationSeconds.Value, 0.0, 1.0)
            : 0.0;
    public bool HasProgressBar => ProgressFraction > 0.01 && !IsCompleted;
    public bool ShowResumePill => !HasProgressBar && !IsCompleted && !string.IsNullOrEmpty(ChannelDisplayName);
    public string ResumePillText => string.IsNullOrEmpty(ChannelDisplayName)
        ? LocalizedStrings.Get("history_resume", "Resume")
        : LocalizedStrings.Format("history_resumeOnFormat", "Resume on {0}", ChannelDisplayName);
    public string WatchedBadgeText => LocalizedStrings.Get("library_watched", LocalizedStrings.IsChinese ? "已看" : "Watched");
    public bool IsPoster => string.Equals(CoverAspect, "poster", StringComparison.OrdinalIgnoreCase);
    public bool IsSquare => string.Equals(CoverAspect, "square", StringComparison.OrdinalIgnoreCase);
    public bool IsLandscape => !IsPoster && !IsSquare;
    public bool HasArtwork => !string.IsNullOrEmpty(ArtworkUrl) && (Uri.TryCreate(ArtworkUrl, UriKind.Absolute, out _) || (Path.IsPathRooted(ArtworkUrl) && File.Exists(ArtworkUrl)));
    public bool ShowLandscapeArtwork => IsLandscape && HasArtwork;
    public bool ShowPosterArtwork => IsPoster && HasArtwork;
    public bool ShowSquareArtwork => IsSquare && HasArtwork;
    public bool ShowEmblemFallback => !HasArtwork;
    public string ChannelGlyph { get; init; } = "\uE7F4";
    public string DurationLabel => LibraryGroupingHelper.FormatShortDuration(DurationSeconds);
    public bool HasDurationLabel => !string.IsNullOrEmpty(DurationLabel);
}

public sealed class RecentlyEnjoyedViewModel : ObservableObject
{
    private readonly AppServices _services;
    private string _selectedFilter = "all";
    private string _searchQuery = string.Empty;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private bool _isEmpty = true;
    private int _countAll;
    private int _countWatching;
    private int _countListening;
    private int _countReading;

    public ObservableCollection<HistoryCardItem> Items { get; } = [];

    public int CountAll
    {
        get => _countAll;
        private set => SetProperty(ref _countAll, value);
    }

    public int CountWatching
    {
        get => _countWatching;
        private set => SetProperty(ref _countWatching, value);
    }

    public int CountListening
    {
        get => _countListening;
        private set => SetProperty(ref _countListening, value);
    }

    public int CountReading
    {
        get => _countReading;
        private set => SetProperty(ref _countReading, value);
    }

    public string FilterAllLabel => $"{LocalizedStrings.Get("history_filterAll", LocalizedStrings.IsChinese ? "全部" : "All")} ({CountAll})";
    public string FilterWatchingLabel => $"{LocalizedStrings.Get("history_filterVideo", LocalizedStrings.IsChinese ? "观看" : "Watching")} ({CountWatching})";
    public string FilterListeningLabel => $"{LocalizedStrings.Get("history_filterAudio", LocalizedStrings.IsChinese ? "聆听" : "Listening")} ({CountListening})";
    public string FilterReadingLabel => $"{LocalizedStrings.Get("history_filterReading", LocalizedStrings.IsChinese ? "阅读" : "Reading")} ({CountReading})";

    public string SelectedFilter
    {
        get => _selectedFilter;
        set
        {
            if (SetProperty(ref _selectedFilter, value))
            {
                ApplyFilter();
            }
        }
    }

    public string SearchQuery
    {
        get => _searchQuery;
        set
        {
            if (SetProperty(ref _searchQuery, value))
            {
                ApplyFilter();
            }
        }
    }

    public string StatusMessage
    {
        get => _statusMessage;
        private set => SetProperty(ref _statusMessage, value);
    }

    public bool IsStatusOpen
    {
        get => _isStatusOpen;
        set => SetProperty(ref _isStatusOpen, value);
    }

    public bool IsEmpty
    {
        get => _isEmpty;
        private set => SetProperty(ref _isEmpty, value);
    }

    public bool HasEntries => _services.WatchHistory.Document.Entries.Count > 0;
    public bool IsHistoryPaused => _services.WatchHistory.Document.IsHistoryPaused;

    public RecentlyEnjoyedViewModel(AppServices services)
    {
        _services = services;
        Refresh();
    }

    public void RemoveEntry(HistoryCardItem card)
    {
        if (!_services.WatchHistory.RemoveEntry(card.Id))
        {
            StatusMessage = _services.WatchHistory.StatusMessage ?? "Could not remove history entry.";
            IsStatusOpen = true;
            return;
        }
        ApplyFilter();
    }

    public void HideFolderForEntry(HistoryCardItem card)
    {
        if (!card.IsLocalFile || string.IsNullOrWhiteSpace(card.ResumeTarget))
        {
            return;
        }
        string? dir = Path.GetDirectoryName(card.ResumeTarget);
        if (string.IsNullOrEmpty(dir))
        {
            return;
        }
        if (!_services.WatchHistory.AddHiddenFolder(dir))
        {
            StatusMessage = _services.WatchHistory.StatusMessage ?? "Could not hide folder.";
            IsStatusOpen = true;
            return;
        }
        RemoveEntry(card);
        StatusMessage = LocalizedStrings.IsChinese
            ? $"已隐藏文件夹：{dir}"
            : $"Hidden folder: {dir}";
        IsStatusOpen = true;
    }

    public void ClearHistory()
    {
        if (!_services.WatchHistory.ClearHistory())
        {
            StatusMessage = _services.WatchHistory.StatusMessage ?? "Could not clear watch history.";
            IsStatusOpen = true;
            return;
        }
        ApplyFilter();
    }

    public void TogglePauseHistory()
    {
        bool next = !_services.WatchHistory.Document.IsHistoryPaused;
        if (!_services.WatchHistory.SetPaused(next))
        {
            StatusMessage = _services.WatchHistory.StatusMessage ?? "Could not update history pause state.";
            IsStatusOpen = true;
            return;
        }
        OnPropertyChanged(nameof(IsHistoryPaused));
    }

    public void Refresh()
    {
        _services.WatchHistory.Load();
        if (!string.IsNullOrWhiteSpace(_services.WatchHistory.StatusMessage))
        {
            StatusMessage = _services.WatchHistory.StatusMessage!;
            IsStatusOpen = true;
        }
        else
        {
            StatusMessage = string.Empty;
            IsStatusOpen = false;
        }

        ApplyFilter();
    }

    private void ApplyFilter()
    {
        Items.Clear();
        string query = SearchQuery.Trim();
        int cAll = 0;
        int cWatching = 0;
        int cListening = 0;
        int cReading = 0;

        foreach (var entry in _services.WatchHistory.Document.Entries)
        {
            var channel = _services.Channels.FindByPluginId(entry.SourcePluginID);
            bool isPodcast = string.Equals(entry.SourceKind, "podcast", StringComparison.OrdinalIgnoreCase)
                || string.Equals(entry.SourcePluginID, "com.scenaplayer.plugin.podcasts", StringComparison.OrdinalIgnoreCase);
            bool isLocal = string.Equals(entry.SourceKind, "localFile", StringComparison.OrdinalIgnoreCase)
                || string.Equals(entry.SourcePluginID, "com.scenaplayer.plugin.library", StringComparison.OrdinalIgnoreCase)
                || (!string.IsNullOrWhiteSpace(entry.ResumeTarget)
                    && !entry.ResumeTarget.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
                    && !entry.ResumeTarget.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
                    && Path.IsPathRooted(entry.ResumeTarget));
            bool isStream = string.Equals(entry.SourceKind, "stream", StringComparison.OrdinalIgnoreCase);
            string group = isPodcast
                ? "listening"
                : channel?.Section switch
                {
                    ChannelSection.Listening => "listening",
                    ChannelSection.Reading => "reading",
                    _ => "watching",
                };

            cAll++;
            if (group == "listening") cListening++;
            else if (group == "reading") cReading++;
            else cWatching++;

            if (SelectedFilter != "all" && !string.Equals(group, SelectedFilter, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            if (!string.IsNullOrEmpty(query)
                && !entry.Title.Contains(query, StringComparison.OrdinalIgnoreCase)
                && !(entry.Subtitle?.Contains(query, StringComparison.OrdinalIgnoreCase) ?? false))
            {
                continue;
            }

            string imdbBadge = ResolveImdbBadge(entry, channel);
            string? resolvedArtwork = entry.ArtworkPathOrURL;
            if (string.IsNullOrWhiteSpace(resolvedArtwork) && isLocal && !string.IsNullOrWhiteSpace(entry.ResumeTarget))
            {
                resolvedArtwork = FindLocalPosterFallback(entry.ResumeTarget);
            }

            string sourceDisplay = channel?.Name
                ?? (isPodcast
                    ? LocalizedStrings.Get("nav_podcasts", LocalizedStrings.IsChinese ? "播客" : "Podcasts")
                    : (isStream
                        ? LocalizedStrings.Get("history_urlSource", LocalizedStrings.IsChinese ? "流媒体" : "Stream")
                        : LocalizedStrings.Get("history_localSource", LocalizedStrings.IsChinese ? "本地" : "Local")));
            string channelSlug = channel?.Slug ?? (isPodcast || isLocal || isStream ? string.Empty : ChannelIconService.NormalizeSlug(entry.SourcePluginID));

            Items.Add(new HistoryCardItem
            {
                Id = entry.Id,
                Title = entry.Title,
                Subtitle = entry.Subtitle ?? sourceDisplay,
                SourcePluginId = entry.SourcePluginID,
                SourceKind = entry.SourceKind,
                ChannelSlug = channelSlug,
                ChannelDisplayName = sourceDisplay,
                ResumeTarget = entry.ResumeTarget,
                PositionSeconds = entry.PositionSeconds,
                DurationSeconds = entry.DurationSeconds,
                IsCompleted = entry.IsCompleted,
                IsLocalFile = isLocal && !isPodcast && !isStream,
                ArtworkUrl = resolvedArtwork,
                CoverAspect = entry.CoverAspect ?? (isPodcast ? "square" : channel?.CoverAspect ?? (isLocal ? "poster" : "landscape")),
                CategoryGroup = group,
                RelativeTime = LibraryGroupingHelper.FormatLocalizedRelativeTime(entry.LastWatchedAt),
                ImdbBadge = imdbBadge,
                ChannelGlyph = isPodcast ? "\uE720" : (isLocal ? "\uE8B2" : (channel?.Glyph ?? "\uE7F4")),
            });
        }

        CountAll = cAll;
        CountWatching = cWatching;
        CountListening = cListening;
        CountReading = cReading;
        OnPropertyChanged(nameof(FilterAllLabel));
        OnPropertyChanged(nameof(FilterWatchingLabel));
        OnPropertyChanged(nameof(FilterListeningLabel));
        OnPropertyChanged(nameof(FilterReadingLabel));
        OnPropertyChanged(nameof(HasEntries));
        OnPropertyChanged(nameof(IsHistoryPaused));
        IsEmpty = Items.Count == 0;
        EnrichCardsAsync(Items.ToList(), Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread());
    }

    private static string? FindLocalPosterFallback(string filePath)
    {
        try
        {
            string? dir = Path.GetDirectoryName(filePath);
            if (string.IsNullOrEmpty(dir) || !Directory.Exists(dir))
            {
                return null;
            }
            string stem = Path.GetFileNameWithoutExtension(filePath);
            string[] candidates =
            [
                Path.Combine(dir, stem + "-poster.jpg"),
                Path.Combine(dir, "poster.jpg"),
                Path.Combine(dir, "poster.png"),
                Path.Combine(dir, "folder.jpg"),
            ];
            return candidates.FirstOrDefault(File.Exists);
        }
        catch
        {
            return null;
        }
    }

    private CancellationTokenSource? _enrichCts;

    private void EnrichCardsAsync(IReadOnlyList<HistoryCardItem> snapshot, Microsoft.UI.Dispatching.DispatcherQueue? dispatcher)
    {
        _enrichCts?.Cancel();
        var cts = new CancellationTokenSource();
        _enrichCts = cts;
        var targets = snapshot
            .Where(c => c.CategoryGroup == "watching" && (string.IsNullOrWhiteSpace(c.ImdbBadge) || !c.HasArtwork))
            .Take(16)
            .ToList();
        if (targets.Count == 0) return;

        _ = Task.Run(async () =>
        {
            foreach (var card in targets)
            {
                if (cts.IsCancellationRequested) break;
                try
                {
                    var (posterUrl, rating) = await _services.Ratings.TryEnrichPosterAndRatingAsync(card.Title, card.ResumeTarget, ct: cts.Token);
                    if (cts.IsCancellationRequested) break;
                    if (!string.IsNullOrWhiteSpace(posterUrl) || rating is > 0)
                    {
                        void Apply()
                        {
                            if (!string.IsNullOrWhiteSpace(posterUrl) && !card.HasArtwork)
                                card.ArtworkUrl = posterUrl;
                            if (rating is > 0 && string.IsNullOrWhiteSpace(card.ImdbBadge))
                                card.ImdbBadge = $"IMDb {rating.Value:0.0}";
                        }
                        if (dispatcher is not null) dispatcher.TryEnqueue(Apply);
                        else Apply();
                    }
                }
                catch { }
            }
        }, cts.Token);
    }

    private string ResolveImdbBadge(WatchHistoryEntry entry, ChannelInfo? channel)
    {
        string? imdbId = RatingsUrlHelper.ExtractImdbId(entry.ResumeTarget);
        if (imdbId is null)
        {
            return string.Empty;
        }
        var res = _services.Ratings.LookupIMDb(imdbId);
        if (res.Found && res.Record is not null)
        {
            return $"IMDb {res.Record.Rating:0.0}";
        }
        return string.Empty;
    }
}
