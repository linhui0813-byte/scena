using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed record SeasonChipItem(int? SeasonNumber, string Label);

public sealed class LibraryViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly List<LocalMediaItem> _allItems = [];
    private Dictionary<string, WatchHistoryEntry> _historyLookup = new(StringComparer.OrdinalIgnoreCase);
    private HashSet<string> _pinnedPaths = new(StringComparer.OrdinalIgnoreCase);
    private string _selectedFilter = "all";
    private string _searchQuery = string.Empty;
    private string? _activeShowKey;
    private string? _activeShowTitle;
    private int? _activeSeasonFilter;
    private LibraryCardEntry? _selectedCard;
    private LocalMediaItem? _selectedItem;
    private bool _isEmpty = true;
    private bool _isScanning;
    private bool _hasMediaItems;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private int _scanSequence;

    public ObservableCollection<LocalMediaItem> Items { get; } = [];
    public ObservableCollection<LibraryCardEntry> Cards { get; } = [];
    public ObservableCollection<SeasonChipItem> SeasonChips { get; } = [];
    public ObservableCollection<string> Folders { get; } = [];
    public ObservableCollection<string> SelectedGenreChips { get; } = [];
    public ObservableCollection<string> SelectedTagChips { get; } = [];
    public ObservableCollection<string> SelectedCastChips { get; } = [];
    public ObservableCollection<WatchAvailabilityProvider> AvailableProviders { get; } = [];
    private CancellationTokenSource? _ratingsCts;
    private ContextualRatingState? _selectedRatings;

    public string SelectedFilter
    {
        get => _selectedFilter;
        set
        {
            if (SetProperty(ref _selectedFilter, value))
            {
                _activeShowKey = null;
                _activeShowTitle = null;
                _activeSeasonFilter = null;
                OnPropertyChanged(nameof(IsDrilledIntoShow));
                OnPropertyChanged(nameof(ActiveShowTitle));
                OnPropertyChanged(nameof(HasSeasonChips));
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

    public string? ActiveShowTitle
    {
        get => _activeShowTitle;
        private set
        {
            if (SetProperty(ref _activeShowTitle, value))
            {
                OnPropertyChanged(nameof(IsDrilledIntoShow));
            }
        }
    }

    public bool IsDrilledIntoShow => !string.IsNullOrWhiteSpace(ActiveShowTitle);
    public bool HasSeasonChips => IsDrilledIntoShow && SeasonChips.Count > 1;

    public int? ActiveSeasonFilter
    {
        get => _activeSeasonFilter;
        set
        {
            if (SetProperty(ref _activeSeasonFilter, value))
            {
                ApplyFilter();
            }
        }
    }

    public LibraryCardEntry? SelectedCard
    {
        get => _selectedCard;
        set
        {
            if (SetProperty(ref _selectedCard, value))
            {
                SelectedItem = value?.PrimaryItem;
                OnPropertyChanged(nameof(SelectedIsWatched));
                OnPropertyChanged(nameof(SelectedMarkWatchedLabel));
            }
        }
    }

    public LocalMediaItem? SelectedItem
    {
        get => _selectedItem;
        set
        {
            if (SetProperty(ref _selectedItem, value))
            {
                SyncInspectorChips(value);
                OnPropertyChanged(nameof(HasSelectedItem));
                OnPropertyChanged(nameof(SelectedSubtitle));
                OnPropertyChanged(nameof(SelectedGenres));
                OnPropertyChanged(nameof(SelectedTags));
                OnPropertyChanged(nameof(SelectedCast));
                OnPropertyChanged(nameof(SelectedHasGenres));
                OnPropertyChanged(nameof(SelectedHasTags));
                OnPropertyChanged(nameof(SelectedHasCast));
                OnPropertyChanged(nameof(SelectedHasPlot));
                OnPropertyChanged(nameof(SelectedHasImdb));
                OnPropertyChanged(nameof(SelectedHasProviders));
                OnPropertyChanged(nameof(SelectedIsWatched));
                OnPropertyChanged(nameof(SelectedMarkWatchedLabel));
                _ = ResolveSelectedRatingsAsync(value);
            }
        }
    }

    public bool SelectedHasProviders => AvailableProviders.Count > 0;
    public ContextualRatingState? SelectedRatings => _selectedRatings;
    public Action<ContextualRatingState?>? ContextualRatingsChanged { get; set; }

    public Task<IReadOnlyList<RatingsSearchCandidate>> SearchFixMatchAsync(string query, CancellationToken ct = default)
    {
        string kind = SelectedItem?.Kind == "episode" ? "tv" : "movie";
        return _services.Ratings.SearchMatchesAsync(query, kind, SelectedItem?.Year, ct);
    }

    private async Task ResolveSelectedRatingsAsync(LocalMediaItem? item)
    {
        _ratingsCts?.Cancel();
        _ratingsCts = null;
        AvailableProviders.Clear();
        OnPropertyChanged(nameof(SelectedHasProviders));

        if (item is null)
        {
            _selectedRatings = null;
            ContextualRatingsChanged?.Invoke(null);
            return;
        }

        // Immediately publish synchronous local IMDb / pin snapshot so UI feels instant.
        var pin = _services.Ratings.GetPin(LocalLibraryService.BuildPinSubjectKey(item.FilePath));
        var quick = new ContextualRatingState(
            Title: item.DisplayTitle,
            Year: item.Year,
            ImdbId: pin?.ImdbId ?? item.ImdbId,
            ImdbRating: item.ImdbRating,
            ImdbVotes: item.ImdbVotes,
            DoubanId: pin?.DoubanId,
            DoubanRating: pin?.DoubanScore,
            DoubanVotes: pin?.DoubanVotes,
            DoubanSearchUrl: RatingsUrlHelper.BuildDoubanSearchUrl(item.DisplayTitle, null),
            Providers: []);
        _selectedRatings = quick;
        ContextualRatingsChanged?.Invoke(quick);

        var cts = new CancellationTokenSource();
        _ratingsCts = cts;
        try
        {
            var resolved = await _services.Ratings.ResolveMediaRatingsAsync(
                title: item.DisplayTitle,
                year: item.Year,
                kind: item.Kind == "episode" ? "tv" : "movie",
                knownImdbId: item.ImdbId,
                knownTmdbId: item.TmdbId,
                subjectPinKey: LocalLibraryService.BuildPinSubjectKey(item.FilePath),
                ct: cts.Token);
            if (cts.IsCancellationRequested || SelectedItem?.FilePath != item.FilePath) return;
            _selectedRatings = resolved;
            AvailableProviders.Clear();
            foreach (var p in resolved.Providers)
            {
                AvailableProviders.Add(p);
            }
            OnPropertyChanged(nameof(SelectedHasProviders));
            ContextualRatingsChanged?.Invoke(resolved);
        }
        catch (OperationCanceledException)
        {
        }
        catch
        {
            // Keep synchronous quick snapshot on transient network failure.
        }
    }

    public bool HasSelectedItem => SelectedItem is not null;
    public bool SelectedHasGenres => SelectedGenreChips.Count > 0;
    public bool SelectedHasTags => SelectedTagChips.Count > 0;
    public bool SelectedHasCast => SelectedCastChips.Count > 0;
    public bool SelectedHasPlot => !string.IsNullOrWhiteSpace(SelectedItem?.Plot);
    public bool SelectedHasImdb => !string.IsNullOrWhiteSpace(SelectedItem?.FormattedImdbBadge);

    public bool SelectedIsWatched =>
        LibraryGroupingHelper.ComputeSelectionIsWatched(SelectedCard, _historyLookup);

    public string SelectedMarkWatchedLabel => SelectedIsWatched
        ? LocalizedStrings.Get("library_markUnwatchedShort", LocalizedStrings.IsChinese ? "标为未看" : "Mark Unwatched")
        : LocalizedStrings.Get("library_markWatchedShort", LocalizedStrings.IsChinese ? "标为已看" : "Mark Watched");

    public string SelectedSubtitle => SelectedItem is null
        ? string.Empty
        : SelectedItem.Kind switch
        {
            "episode" => (LocalizedStrings.IsChinese
                ? $"第 {SelectedItem.Season ?? 0} 季 · 第 {SelectedItem.Episode ?? 0} 集"
                : $"Season {SelectedItem.Season ?? 0}, Episode {SelectedItem.Episode ?? 0}") +
                (string.IsNullOrWhiteSpace(SelectedItem.EpisodeTitle) ? string.Empty : $" · {SelectedItem.EpisodeTitle}"),
            "movie" when SelectedItem.Year is > 0 => $"{LocalizedStrings.Get("library_filterMovies", LocalizedStrings.IsChinese ? "电影" : "Movie")} · {SelectedItem.Year}",
            "audio" => LocalizedStrings.Get("library_filterAudio", LocalizedStrings.IsChinese ? "音频" : "Audio"),
            _ => SelectedItem.FileName,
        };

    public string FixMatchSubjectKey => SelectedItem is null
        ? string.Empty
        : LocalLibraryService.BuildPinSubjectKey(SelectedItem.FilePath);

    public UserPinRecord? GetCurrentPin()
    {
        if (SelectedItem is null) return null;
        return _services.Ratings.GetPin(FixMatchSubjectKey);
    }

    public bool SaveFixMatchPin(string? imdbId, long? tmdbId, double? doubanScore, out string? error)
    {
        error = null;
        if (SelectedItem is null)
        {
            error = "No media item selected.";
            return false;
        }
        string? normalizedImdb = string.IsNullOrWhiteSpace(imdbId) ? null : imdbId.Trim().ToLowerInvariant();
        if (normalizedImdb is not null && !System.Text.RegularExpressions.Regex.IsMatch(normalizedImdb, @"^tt\d{5,12}$"))
        {
            error = LocalizedStrings.Get("library_fixMatchInvalidIMDbID", "IMDb ID must start with tt followed by digits (e.g., tt1375666).");
            return false;
        }
        if (doubanScore is < 0 or > 10)
        {
            error = LocalizedStrings.Get("library_fixMatchInvalidScore", "Enter a valid score between 0 and 10.");
            return false;
        }
        var pin = new UserPinRecord
        {
            SubjectKey = FixMatchSubjectKey,
            ImdbId = normalizedImdb,
            TmdbId = tmdbId,
            TmdbType = SelectedItem.Kind == "episode" ? "tv" : "movie",
            DoubanScore = doubanScore,
            LockedAtEpoch = DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
        };
        bool ok = _services.Ratings.PutPin(pin, out error);
        if (ok)
        {
            ShowError(LocalizedStrings.Get("library_fixMatchAppliedMatch", "Match saved."));
            _ = ReloadAsync();
        }
        return ok;
    }

    public bool ClearFixMatchPin(out string? error)
    {
        error = null;
        if (SelectedItem is null) return false;
        bool ok = _services.Ratings.DeletePin(FixMatchSubjectKey, out error);
        if (ok)
        {
            _ = ReloadAsync();
        }
        return ok;
    }

    public string SelectedGenres => SelectedItem is { Genres.Count: > 0 }
        ? string.Join(" · ", SelectedItem.Genres)
        : "—";

    public string SelectedTags => SelectedItem is { SourceTags.Count: > 0 }
        ? string.Join(" · ", SelectedItem.SourceTags)
        : "—";

    public string SelectedCast => SelectedItem is { Cast.Count: > 0 }
        ? string.Join(", ", SelectedItem.Cast.Take(8).Select(c => string.IsNullOrWhiteSpace(c.Role) ? c.Name : $"{c.Name} ({c.Role})"))
        : "—";

    public bool IsScanning
    {
        get => _isScanning;
        private set => SetProperty(ref _isScanning, value);
    }

    public bool IsEmpty
    {
        get => _isEmpty;
        private set
        {
            if (SetProperty(ref _isEmpty, value))
            {
                OnPropertyChanged(nameof(EmptyTitleText));
                OnPropertyChanged(nameof(EmptySubtitleText));
            }
        }
    }

    public string EmptyTitleText
    {
        get
        {
            if (_hasMediaItems && !string.IsNullOrWhiteSpace(SearchQuery))
            {
                return LocalizedStrings.Get("library_emptySearchTitle", LocalizedStrings.IsChinese ? "无匹配媒体" : "No Matching Media");
            }
            return SelectedFilter switch
            {
                "movies" => LocalizedStrings.Get("library_emptyMovies", LocalizedStrings.IsChinese ? "暂无电影" : "No Movies"),
                "tv" => LocalizedStrings.Get("library_emptyTVShows", LocalizedStrings.IsChinese ? "暂无剧集" : "No TV Shows"),
                "audio" => LocalizedStrings.Get("library_emptyAudio", LocalizedStrings.IsChinese ? "没有音频文件" : "No Audio Files"),
                _ when _hasMediaItems => LocalizedStrings.Get("library_emptySearchTitle", LocalizedStrings.IsChinese ? "无匹配媒体" : "No Matching Media"),
                _ => LocalizedStrings.Get("library_emptyAllTitle", LocalizedStrings.IsChinese ? "暂无本地媒体" : "No Local Media Yet"),
            };
        }
    }

    public string EmptySubtitleText
    {
        get
        {
            if (_hasMediaItems && !string.IsNullOrWhiteSpace(SearchQuery))
            {
                return LocalizedStrings.IsChinese
                    ? "没有符合当前筛选条件或搜索关键词的内容，请尝试清空搜索或切换标签。"
                    : "No items match the active category filter or search query. Try clearing your search or switching tabs.";
            }
            return SelectedFilter switch
            {
                "movies" => LocalizedStrings.Get("library_emptyMoviesHint", "Add a folder containing movie files or tag files with movie.nfo."),
                "tv" => LocalizedStrings.Get("library_emptyTVShowsHint", "Use S01E01, 1x02, or Season folders to organize episodes."),
                "audio" => LocalizedStrings.Get("library_emptyAudioHint", "Add a folder containing audio files such as MP3, M4A, FLAC, WAV, or AIFF."),
                _ => LocalizedStrings.IsChinese
                    ? "添加包含电影、剧集或音频文件的文件夹；本地 .nfo 元数据与海报将通过 Rust 核心解析。"
                    : "Add a folder with movies, TV episodes, or audio files. Sidecar .nfo metadata and poster.jpg artwork are parsed locally via Rust core.",
            };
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

    public LibraryViewModel(AppServices services)
    {
        _services = services;
    }

    public void ShowError(string message)
    {
        StatusMessage = message;
        IsStatusOpen = true;
    }

    public void OpenShowDrillIn(LibraryCardEntry showCard)
    {
        if (!showCard.IsShowGroup)
        {
            return;
        }
        _activeShowKey = showCard.GroupKey;
        ActiveShowTitle = showCard.DisplayTitle;
        _activeSeasonFilter = null;
        RebuildSeasonChips(showCard.GroupKey);
        ApplyFilter();
    }

    public void ExitShowDrillIn()
    {
        _activeShowKey = null;
        ActiveShowTitle = null;
        _activeSeasonFilter = null;
        SeasonChips.Clear();
        OnPropertyChanged(nameof(HasSeasonChips));
        ApplyFilter();
    }

    private void RebuildSeasonChips(string showKey)
    {
        SeasonChips.Clear();
        var seasons = LibraryGroupingHelper.GetSeasonsForShow(_allItems, showKey);
        SeasonChips.Add(new SeasonChipItem(null, LocalizedStrings.Get("history_filterAll", LocalizedStrings.IsChinese ? "全部" : "All")));
        foreach (int s in seasons)
        {
            SeasonChips.Add(new SeasonChipItem(
                s,
                LocalizedStrings.Format("library_seasonNumberFormat", LocalizedStrings.IsChinese ? "第 {0} 季" : "Season {0}", s)));
        }
        OnPropertyChanged(nameof(HasSeasonChips));
    }

    public double? GetResumePosition(string filePath)
    {
        string key = LibraryGroupingHelper.NormalizeMediaKey(filePath);
        if (_historyLookup.TryGetValue(key, out var entry))
        {
            return WatchHistoryService.ResolveResumePosition(entry.PositionSeconds, entry.IsCompleted);
        }
        return null;
    }

    public void MarkCompleted(LibraryCardEntry card, bool completed)
    {
        var targets = LibraryGroupingHelper.ResolveEpisodesToMark(card, completed, _historyLookup);
        foreach (var target in targets)
        {
            _services.WatchHistory.SetLocalMediaCompleted(target.FilePath, completed, target.DisplayTitle, target.PosterPath);
        }
        RefreshHistoryLookup();
        ApplyFilter();
    }

    public bool SendToVideoWall(LocalMediaItem item)
    {
        var added = _services.VideoWall.AddTile(item.DisplayTitle, item.FilePath, "local");
        if (added is null)
        {
            ShowError(_services.VideoWall.StatusMessage ?? "Could not add tile to Video Wall.");
            return false;
        }
        return true;
    }

    public void AddFolder(string folderPath)
    {
        if (string.IsNullOrWhiteSpace(folderPath))
        {
            return;
        }
        if (!_services.Preferences.Update(p =>
            {
                if (!p.LibraryFolders.Contains(folderPath, StringComparer.OrdinalIgnoreCase))
                {
                    p.LibraryFolders.Add(folderPath);
                }
            }))
        {
            ShowError("Failed to save library folder. Preferences file may be locked or corrupt.");
            return;
        }
        _ = ReloadAsync();
    }

    public void RemoveFolder(string folderPath)
    {
        if (!_services.Preferences.Update(p =>
                p.LibraryFolders.RemoveAll(f => string.Equals(f, folderPath, StringComparison.OrdinalIgnoreCase))))
        {
            ShowError("Failed to remove library folder. Preferences file may be locked or corrupt.");
            return;
        }
        _ = ReloadAsync();
    }

    public void Reload() => _ = ReloadAsync();

    public async Task ReloadAsync()
    {
        int seq = Interlocked.Increment(ref _scanSequence);
        Folders.Clear();
        foreach (string folder in _services.Preferences.Current.LibraryFolders)
        {
            Folders.Add(folder);
        }

        if (!_services.Kernel.IsAvailable)
        {
            IsScanning = false;
            _allItems.Clear();
            StatusMessage = _services.Kernel.UnavailableReason ?? "Native core unavailable; filename/NFO parsing paused.";
            IsStatusOpen = true;
            ApplyFilter();
            return;
        }

        StatusMessage = string.Empty;
        IsStatusOpen = false;
        IsScanning = true;

        var extraHidden = _services.WatchHistory.Document.HiddenFolderPaths.ToList();
        List<LocalMediaItem> scanned;
        IReadOnlyList<UserPinRecord> allPins;
        try
        {
            (scanned, allPins) = await Task.Run(() => (
                _services.Library.ScanFolders(extraHidden),
                _services.Ratings.ListPins()));
        }
        catch (Exception ex)
        {
            if (seq == Volatile.Read(ref _scanSequence))
            {
                IsScanning = false;
                ShowError($"Library scan failed: {ex.Message}");
            }
            return;
        }

        if (seq != Volatile.Read(ref _scanSequence))
        {
            return;
        }

        _allItems.Clear();
        _allItems.AddRange(scanned);
        RefreshHistoryLookup();
        RefreshPinnedLookup(allPins);
        ApplyFilter();
        IsScanning = false;
    }

    private void RefreshHistoryLookup()
    {
        _services.WatchHistory.Load();
        _historyLookup = LibraryGroupingHelper.BuildLocalHistoryLookup(_services.WatchHistory.Document.Entries);
    }

    private void RefreshPinnedLookup(IReadOnlyList<UserPinRecord> allPins)
    {
        var pinKeys = new HashSet<string>(
            allPins.Select(p => p.SubjectKey).Where(k => !string.IsNullOrWhiteSpace(k)),
            StringComparer.OrdinalIgnoreCase);
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in _allItems)
        {
            string subjectKey = LocalLibraryService.BuildPinSubjectKey(item.FilePath);
            if (pinKeys.Contains(subjectKey))
            {
                set.Add(LibraryGroupingHelper.NormalizeMediaKey(item.FilePath));
            }
        }
        _pinnedPaths = set;
    }

    private void SyncInspectorChips(LocalMediaItem? item)
    {
        SelectedGenreChips.Clear();
        SelectedTagChips.Clear();
        SelectedCastChips.Clear();
        if (item is not null)
        {
            foreach (string g in item.Genres.Take(8))
            {
                if (!string.IsNullOrWhiteSpace(g)) SelectedGenreChips.Add(g.Trim());
            }
            foreach (string t in item.SourceTags.Take(8))
            {
                if (!string.IsNullOrWhiteSpace(t)) SelectedTagChips.Add(t.Trim());
            }
            foreach (var c in item.Cast.Take(10))
            {
                string label = string.IsNullOrWhiteSpace(c.Role) ? c.Name : $"{c.Name} · {c.Role}";
                if (!string.IsNullOrWhiteSpace(label)) SelectedCastChips.Add(label);
            }
        }
    }

    private void ApplyFilter()
    {
        string? previousKey = SelectedCard?.GroupKey;
        Items.Clear();
        Cards.Clear();

        var built = LibraryGroupingHelper.BuildLibraryCards(
            _allItems,
            _historyLookup,
            _pinnedPaths,
            SelectedFilter,
            SearchQuery,
            _activeShowKey,
            ActiveSeasonFilter);

        foreach (var card in built)
        {
            Cards.Add(card);
            if (card.IsShowGroup)
            {
                foreach (var ep in card.ShowEpisodes)
                {
                    Items.Add(ep);
                }
            }
            else if (card.PrimaryItem is not null)
            {
                Items.Add(card.PrimaryItem);
            }
        }

        _hasMediaItems = _allItems.Count > 0;
        OnPropertyChanged(nameof(EmptyTitleText));
        OnPropertyChanged(nameof(EmptySubtitleText));
        IsEmpty = Cards.Count == 0;

        LibraryCardEntry? restored = previousKey is not null
            ? Cards.FirstOrDefault(c => string.Equals(c.GroupKey, previousKey, StringComparison.OrdinalIgnoreCase))
            : null;
        SelectedCard = restored ?? Cards.FirstOrDefault();
    }
}
