using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class HistoryCardItem
{
    public string Id { get; init; } = string.Empty;
    public string Title { get; init; } = string.Empty;
    public string Subtitle { get; init; } = string.Empty;
    public string SourcePluginId { get; init; } = string.Empty;
    public string SourceKind { get; init; } = "webChannel";
    public string ResumeTarget { get; init; } = string.Empty;
    public double? PositionSeconds { get; init; }
    public bool IsCompleted { get; init; }
    public double? ResumePositionSeconds => WatchHistoryService.ResolveResumePosition(PositionSeconds, IsCompleted);
    public string? ArtworkUrl { get; init; }
    public string CoverAspect { get; init; } = "landscape";
    public string CategoryGroup { get; init; } = "watching";
    public string RelativeTime { get; init; } = string.Empty;
    public string ImdbBadge { get; init; } = string.Empty;
    public bool HasImdbBadge => !string.IsNullOrEmpty(ImdbBadge);
    // Uniform outer card dimensions prevent WinUI ItemsWrapGrid from clipping wider cards
    // or misaligning shorter rows; artwork scales cleanly inside the 228x140 slot.
    public double CardWidth => 248;
    public double ArtHeight => 140;
    public double ArtWidth => CoverAspect switch
    {
        "poster" => 94,
        "square" => 140,
        _ => 228,
    };
    public bool IsPoster => string.Equals(CoverAspect, "poster", StringComparison.OrdinalIgnoreCase);
    public bool HasArtwork => !string.IsNullOrEmpty(ArtworkUrl) && Uri.TryCreate(ArtworkUrl, UriKind.Absolute, out _);
    public string ChannelGlyph { get; init; } = "\uE7F4";
}

public sealed class RecentlyEnjoyedViewModel : ObservableObject
{
    private readonly AppServices _services;
    private string _selectedFilter = "all";
    private string _searchQuery = string.Empty;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private bool _isEmpty = true;

    public ObservableCollection<HistoryCardItem> Items { get; } = [];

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
        foreach (var entry in _services.WatchHistory.Document.Entries)
        {
            var channel = _services.Channels.FindByPluginId(entry.SourcePluginID);
            bool isPodcast = string.Equals(entry.SourceKind, "podcast", StringComparison.OrdinalIgnoreCase)
                || string.Equals(entry.SourcePluginID, "com.scenaplayer.plugin.podcasts", StringComparison.OrdinalIgnoreCase);
            bool isLocal = string.Equals(entry.SourceKind, "localFile", StringComparison.OrdinalIgnoreCase)
                || string.Equals(entry.SourcePluginID, "com.scenaplayer.plugin.library", StringComparison.OrdinalIgnoreCase);
            string group = isPodcast
                ? "listening"
                : channel?.Section switch
                {
                    ChannelSection.Listening => "listening",
                    ChannelSection.Reading => "reading",
                    _ => "watching",
                };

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

            Items.Add(new HistoryCardItem
            {
                Id = entry.Id,
                Title = entry.Title,
                Subtitle = entry.Subtitle ?? channel?.Name ?? (isPodcast ? "Podcast" : "Local"),
                SourcePluginId = entry.SourcePluginID,
                SourceKind = entry.SourceKind,
                ResumeTarget = entry.ResumeTarget,
                PositionSeconds = entry.PositionSeconds,
                IsCompleted = entry.IsCompleted,
                ArtworkUrl = resolvedArtwork,
                CoverAspect = entry.CoverAspect ?? (isPodcast ? "square" : channel?.CoverAspect ?? (isLocal ? "poster" : "landscape")),
                CategoryGroup = group,
                RelativeTime = FormatRelativeTime(entry.LastWatchedAt),
                ImdbBadge = imdbBadge,
                ChannelGlyph = isPodcast ? "\uE720" : (isLocal ? "\uE8B2" : (channel?.Glyph ?? "\uE7F4")),
            });
        }

        OnPropertyChanged(nameof(HasEntries));
        OnPropertyChanged(nameof(IsHistoryPaused));
        IsEmpty = Items.Count == 0;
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

    private string ResolveImdbBadge(WatchHistoryEntry entry, ChannelInfo? channel)
    {
        if (channel is not { MediaKind: "movie_or_tv" })
        {
            return string.Empty;
        }
        if (entry.ResumeTarget.Contains("imdb.com/title/tt", StringComparison.OrdinalIgnoreCase))
        {
            var res = _services.Ratings.LookupIMDb(entry.ResumeTarget);
            if (res.Found && res.Record is not null)
            {
                return $"IMDb {res.Record.Rating:0.0}";
            }
        }
        return string.Empty;
    }

    private static string FormatRelativeTime(string iso)
    {
        if (!DateTimeOffset.TryParse(iso, out var ts))
        {
            return string.Empty;
        }
        var age = DateTimeOffset.UtcNow - ts;
        if (age.TotalMinutes < 1) return LocalizedStrings.Get("history_justNow", "Just now");
        if (age.TotalHours < 1) return $"{(int)age.TotalMinutes}m ago";
        if (age.TotalDays < 1) return $"{(int)age.TotalHours}h ago";
        if (age.TotalDays < 14) return $"{(int)age.TotalDays}d ago";
        return $"{(int)(age.TotalDays / 7)}w ago";
    }
}
