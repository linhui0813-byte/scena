using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class PodcastsViewModel : ObservableObject
{
    private readonly AppServices _services;

    private string _feedInput = string.Empty;
    private PodcastShow? _selectedShow;
    private PodcastEpisode? _activeEpisode;
    private string _activeShowTitle = string.Empty;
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

    public ObservableCollection<PodcastShow> Shows { get; } = [];
    public ObservableCollection<PodcastEpisode> Episodes { get; } = [];

    public string FeedInput
    {
        get => _feedInput;
        set => SetProperty(ref _feedInput, value);
    }

    public PodcastShow? SelectedShow
    {
        get => _selectedShow;
        set
        {
            if (SetProperty(ref _selectedShow, value))
            {
                OnPropertyChanged(nameof(HasSelectedShow));
                RefreshEpisodes();
            }
        }
    }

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
            }
        }
    }

    public bool HasActiveEpisode => ActiveEpisode is not null;

    public string ActiveShowTitle
    {
        get => _activeShowTitle;
        private set => SetProperty(ref _activeShowTitle, value);
    }

    public string StatusMessage
    {
        get => _statusMessage;
        set => SetProperty(ref _statusMessage, value);
    }

    public bool IsStatusOpen
    {
        get => _isStatusOpen;
        set => SetProperty(ref _isStatusOpen, value);
    }

    public bool IsBusy
    {
        get => _isBusy;
        private set => SetProperty(ref _isBusy, value);
    }

    public bool IsPlaying
    {
        get => _isPlaying;
        set
        {
            if (SetProperty(ref _isPlaying, value))
            {
                OnPropertyChanged(nameof(PlayPauseGlyph));
            }
        }
    }

    public string PlayPauseGlyph => IsPlaying ? "\uE769" : "\uE768";

    public double PositionSeconds
    {
        get => _positionSeconds;
        set
        {
            if (SetProperty(ref _positionSeconds, value))
            {
                OnPropertyChanged(nameof(PositionLabel));
            }
        }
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

    public bool IsScrubbing
    {
        get => _isScrubbing;
        set => _isScrubbing = value;
    }

    public double Speed
    {
        get => _speed;
        set
        {
            double clamped = double.IsFinite(value) ? Math.Clamp(value, 0.5, 3.0) : 1.0;
            if (SetProperty(ref _speed, clamped))
            {
                _services.PodcastPlayer.SetSpeed(clamped);
                _services.Playback.UpdateState(PlaybackSourceKind.Podcast, speed: clamped);
                if (SelectedShow is not null)
                {
                    _services.Podcasts.SetShowSpeed(SelectedShow.Id, clamped);
                }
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

    public string ActiveShowNotes =>
        string.IsNullOrWhiteSpace(ActiveEpisode?.ShowNotes)
            ? (ActiveEpisode?.Summary ?? string.Empty)
            : ActiveEpisode!.ShowNotes!;

    public async Task DownloadEpisodeAsync(PodcastEpisode episode)
    {
        IsBusy = true;
        try
        {
            var (ok, path, err) = await _services.Podcasts.DownloadEpisodeAsync(episode);
            StatusMessage = ok
                ? LocalizedStrings.Format("podcasts_downloadedWithSizeFormat", "Downloaded for offline playback: {0}", episode.Title)
                : (err ?? LocalizedStrings.Get("podcasts_downloadFailedRetry", "Download failed."));
            IsStatusOpen = true;
        }
        finally
        {
            IsBusy = false;
        }
    }

    public Task<IReadOnlyList<(string Title, string Author, string FeedUrl)>> SearchItunesAsync(string query) =>
        _services.Podcasts.SearchItunesAsync(query);

    public bool IsEpisodePlayed(PodcastEpisode episode) =>
        _services.WatchHistory.Document.Entries.Any(e =>
            e.IsCompleted && string.Equals(e.ResumeTarget, episode.AudioUrl, StringComparison.OrdinalIgnoreCase));

    public PodcastsViewModel(AppServices services)
    {
        _services = services;
        _speed = Math.Clamp(services.Preferences.Current.PlaybackSpeed, 0.5, 3.0);
        // Restore active episode, player speed, and navKey when returning to Podcasts mid-playback.
        if (services.Podcasts.ActiveEpisode is { } active)
        {
            _activeEpisode = active;
            _activeShowTitle = services.Podcasts.ActiveShowTitle;
            _activeNavKey = services.Podcasts.ActiveNavKey ?? string.Empty;
            _visitRecorded = services.Podcasts.ActiveRecorded;
            _lastRecordedPosition = services.Podcasts.ActiveLastRecordedPos;
            _lastKnownDuration = services.Podcasts.ActiveLastKnownDuration > 0
                ? services.Podcasts.ActiveLastKnownDuration
                : (active.Duration ?? 0);
            _isPlaying = services.PodcastPlayer.State.IsPlaying;
            _positionSeconds = services.PodcastPlayer.State.PositionSeconds;
            _speed = Math.Clamp(services.PodcastPlayer.State.Speed, 0.5, 3.0);
            _durationSeconds = services.PodcastPlayer.State.DurationSeconds > 0
                ? services.PodcastPlayer.State.DurationSeconds
                : (active.Duration ?? 0);
        }
        ReloadShows();
    }

    public void ReloadShows()
    {
        string? prevId = SelectedShow?.Id;
        Shows.Clear();
        foreach (var show in _services.Podcasts.Document.Shows)
        {
            Shows.Add(show);
        }
        OnPropertyChanged(nameof(HasShows));
        OnPropertyChanged(nameof(HasNoShows));

        if (!string.IsNullOrEmpty(prevId))
        {
            SelectedShow = Shows.FirstOrDefault(s => string.Equals(s.Id, prevId, StringComparison.OrdinalIgnoreCase))
                ?? Shows.FirstOrDefault();
        }
        else
        {
            SelectedShow = Shows.FirstOrDefault();
        }

        if (_services.Podcasts.IsCorruptStore && !string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage))
        {
            StatusMessage = _services.Podcasts.StatusMessage!;
            IsStatusOpen = true;
        }
    }

    public async Task SubscribeAsync(string? explicitUrl = null)
    {
        string target = (explicitUrl ?? FeedInput).Trim();
        if (string.IsNullOrWhiteSpace(target))
        {
            return;
        }

        IsBusy = true;
        try
        {
            var show = await _services.Podcasts.SubscribeFromUrlAsync(target);
            if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage))
            {
                StatusMessage = _services.Podcasts.StatusMessage!;
                IsStatusOpen = true;
            }
            if (show is not null)
            {
                FeedInput = string.Empty;
                ReloadShows();
                SelectedShow = Shows.FirstOrDefault(s => string.Equals(s.Id, show.Id, StringComparison.OrdinalIgnoreCase));
            }
        }
        finally
        {
            IsBusy = false;
        }
    }

    public void SubscribeLocalFile(string xmlPath)
    {
        var show = _services.Podcasts.SubscribeFromFile(xmlPath);
        if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage))
        {
            StatusMessage = _services.Podcasts.StatusMessage!;
            IsStatusOpen = true;
        }
        if (show is not null)
        {
            ReloadShows();
            SelectedShow = Shows.FirstOrDefault(s => string.Equals(s.Id, show.Id, StringComparison.OrdinalIgnoreCase));
        }
    }

    public void UnsubscribeSelected()
    {
        if (SelectedShow is null)
        {
            return;
        }
        string removedId = SelectedShow.Id;
        if (_services.Podcasts.Unsubscribe(removedId))
        {
            if (ActiveEpisode is not null && string.Equals(ActiveEpisode.ShowId, removedId, StringComparison.OrdinalIgnoreCase))
            {
                _services.PodcastPlayer.Stop();
                _services.Podcasts.ClearActivePlayback();
                _services.Playback.ClearActiveSource(PlaybackSourceKind.Podcast);
                ActiveEpisode = null;
                ActiveShowTitle = string.Empty;
                IsPlaying = false;
                PositionSeconds = 0;
            }
        }
        ReloadShows();
    }

    public void ImportOpmlBytes(byte[] bytes)
    {
        _services.Podcasts.ImportOpml(bytes);
        if (!string.IsNullOrWhiteSpace(_services.Podcasts.StatusMessage))
        {
            StatusMessage = _services.Podcasts.StatusMessage!;
            IsStatusOpen = true;
        }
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
        finally
        {
            IsBusy = false;
        }
    }

    public void PlayEpisodeByResumeTarget(string resumeTarget, double? resumePositionSeconds = null)
    {
        if (string.IsNullOrWhiteSpace(resumeTarget))
        {
            return;
        }
        foreach (var show in Shows)
        {
            var match = show.Episodes.FirstOrDefault(e =>
                string.Equals(e.AudioUrl, resumeTarget, StringComparison.OrdinalIgnoreCase)
                || string.Equals(e.Id, resumeTarget, StringComparison.OrdinalIgnoreCase));
            if (match is not null)
            {
                SelectedShow = show;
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
            StatusMessage = _services.PodcastPlayer.UnavailableReason
                ?? "libmpv-2.dll is unavailable; podcast playback requires libmpv-2.dll.";
            IsStatusOpen = true;
            return;
        }

        string showTitle = Shows.FirstOrDefault(s => string.Equals(s.Id, episode.ShowId, StringComparison.OrdinalIgnoreCase))?.Title
            ?? SelectedShow?.Title
            ?? "Podcast";

        if (!_services.Playback.ActivateSource(
                PlaybackSourceKind.Podcast,
                episode.Title,
                showTitle,
                episode.ArtworkUrl,
                isPlaying: true,
                durationSeconds: episode.Duration ?? 0,
                volumePercent: Math.Round(_services.Preferences.Current.Volume * 100.0),
                speed: Speed))
        {
            StatusMessage = "Playback activation was superseded by another source.";
            IsStatusOpen = true;
            return;
        }

        _activeNavKey = $"podcast-{Guid.NewGuid():N}";
        _visitRecorded = false;
        _lastRecordedPosition = -1;
        _lastKnownDuration = episode.Duration ?? 0;
        double? resumePos = resumePositionSeconds is > 0.5 && double.IsFinite(resumePositionSeconds.Value)
            ? resumePositionSeconds.Value
            : null;
        _pendingResumePositionSeconds = resumePos;
        _services.Podcasts.ActiveNavKey = _activeNavKey;
        _services.Podcasts.ActiveRecorded = false;
        _services.Podcasts.AwaitingFileLoaded = true;
        _services.Podcasts.PendingResumePositionSeconds = resumePos;
        _services.Podcasts.ActiveLastRecordedPos = -1;
        _services.Podcasts.ActiveLastKnownDuration = _lastKnownDuration;

        ActiveEpisode = episode;
        ActiveShowTitle = showTitle;
        PositionSeconds = _pendingResumePositionSeconds ?? 0;
        DurationSeconds = episode.Duration ?? 0;
        _services.Podcasts.SetActivePlayback(episode, showTitle);

        if (SelectedShow?.PlaybackSpeedOverride is > 0)
        {
            _speed = Math.Clamp(SelectedShow.PlaybackSpeedOverride.Value, 0.5, 3.0);
            OnPropertyChanged(nameof(Speed));
        }
        _services.PodcastPlayer.SetVolume(Math.Round(_services.Preferences.Current.Volume * 100.0));
        _services.PodcastPlayer.SetSpeed(Speed);
        _services.PodcastPlayer.SetAudioFilterChain(AudioDspPresets.BuildVoiceClarityFilter(VoiceClarityEnabled));
        string playbackTarget = _services.Podcasts.IsEpisodeDownloaded(episode)
            ? _services.Podcasts.GetEpisodeDownloadPath(episode)
            : episode.AudioUrl;
        bool loaded = _services.PodcastPlayer.Load(playbackTarget, autoPlay: true);
        if (!loaded)
        {
            _services.Playback.ClearActiveSource(PlaybackSourceKind.Podcast);
            _services.Podcasts.ClearActivePlayback();
            ActiveEpisode = null;
            ActiveShowTitle = string.Empty;
            _activeNavKey = string.Empty;
            _visitRecorded = false;
            _pendingResumePositionSeconds = null;
            IsPlaying = false;
            StatusMessage = $"Failed to open podcast audio stream: {episode.Title}";
            IsStatusOpen = true;
        }
    }

    public void OnFileLoaded(string loadedSource)
    {
        if (ActiveEpisode is not { } ep)
        {
            return;
        }
        if (!string.IsNullOrWhiteSpace(loadedSource)
            && !string.Equals(loadedSource.Trim(), ep.AudioUrl.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        // AppServices.OnPodcastFileLoaded owns the authoritative resume seek + initial record even if this page navigated away.
        _visitRecorded = _services.Podcasts.ActiveRecorded;
        _lastRecordedPosition = _services.Podcasts.ActiveLastRecordedPos;
        _pendingResumePositionSeconds = _services.Podcasts.PendingResumePositionSeconds;
        if (_lastRecordedPosition > 0)
        {
            PositionSeconds = _lastRecordedPosition;
        }
    }

    public void OnEndOfFile(string finishedSource)
    {
        if (ActiveEpisode is not { } ep)
        {
            return;
        }
        if (!string.IsNullOrWhiteSpace(finishedSource)
            && !string.Equals(finishedSource.Trim(), ep.AudioUrl.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        _lastRecordedPosition = _services.Podcasts.ActiveLastRecordedPos;
    }

    public void TogglePlayPause()
    {
        if (ActiveEpisode is null)
        {
            return;
        }
        if (_services.PodcastPlayer.State.IsPaused || !_services.PodcastPlayer.State.IsLoaded)
        {
            if (_services.Playback.ActivateSource(
                    PlaybackSourceKind.Podcast,
                    ActiveEpisode.Title,
                    ActiveShowTitle,
                    ActiveEpisode.ArtworkUrl,
                    isPlaying: true))
            {
                _services.PodcastPlayer.Play();
            }
        }
        else
        {
            _services.PodcastPlayer.Pause();
            _services.Playback.ReportPaused(PlaybackSourceKind.Podcast);
        }
    }

    public void SeekRelative(double deltaSeconds)
    {
        _services.PodcastPlayer.SeekRelative(deltaSeconds);
    }

    public void SeekTo(double seconds)
    {
        _services.PodcastPlayer.Seek(seconds);
    }

    public void ApplyPlayerState(MpvStateSnapshot snapshot)
    {
        if (ActiveEpisode is { } currentEp
            && !string.IsNullOrWhiteSpace(snapshot.CurrentSource)
            && !string.Equals(snapshot.CurrentSource.Trim(), currentEp.AudioUrl.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        IsPlaying = snapshot.IsPlaying;
        if (!_isScrubbing && (snapshot.IsLoaded || snapshot.PositionSeconds > 0))
        {
            PositionSeconds = snapshot.PositionSeconds;
        }
        if (snapshot.DurationSeconds > 0)
        {
            DurationSeconds = snapshot.DurationSeconds;
            _lastKnownDuration = snapshot.DurationSeconds;
            _services.Podcasts.ActiveLastKnownDuration = snapshot.DurationSeconds;
        }
        if (snapshot.IsLoaded && double.IsFinite(snapshot.Speed) && snapshot.Speed > 0)
        {
            double clampedSpeed = Math.Clamp(snapshot.Speed, 0.5, 3.0);
            if (Math.Abs(_speed - clampedSpeed) >= 0.001)
            {
                _speed = clampedSpeed;
                OnPropertyChanged(nameof(Speed));
            }
        }
        _services.Playback.UpdateState(
            PlaybackSourceKind.Podcast,
            isPlaying: snapshot.IsPlaying,
            positionSeconds: snapshot.PositionSeconds,
            durationSeconds: DurationSeconds,
            speed: Speed);

        // Strictly wait for FileLoaded matching the new load (suppress SetVolume/SetSpeed snapshots during retry).
        if (!snapshot.IsLoaded || _services.Podcasts.AwaitingFileLoaded || _services.Podcasts.PendingResumePositionSeconds is > 0.5)
        {
            return;
        }

        _visitRecorded = _services.Podcasts.ActiveRecorded;
        if (ActiveEpisode is { } activeEp
            && _visitRecorded
            && !string.IsNullOrWhiteSpace(_activeNavKey)
            && (Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 5.0
                || (!snapshot.IsPlaying && snapshot.PositionSeconds > 0 && Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 1.0)))
        {
            _lastRecordedPosition = snapshot.PositionSeconds;
            _services.Podcasts.ActiveLastRecordedPos = snapshot.PositionSeconds;
            _services.WatchHistory.RecordPodcastVisit(
                activeEp,
                ActiveShowTitle,
                positionSeconds: snapshot.PositionSeconds,
                durationSeconds: _lastKnownDuration > 0 ? _lastKnownDuration : DurationSeconds,
                navigationKey: _activeNavKey);
        }
    }

    private void RefreshEpisodes()
    {
        Episodes.Clear();
        if (SelectedShow is null)
        {
            return;
        }
        if (SelectedShow.PlaybackSpeedOverride is > 0)
        {
            _speed = Math.Clamp(SelectedShow.PlaybackSpeedOverride.Value, 0.5, 3.0);
            OnPropertyChanged(nameof(Speed));
        }
        foreach (var ep in SelectedShow.Episodes)
        {
            Episodes.Add(ep);
        }
    }
}
