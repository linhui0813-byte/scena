using System.Collections.ObjectModel;
using System.Globalization;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class PodcastShowItemVm : ObservableObject
{
    private int _unplayedCount;
    public PodcastShow Show { get; }
    public string Id => Show.Id;
    public string Title => Show.Title;
    public string Author => Show.Author;
    public string Summary => Show.Summary;
    public string? ArtworkUrl => Show.ArtworkUrl;

    public int UnplayedCount
    {
        get => _unplayedCount;
        set
        {
            if (SetProperty(ref _unplayedCount, value))
            {
                OnPropertyChanged(nameof(HasUnplayed));
                OnPropertyChanged(nameof(UnplayedLabel));
            }
        }
    }

    public bool HasUnplayed => UnplayedCount > 0;
    public string UnplayedLabel => UnplayedCount > 99 ? "99+" : UnplayedCount.ToString();

    public PodcastShowItemVm(PodcastShow show, int unplayedCount)
    {
        Show = show;
        _unplayedCount = unplayedCount;
    }
}

public sealed class PodcastEpisodeItemVm : ObservableObject
{
    private bool _isPlayed;
    private bool _isDownloaded;
    private bool _isDownloading;
    private bool _isNotesExpanded;
    private double _resumeSeconds;

    public PodcastEpisode Episode { get; }
    public string Id => Episode.Id;
    public string Title => Episode.Title;
    public string Summary => Episode.Summary;
    public string AudioUrl => Episode.AudioUrl;
    public string? ArtworkUrl { get; }
    public string DurationLabel => Episode.DurationLabel;
    public string ShowNotesText =>
        string.IsNullOrWhiteSpace(Episode.ShowNotes) ? Episode.Summary : Episode.ShowNotes!;
    public bool HasShowNotes => !string.IsNullOrWhiteSpace(ShowNotesText);

    public string PublishedDateLabel
    {
        get
        {
            if (Episode.PubDateEpoch is > 0)
            {
                return DateTimeOffset.FromUnixTimeSeconds(Episode.PubDateEpoch.Value).LocalDateTime.ToString("MMM d, yyyy", CultureInfo.CurrentCulture);
            }
            if (!string.IsNullOrWhiteSpace(Episode.PubDateIso) && DateTimeOffset.TryParse(Episode.PubDateIso, out var dt))
            {
                return dt.LocalDateTime.ToString("MMM d, yyyy", CultureInfo.CurrentCulture);
            }
            return string.Empty;
        }
    }

    public bool HasPublishedDate => !string.IsNullOrEmpty(PublishedDateLabel);

    public bool IsPlayed
    {
        get => _isPlayed;
        set
        {
            if (SetProperty(ref _isPlayed, value))
            {
                OnPropertyChanged(nameof(IsUnplayed));
                OnPropertyChanged(nameof(RowOpacity));
                OnPropertyChanged(nameof(MarkPlayedMenuLabel));
            }
        }
    }

    public bool IsUnplayed => !IsPlayed;
    public double RowOpacity => IsPlayed ? 0.62 : 1.0;
    public string MarkPlayedMenuLabel => IsPlayed
        ? (LocalizedStrings.Get("podcasts_winPodcastsviewmodelMarkUnplayed", "Mark Unplayed"))
        : (LocalizedStrings.Get("podcasts_winPodcastsviewmodelMarkPlayed", "Mark Played"));

    public double ResumeSeconds
    {
        get => _resumeSeconds;
        set
        {
            if (SetProperty(ref _resumeSeconds, value))
            {
                OnPropertyChanged(nameof(HasResumeBadge));
                OnPropertyChanged(nameof(ResumeBadgeLabel));
            }
        }
    }

    public bool HasResumeBadge => !IsPlayed && ResumeSeconds > 10;
    public string ResumeBadgeLabel => LocalizedStrings.Format("podcasts_winPodcastsviewmodelResume0", "Resume {0}", SubtitleOverlayHelper.FormatTimestamp(ResumeSeconds));

    public bool IsDownloaded
    {
        get => _isDownloaded;
        set
        {
            if (SetProperty(ref _isDownloaded, value))
            {
                OnPropertyChanged(nameof(DownloadGlyph));
                OnPropertyChanged(nameof(ShowDownloadButton));
                OnPropertyChanged(nameof(ShowDeleteDownloadButton));
            }
        }
    }

    public bool IsDownloading
    {
        get => _isDownloading;
        set
        {
            if (SetProperty(ref _isDownloading, value))
            {
                OnPropertyChanged(nameof(ShowDownloadButton));
            }
        }
    }

    public bool ShowDownloadButton => !IsDownloaded && !IsDownloading;
    public bool ShowDeleteDownloadButton => IsDownloaded && !IsDownloading;
    public string DownloadGlyph => IsDownloaded ? "\uE73E" : "\uE896";

    public bool IsNotesExpanded
    {
        get => _isNotesExpanded;
        set => SetProperty(ref _isNotesExpanded, value);
    }

    public PodcastEpisodeItemVm(
        PodcastEpisode episode,
        string? showArtworkFallback,
        bool isPlayed,
        double resumeSeconds,
        bool isDownloaded)
    {
        Episode = episode;
        ArtworkUrl = !string.IsNullOrWhiteSpace(episode.ArtworkUrl) ? episode.ArtworkUrl : showArtworkFallback;
        _isPlayed = isPlayed;
        _resumeSeconds = resumeSeconds;
        _isDownloaded = isDownloaded;
    }
}

public sealed class PodcastsViewModel : ObservableObject
{
    private readonly AppServices _services;

    private string _feedInput = string.Empty;
    private string _episodeFilter = "all"; // all | unplayed | downloaded
    private string _episodeSearchQuery = string.Empty;
    private PodcastShowItemVm? _selectedShowItem;
    private PodcastEpisode? _activeEpisode;
    private string? _activeEpisodeArtwork;
    private string _activeShowTitle = string.Empty;
    private bool _isActiveNotesDrawerOpen;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private bool _isBusy;
    private bool _isPlaying;
    private bool _isScrubbing;
    private double _positionSeconds;
    private double _durationSeconds;
    private double _speed = 1.0;
    private string _activeNavKey = string.Empty;
    private bool _visitRecorded;
    private double _lastRecordedPosition = -1;
    private double _lastKnownDuration;
    private double? _pendingResumePositionSeconds;

    public ObservableCollection<PodcastShowItemVm> Shows { get; } = [];
    public ObservableCollection<PodcastEpisodeItemVm> Episodes { get; } = [];

    public string FeedInput { get => _feedInput; set => SetProperty(ref _feedInput, value); }

    public string EpisodeFilter
    {
        get => _episodeFilter;
        set
        {
            if (SetProperty(ref _episodeFilter, value)) RefreshEpisodes();
        }
    }

    public string EpisodeSearchQuery
    {
        get => _episodeSearchQuery;
        set
        {
            if (SetProperty(ref _episodeSearchQuery, value)) RefreshEpisodes();
        }
    }

    public PodcastShowItemVm? SelectedShowItem
    {
        get => _selectedShowItem;
        set
        {
            if (SetProperty(ref _selectedShowItem, value))
            {
                OnPropertyChanged(nameof(SelectedShow));
                OnPropertyChanged(nameof(HasSelectedShow));
                RefreshEpisodes();
            }
        }
    }

    public PodcastShow? SelectedShow => SelectedShowItem?.Show;
    public bool HasSelectedShow => SelectedShow is not null;
    public bool HasShows => Shows.Count > 0;
    public bool HasNoShows => Shows.Count == 0;

    public PodcastEpisode? ActiveEpisode
    {
        get => _activeEpisode;
        private set
        {
            if (SetProperty(ref _activeEpisode, value))
            {
                OnPropertyChanged(nameof(HasActiveEpisode));
                OnPropertyChanged(nameof(ActiveShowNotes));
            }
        }
    }

    public string? ActiveEpisodeArtwork
    {
        get => _activeEpisodeArtwork;
        private set => SetProperty(ref _activeEpisodeArtwork, value);
    }

    public bool HasActiveEpisode => ActiveEpisode is not null;
    public string ActiveShowTitle { get => _activeShowTitle; private set => SetProperty(ref _activeShowTitle, value); }
    public bool IsActiveNotesDrawerOpen { get => _isActiveNotesDrawerOpen; set => SetProperty(ref _isActiveNotesDrawerOpen, value); }
    public string ActiveShowNotes =>
        string.IsNullOrWhiteSpace(ActiveEpisode?.ShowNotes)
            ? (ActiveEpisode?.Summary ?? string.Empty)
            : ActiveEpisode!.ShowNotes!;

    public string StatusMessage { get => _statusMessage; set => SetProperty(ref _statusMessage, value); }
    public bool IsStatusOpen { get => _isStatusOpen; set => SetProperty(ref _isStatusOpen, value); }
    public bool IsBusy { get => _isBusy; private set => SetProperty(ref _isBusy, value); }

    public bool IsPlaying
    {
        get => _isPlaying;
        set { if (SetProperty(ref _isPlaying, value)) OnPropertyChanged(nameof(PlayPauseGlyph)); }
    }

    public string PlayPauseGlyph => IsPlaying ? "\uE769" : "\uE768";

    public double PositionSeconds
    {
        get => _positionSeconds;
        set { if (SetProperty(ref _positionSeconds, value)) OnPropertyChanged(nameof(PositionLabel)); }
    }

    public double DurationSeconds
    {
        get => _durationSeconds;
        set
        {
            double safe = Math.Max(0, double.IsFinite(value) ? value : 0);
            if (SetProperty(ref _durationSeconds, safe))
            {
                OnPropertyChanged(nameof(DurationLabel));
                OnPropertyChanged(nameof(SeekMaximum));
            }
        }
    }

    public double SeekMaximum => DurationSeconds > 0 ? DurationSeconds : 1.0;
    public string PositionLabel => SubtitleOverlayHelper.FormatTimestamp(PositionSeconds);
    public string DurationLabel => SubtitleOverlayHelper.FormatTimestamp(DurationSeconds);
    public bool IsScrubbing { get => _isScrubbing; set => _isScrubbing = value; }

    public double Speed
    {
        get => _speed;
        set
        {
            double clamped = MpvPlayerService.ClampSpeed(value);
            if (SetProperty(ref _speed, clamped))
            {
                _services.PodcastPlayer.SetSpeed(clamped);
                _services.Playback.UpdateState(PlaybackSourceKind.Podcast, speed: clamped);
                if (SelectedShow is not null) _services.Podcasts.SetShowSpeed(SelectedShow.Id, clamped);
            }
        }
    }

    public bool VoiceClarityEnabled
    {
        get => _services.Preferences.Current.PodcastVoiceClarityEnabled;
        set
        {
            if (_services.Preferences.Current.PodcastVoiceClarityEnabled == value) return;
            _services.Preferences.Update(p => p.PodcastVoiceClarityEnabled = value);
            _services.PodcastPlayer.SetAudioFilterChain(AudioDspPresets.BuildVoiceClarityFilter(value));
            OnPropertyChanged();
        }
    }

    public async Task DownloadEpisodeAsync(PodcastEpisodeItemVm item)
    {
        item.IsDownloading = true;
        try
        {
            var (ok, _, err) = await _services.Podcasts.DownloadEpisodeAsync(item.Episode);
            item.IsDownloaded = _services.Podcasts.IsEpisodeDownloaded(item.Episode);
            StatusMessage = ok
                ? LocalizedStrings.Format("podcasts_downloadedWithSizeFormat", "Downloaded for offline playback: {0}", item.Title)
                : (err ?? LocalizedStrings.Get("podcasts_downloadFailedRetry", "Download failed."));
            IsStatusOpen = true;
        }
        finally
        {
            item.IsDownloading = false;
        }
    }

    public void DeleteDownload(PodcastEpisodeItemVm item)
    {
        if (_services.Podcasts.DeleteEpisodeDownload(item.Episode))
        {
            item.IsDownloaded = false;
            if (EpisodeFilter == "downloaded") RefreshEpisodes();
        }
    }

    public void ToggleEpisodePlayed(PodcastEpisodeItemVm item)
    {
        bool nextPlayed = !item.IsPlayed;
        var showTitle = SelectedShow?.Title ?? "Podcast";
        _services.WatchHistory.RecordPodcastVisit(
            item.Episode,
            showTitle,
            positionSeconds: nextPlayed ? (item.Episode.Duration ?? 60) : 0,
            durationSeconds: item.Episode.Duration ?? 60,
            isCompletedOverride: nextPlayed);
        item.IsPlayed = nextPlayed;
        if (nextPlayed) item.ResumeSeconds = 0;
        UpdateShowUnplayedCounts();
        if (EpisodeFilter == "unplayed" && nextPlayed) RefreshEpisodes();
    }

    public string GetDownloadFilePath(PodcastEpisode episode) => _services.Podcasts.GetEpisodeDownloadPath(episode);

    public Task<IReadOnlyList<(string Title, string Author, string FeedUrl)>> SearchItunesAsync(string query) =>
        _services.Podcasts.SearchItunesAsync(query);

    public PodcastsViewModel(AppServices services)
    {
        _services = services;
        _speed = MpvPlayerService.ClampSpeed(services.Preferences.Current.PlaybackSpeed);
        if (services.Podcasts.ActiveEpisode is { } active)
        {
            _activeEpisode = active;
            _activeEpisodeArtwork = active.ArtworkUrl;
            _activeShowTitle = services.Podcasts.ActiveShowTitle;
            _activeNavKey = services.Podcasts.ActiveNavKey ?? string.Empty;
            _visitRecorded = services.Podcasts.ActiveRecorded;
            _lastRecordedPosition = services.Podcasts.ActiveLastRecordedPos;
            _lastKnownDuration = services.Podcasts.ActiveLastKnownDuration > 0 ? services.Podcasts.ActiveLastKnownDuration : (active.Duration ?? 0);
            _isPlaying = services.PodcastPlayer.State.IsPlaying;
            _positionSeconds = services.PodcastPlayer.State.PositionSeconds;
            _speed = MpvPlayerService.ClampSpeed(services.PodcastPlayer.State.Speed);
            _durationSeconds = services.PodcastPlayer.State.DurationSeconds > 0 ? services.PodcastPlayer.State.DurationSeconds : (active.Duration ?? 0);
        }
        ReloadShows();
    }

    public void ReloadShows()
    {
        string? prevId = SelectedShow?.Id;
        var completed = GetCompletedUrls();
        Shows.Clear();
        foreach (var show in _services.Podcasts.Document.Shows)
        {
            int unplayed = show.Episodes.Count(e => !completed.Contains(e.AudioUrl));
            Shows.Add(new PodcastShowItemVm(show, unplayed));
        }
        OnPropertyChanged(nameof(HasShows));
        OnPropertyChanged(nameof(HasNoShows));
        SelectedShowItem = !string.IsNullOrEmpty(prevId)
            ? Shows.FirstOrDefault(s => string.Equals(s.Id, prevId, StringComparison.OrdinalIgnoreCase)) ?? Shows.FirstOrDefault()
            : Shows.FirstOrDefault();

        if (_services.Podcasts.IsCorruptStore && !string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage))
        {
            StatusMessage = _services.Podcasts.StatusMessage!;
            IsStatusOpen = true;
        }
    }

    private HashSet<string> GetCompletedUrls() => new(
        _services.WatchHistory.Document.Entries.Where(e => e.IsCompleted).Select(e => e.ResumeTarget),
        StringComparer.OrdinalIgnoreCase);

    private void UpdateShowUnplayedCounts()
    {
        var completed = GetCompletedUrls();
        foreach (var s in Shows)
        {
            s.UnplayedCount = s.Show.Episodes.Count(e => !completed.Contains(e.AudioUrl));
        }
    }

    public async Task SubscribeAsync(string? explicitUrl = null)
    {
        string target = (explicitUrl ?? FeedInput).Trim();
        if (string.IsNullOrWhiteSpace(target)) return;
        IsBusy = true;
        try
        {
            var show = await _services.Podcasts.SubscribeFromUrlAsync(target);
            if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage)) { StatusMessage = _services.Podcasts.StatusMessage!; IsStatusOpen = true; }
            if (show is not null) { FeedInput = string.Empty; ReloadShows(); SelectedShowItem = Shows.FirstOrDefault(s => s.Id == show.Id); }
        }
        finally { IsBusy = false; }
    }

    public void SubscribeLocalFile(string xmlPath)
    {
        var show = _services.Podcasts.SubscribeFromFile(xmlPath);
        if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage)) { StatusMessage = _services.Podcasts.StatusMessage!; IsStatusOpen = true; }
        if (show is not null) { ReloadShows(); SelectedShowItem = Shows.FirstOrDefault(s => s.Id == show.Id); }
    }

    public void UnsubscribeSelected()
    {
        if (SelectedShow is null) return;
        string removedId = SelectedShow.Id;
        if (_services.Podcasts.Unsubscribe(removedId) && ActiveEpisode is not null && ActiveEpisode.ShowId == removedId)
        {
            _services.PodcastPlayer.Stop();
            _services.Podcasts.ClearActivePlayback();
            _services.Playback.ClearActiveSource(PlaybackSourceKind.Podcast);
            ActiveEpisode = null;
            ActiveEpisodeArtwork = null;
            ActiveShowTitle = string.Empty;
            IsPlaying = false;
            PositionSeconds = 0;
        }
        ReloadShows();
    }

    public void ImportOpmlBytes(byte[] bytes)
    {
        _services.Podcasts.ImportOpml(bytes);
        if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage)) { StatusMessage = _services.Podcasts.StatusMessage!; IsStatusOpen = true; }
        ReloadShows();
    }

    public string ExportOpmlXml() => _services.Podcasts.ExportOpml();

    public async Task RefreshAllAsync()
    {
        IsBusy = true;
        try
        {
            int count = await _services.Podcasts.RefreshAllAsync();
            StatusMessage = !string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage)
                ? _services.Podcasts.StatusMessage!
                : $"Refreshed {count} podcast feed(s).";
            IsStatusOpen = true;
            ReloadShows();
        }
        finally { IsBusy = false; }
    }

    public void PlayEpisodeByResumeTarget(string resumeTarget, double? resumePositionSeconds = null)
    {
        foreach (var showVm in Shows)
        {
            var match = showVm.Show.Episodes.FirstOrDefault(e =>
                PodcastService.MatchesSource(e.AudioUrl, GetDownloadFilePath(e), resumeTarget)
                || string.Equals(e.Id, resumeTarget, StringComparison.OrdinalIgnoreCase));
            if (match is not null)
            {
                SelectedShowItem = showVm;
                PlayEpisode(match, resumePositionSeconds);
                return;
            }
        }
        StatusMessage = "The saved podcast episode is no longer in your subscribed feeds.";
        IsStatusOpen = true;
    }

    public void PlayEpisode(PodcastEpisode episode, double? resumePositionSeconds = null)
    {
        if (!_services.PodcastPlayer.IsAvailable)
        {
            StatusMessage = _services.PodcastPlayer.UnavailableReason ?? "libmpv-2.dll is unavailable.";
            IsStatusOpen = true;
            return;
        }

        var showObj = Shows.FirstOrDefault(s => s.Id == episode.ShowId)?.Show ?? SelectedShow;
        string showTitle = showObj?.Title ?? "Podcast";
        string? artwork = !string.IsNullOrWhiteSpace(episode.ArtworkUrl) ? episode.ArtworkUrl : showObj?.ArtworkUrl;

        if (!_services.Playback.ActivateSource(PlaybackSourceKind.Podcast, episode.Title, showTitle, artwork, isPlaying: true, durationSeconds: episode.Duration ?? 0, volumePercent: Math.Round(_services.Preferences.Current.Volume * 100.0), speed: Speed))
        {
            StatusMessage = "Playback activation was superseded by another source.";
            IsStatusOpen = true;
            return;
        }

        _activeNavKey = $"podcast-{Guid.NewGuid():N}";
        _visitRecorded = false;
        _lastRecordedPosition = -1;
        _lastKnownDuration = episode.Duration ?? 0;
        double? resumePos = resumePositionSeconds is > 0.5 && double.IsFinite(resumePositionSeconds.Value) ? resumePositionSeconds.Value : null;
        _pendingResumePositionSeconds = resumePos;
        _services.Podcasts.ActiveNavKey = _activeNavKey;
        _services.Podcasts.ActiveRecorded = false;
        _services.Podcasts.AwaitingFileLoaded = true;
        _services.Podcasts.PendingResumePositionSeconds = resumePos;
        _services.Podcasts.ActiveLastRecordedPos = -1;
        _services.Podcasts.ActiveLastKnownDuration = _lastKnownDuration;

        ActiveEpisode = episode;
        ActiveEpisodeArtwork = artwork;
        ActiveShowTitle = showTitle;
        PositionSeconds = _pendingResumePositionSeconds ?? 0;
        DurationSeconds = episode.Duration ?? 0;
        _services.Podcasts.SetActivePlayback(episode, showTitle);
        _services.Podcasts.SetEpisodeQueue(showObj?.Episodes ?? [episode], episode, showTitle);

        if (showObj?.PlaybackSpeedOverride is > 0)
        {
            _speed = MpvPlayerService.ClampSpeed(showObj.PlaybackSpeedOverride.Value);
            OnPropertyChanged(nameof(Speed));
        }
        _services.PodcastPlayer.SetVolume(Math.Round(_services.Preferences.Current.Volume * 100.0));
        _services.PodcastPlayer.SetSpeed(Speed);
        _services.PodcastPlayer.SetAudioFilterChain(AudioDspPresets.BuildVoiceClarityFilter(VoiceClarityEnabled));
        string target = _services.Podcasts.IsEpisodeDownloaded(episode) ? _services.Podcasts.GetEpisodeDownloadPath(episode) : episode.AudioUrl;
        if (!_services.PodcastPlayer.Load(target, autoPlay: true))
        {
            _services.Playback.ClearActiveSource(PlaybackSourceKind.Podcast);
            _services.Podcasts.ClearActivePlayback();
            ActiveEpisode = null;
            ActiveEpisodeArtwork = null;
            IsPlaying = false;
            StatusMessage = $"Failed to open podcast audio stream: {episode.Title}";
            IsStatusOpen = true;
        }
    }

    public void OnFileLoaded(string loadedSource)
    {
        if (ActiveEpisode is not { } ep) return;
        _visitRecorded = _services.Podcasts.ActiveRecorded;
        _lastRecordedPosition = _services.Podcasts.ActiveLastRecordedPos;
        _pendingResumePositionSeconds = _services.Podcasts.PendingResumePositionSeconds;
        if (_lastRecordedPosition > 0) PositionSeconds = _lastRecordedPosition;
    }

    public void SyncActiveEpisodeFromService()
    {
        if (_services.Podcasts.ActiveEpisode is not { } ep) return;
        ActiveEpisode = ep;
        ActiveShowTitle = _services.Podcasts.ActiveShowTitle;
        var showObj = Shows.FirstOrDefault(s => string.Equals(s.Id, ep.ShowId, StringComparison.OrdinalIgnoreCase))?.Show;
        ActiveEpisodeArtwork = !string.IsNullOrWhiteSpace(ep.ArtworkUrl) ? ep.ArtworkUrl : showObj?.ArtworkUrl;
        _activeNavKey = _services.Podcasts.ActiveNavKey ?? string.Empty;
        _visitRecorded = _services.Podcasts.ActiveRecorded;
        _lastRecordedPosition = _services.Podcasts.ActiveLastRecordedPos;
        _lastKnownDuration = _services.Podcasts.ActiveLastKnownDuration > 0 ? _services.Podcasts.ActiveLastKnownDuration : (ep.Duration ?? 0);
        DurationSeconds = _lastKnownDuration;
        UpdateShowUnplayedCounts();
    }

    public void OnEndOfFile(string finishedSource)
    {
        _lastRecordedPosition = _services.Podcasts.ActiveLastRecordedPos;
        UpdateShowUnplayedCounts();
    }

    public void TogglePlayPause()
    {
        if (ActiveEpisode is null) return;
        if (_services.PodcastPlayer.State.IsPaused || !_services.PodcastPlayer.State.IsLoaded)
        {
            if (_services.Playback.ActivateSource(PlaybackSourceKind.Podcast, ActiveEpisode.Title, ActiveShowTitle, ActiveEpisodeArtwork, isPlaying: true))
                _services.PodcastPlayer.Play();
        }
        else
        {
            _services.PodcastPlayer.Pause();
            _services.Playback.ReportPaused(PlaybackSourceKind.Podcast);
        }
    }

    public void SeekRelative(double deltaSeconds) => _services.PodcastPlayer.SeekRelative(deltaSeconds);
    public void SeekTo(double seconds) => _services.PodcastPlayer.Seek(seconds);

    public void ApplyPlayerState(MpvStateSnapshot snapshot)
    {
        IsPlaying = snapshot.IsPlaying;
        if (!_isScrubbing && (snapshot.IsLoaded || snapshot.PositionSeconds > 0)) PositionSeconds = snapshot.PositionSeconds;
        if (snapshot.DurationSeconds > 0)
        {
            DurationSeconds = snapshot.DurationSeconds;
            _lastKnownDuration = snapshot.DurationSeconds;
            _services.Podcasts.ActiveLastKnownDuration = snapshot.DurationSeconds;
        }
        if (snapshot.IsLoaded && double.IsFinite(snapshot.Speed) && snapshot.Speed > 0)
        {
            double clampedSpeed = MpvPlayerService.ClampSpeed(snapshot.Speed);
            if (Math.Abs(_speed - clampedSpeed) >= 0.001) { _speed = clampedSpeed; OnPropertyChanged(nameof(Speed)); }
        }
        _services.Playback.UpdateState(PlaybackSourceKind.Podcast, isPlaying: snapshot.IsPlaying, positionSeconds: snapshot.PositionSeconds, durationSeconds: DurationSeconds, speed: Speed);
        if (!snapshot.IsLoaded || _services.Podcasts.AwaitingFileLoaded || _services.Podcasts.PendingResumePositionSeconds is > 0.5) return;

        _visitRecorded = _services.Podcasts.ActiveRecorded;
        if (ActiveEpisode is { } activeEp && _visitRecorded && !string.IsNullOrWhiteSpace(_activeNavKey)
            && (Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 5.0
                || (!snapshot.IsPlaying && snapshot.PositionSeconds > 0 && Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 1.0)))
        {
            _lastRecordedPosition = snapshot.PositionSeconds;
            _services.Podcasts.ActiveLastRecordedPos = snapshot.PositionSeconds;
            _services.WatchHistory.RecordPodcastVisit(activeEp, ActiveShowTitle, positionSeconds: snapshot.PositionSeconds, durationSeconds: _lastKnownDuration > 0 ? _lastKnownDuration : DurationSeconds, navigationKey: _activeNavKey);
        }
    }

    private void RefreshEpisodes()
    {
        Episodes.Clear();
        if (SelectedShow is null) return;
        if (SelectedShow.PlaybackSpeedOverride is > 0)
        {
            _speed = MpvPlayerService.ClampSpeed(SelectedShow.PlaybackSpeedOverride.Value);
            OnPropertyChanged(nameof(Speed));
        }

        var historyMap = _services.WatchHistory.Document.Entries
            .GroupBy(e => e.ResumeTarget, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(e => e.LastWatchedAt).First(), StringComparer.OrdinalIgnoreCase);

        string q = EpisodeSearchQuery.Trim();
        foreach (var ep in SelectedShow.Episodes)
        {
            historyMap.TryGetValue(ep.AudioUrl, out var hist);
            bool isPlayed = hist?.IsCompleted == true;
            double resume = hist?.PositionSeconds ?? 0;
            bool isDownloaded = _services.Podcasts.IsEpisodeDownloaded(ep);

            if (EpisodeFilter == "unplayed" && isPlayed) continue;
            if (EpisodeFilter == "downloaded" && !isDownloaded) continue;
            if (!string.IsNullOrEmpty(q)
                && !ep.Title.Contains(q, StringComparison.OrdinalIgnoreCase)
                && !ep.Summary.Contains(q, StringComparison.OrdinalIgnoreCase)) continue;

            Episodes.Add(new PodcastEpisodeItemVm(ep, SelectedShow.ArtworkUrl, isPlayed, resume, isDownloaded));
        }
    }
}
