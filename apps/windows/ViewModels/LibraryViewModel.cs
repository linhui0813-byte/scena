using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class LibraryViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly List<LocalMediaItem> _allItems = [];
    private string _selectedFilter = "all";
    private string _searchQuery = string.Empty;
    private LocalMediaItem? _selectedItem;
    private bool _isEmpty = true;
    private bool _isScanning;
    private bool _hasMediaItems;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private int _scanSequence;

    public ObservableCollection<LocalMediaItem> Items { get; } = [];
    public ObservableCollection<string> Folders { get; } = [];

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

    public LocalMediaItem? SelectedItem
    {
        get => _selectedItem;
        set
        {
            if (SetProperty(ref _selectedItem, value))
            {
                OnPropertyChanged(nameof(HasSelectedItem));
                OnPropertyChanged(nameof(SelectedSubtitle));
                OnPropertyChanged(nameof(SelectedGenres));
                OnPropertyChanged(nameof(SelectedTags));
                OnPropertyChanged(nameof(SelectedCast));
            }
        }
    }

    public bool HasSelectedItem => SelectedItem is not null;

    public string SelectedSubtitle => SelectedItem is null
        ? string.Empty
        : SelectedItem.Kind switch
        {
            "episode" => (LocalizedStrings.IsChinese
                ? $"第 {SelectedItem.Season ?? 0} 季 · 第 {SelectedItem.Episode ?? 0} 集"
                : $"Season {SelectedItem.Season ?? 0}, Episode {SelectedItem.Episode ?? 0}") +
                (string.IsNullOrWhiteSpace(SelectedItem.EpisodeTitle) ? string.Empty : $" · {SelectedItem.EpisodeTitle}"),
            "movie" when SelectedItem.Year is > 0 => $"{(LocalizedStrings.IsChinese ? "电影" : "Movie")} · {SelectedItem.Year}",
            "audio" => LocalizedStrings.IsChinese ? "音频轨道" : "Audio Track",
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

    public string EmptyTitleText => _hasMediaItems ? "No Matching Media" : "No Local Media Yet";

    public string EmptySubtitleText => _hasMediaItems
        ? "No items match the active category filter or search query. Try clearing your search or switching tabs."
        : "Add a folder with movies, TV episodes, or audio files. Sidecar .nfo metadata and poster.jpg artwork are parsed locally via Rust core.";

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
        try
        {
            scanned = await Task.Run(() => _services.Library.ScanFolders(extraHidden));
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
        ApplyFilter();
        IsScanning = false;
    }

    private void ApplyFilter()
    {
        string? previousPath = SelectedItem?.FilePath;
        Items.Clear();
        string query = SearchQuery.Trim();
        IEnumerable<LocalMediaItem> filtered = _allItems.Where(item =>
        {
            if (SelectedFilter == "movies" && item.Kind != "movie") return false;
            if (SelectedFilter == "tv" && item.Kind != "episode") return false;
            if (SelectedFilter == "audio" && item.Kind != "audio") return false;
            if (!string.IsNullOrEmpty(query)
                && !item.DisplayTitle.Contains(query, StringComparison.OrdinalIgnoreCase)
                && !item.FileName.Contains(query, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            return true;
        });

        // Group TV episodes cleanly by show title → season → episode number.
        if (SelectedFilter == "tv")
        {
            filtered = filtered
                .OrderBy(i => i.DisplayTitle, StringComparer.OrdinalIgnoreCase)
                .ThenBy(i => i.Season ?? int.MaxValue)
                .ThenBy(i => i.Episode ?? int.MaxValue);
        }

        foreach (var item in filtered)
        {
            Items.Add(item);
        }

        _hasMediaItems = _allItems.Count > 0;
        OnPropertyChanged(nameof(EmptyTitleText));
        OnPropertyChanged(nameof(EmptySubtitleText));
        IsEmpty = Items.Count == 0;
        SelectedItem = LocalLibraryService.ResolveSelectionByFilePath(Items, previousPath);
    }
}
