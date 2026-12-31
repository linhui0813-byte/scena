using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed record SubtitleTrackOption(
    string Id,
    string Label,
    IReadOnlyList<SubtitleCue> Cues,
    int? EmbeddedTrackId = null);
public sealed record CinemaChapterItem(string Title, double TimeSeconds);
public sealed record CinemaQueueItem(int Index, string Path, string Title, bool IsCurrent);

public sealed class CinemaStageViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly List<string> _playlist = [];
    private int _playlistIndex = -1;

    private string _title = LocalizedStrings.Get("cinema_title", "Cinema Stage");
    private string _mediaBadge = LocalizedStrings.Get("status_ready", "Ready");
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private string _statusSeverity = "Informational";
    private bool _isPlaying;
    private bool _isMuted;
    private bool _isFullscreen;
    private bool _autoNext;
    private bool _loopEnabled;
    private double _positionSeconds;
    private double _durationSeconds;
    private double _volumePercent;
    private double _playbackSpeed;
    private double _primarySubOffsetSeconds;
    private double _secondarySubOffsetSeconds;
    private double? _abLoopA;
    private double? _abLoopB;
    private bool _isMiniPlayer;
    private string _sleepTimerLabel = LocalizedStrings.Get("sleepTimer_off", "Off");
    private bool _sleepAtEndOfItem;
    private string _primarySubtitleText = string.Empty;
    private string _secondarySubtitleText = string.Empty;
    private IReadOnlyList<SubtitleCue> _primaryCues = [];
    private IReadOnlyList<SubtitleCue> _secondaryCues = [];
    private int? _primaryEmbeddedTrackId;
    private int? _secondaryEmbeddedTrackId;
    private string _currentMediaPath = string.Empty;
    private string _currentNavKey = string.Empty;
    private bool _visitRecorded;
    private double _lastRecordedPosition = -1;
    private double _lastKnownDuration;
    private double? _pendingResumePositionSeconds;
    private bool _hasMediaLoaded;
    private bool _isScrubbing;
    private bool _isInspectorVisible;
    private long _audioDelayMs;
    private string _videoAspect = "auto";
    private double _videoZoom;
    private int _videoRotateDeg;
    private bool _videoFlipH;
    private bool _videoFlipV;
    private bool _isBuffering;
    private int _bufferPercent;
    private bool _showBufferingIndicator;
    private bool _hasRenderedFirstFrame;
    private string? _startupPosterUri;
    private string? _lastPreconnectedKey;
    private static readonly HttpClient s_preconnectClient = new() { Timeout = TimeSpan.FromSeconds(5) };
    private static readonly object s_preconnectLock = new();
    private static readonly Dictionary<string, DateTimeOffset> s_preconnectCooldowns = new(StringComparer.OrdinalIgnoreCase);
    public Action<string>? PreconnectHandler { get; set; }

    public ObservableCollection<MediaTrackInfo> AudioTracks { get; } = [];
    public ObservableCollection<SubtitleTrackOption> SubtitleOptions { get; } = [];
    public ObservableCollection<CinemaChapterItem> Chapters { get; } = [];
    public ObservableCollection<CinemaQueueItem> QueueItems { get; } = [];
    public Action<ContextualRatingState?>? ContextualRatingsChanged { get; set; }
    public double? AbLoopA => _abLoopA;
    public double? AbLoopB => _abLoopB;
    public long AudioDelayMs => _audioDelayMs;
    public string VideoAspect => _videoAspect;
    public double VideoZoom => _videoZoom;
    public int VideoRotateDeg => _videoRotateDeg;
    public bool VideoFlipH => _videoFlipH;
    public bool VideoFlipV => _videoFlipV;

    public bool IsBuffering
    {
        get => _isBuffering;
        private set
        {
            if (SetProperty(ref _isBuffering, value) && !value)
            {
                SetShowBufferingIndicator(false);
            }
        }
    }

    public int BufferPercent
    {
        get => _bufferPercent;
        private set
        {
            if (SetProperty(ref _bufferPercent, value))
            {
                OnPropertyChanged(nameof(BufferingLabel));
            }
        }
    }

    public bool ShowBufferingIndicator
    {
        get => _showBufferingIndicator;
        private set => SetProperty(ref _showBufferingIndicator, value);
    }

    public string BufferingLabel
    {
        get
        {
            string baseLabel = LocalizedStrings.Get("inspector_channelLoading", "Loading…");
            return _bufferPercent is > 0 and < 100
                ? $"{baseLabel} {_bufferPercent}%"
                : baseLabel;
        }
    }

    public void SetShowBufferingIndicator(bool show)
    {
        ShowBufferingIndicator = show && _isBuffering;
    }

    public bool HasRenderedFirstFrame
    {
        get => _hasRenderedFirstFrame;
        private set
        {
            if (SetProperty(ref _hasRenderedFirstFrame, value))
            {
                OnPropertyChanged(nameof(ShowStartupPoster));
            }
        }
    }

    public string? StartupPosterUri
    {
        get => _startupPosterUri;
        private set
        {
            if (SetProperty(ref _startupPosterUri, value))
            {
                OnPropertyChanged(nameof(ShowStartupPoster));
            }
        }
    }

    public bool ShowStartupPoster => HasMediaLoaded && !HasRenderedFirstFrame && !string.IsNullOrWhiteSpace(StartupPosterUri);

    public void MarkFirstVideoFrameRendered()
    {
        HasRenderedFirstFrame = true;
    }

    private static void DefaultPreconnectRemoteUrl(string rawUrl)
    {
        if (!StreamStartupPolicy.IsRemoteHttpUri(rawUrl))
        {
            return;
        }
        string? host = StreamStartupPolicy.ExtractHost(rawUrl);
        if (string.IsNullOrWhiteSpace(host))
        {
            return;
        }
        var now = DateTimeOffset.UtcNow;
        lock (s_preconnectLock)
        {
            if (s_preconnectCooldowns.TryGetValue(host, out var last)
                && (now - last).TotalSeconds < 60.0)
            {
                return;
            }
            s_preconnectCooldowns[host] = now;
        }
        _ = Task.Run(async () =>
        {
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Head, rawUrl.Trim());
                using var resp = await s_preconnectClient.SendAsync(req, HttpCompletionOption.ResponseHeadersRead).ConfigureAwait(false);
            }
            catch
            {
                // Ignore preconnect failures cleanly.
            }
        });
    }

    public bool IsInspectorVisible
    {
        get => _isInspectorVisible;
        set
        {
            if (SetProperty(ref _isInspectorVisible, value))
            {
                _services.Preferences.Update(p => p.CinemaInspectorVisible = value);
            }
        }
    }

    public double[] GetActiveEqBands()
    {
        var prefs = _services.Preferences.Current;
        if (string.Equals(prefs.AudioEQPreset, "custom", StringComparison.OrdinalIgnoreCase)
            && prefs.AudioEQCustomBands is { Length: >= 10 })
        {
            return [.. prefs.AudioEQCustomBands.Take(10)];
        }
        return AudioDspPresets.GetBandsForPreset(prefs.AudioEQPreset);
    }

    public void SetEqEnabled(bool enabled)
    {
        _services.Preferences.Update(p => p.AudioEQEnabled = enabled);
        _services.CinemaPlayer.SetAudioFilterChain(AudioDspPresets.BuildCustomBandsFilterString(GetActiveEqBands(), enabled));
    }

    public void ApplyEqPreset(string preset)
    {
        var bands = AudioDspPresets.GetBandsForPreset(preset);
        _services.Preferences.Update(p =>
        {
            p.AudioEQEnabled = true;
            p.AudioEQPreset = preset;
            p.AudioEQCustomBands = bands;
        });
        _services.CinemaPlayer.SetAudioFilterChain(AudioDspPresets.BuildCustomBandsFilterString(bands, enabled: true));
    }

    public void SetEqBandGain(int index, double gain)
    {
        if (index is < 0 or >= 10 || !double.IsFinite(gain)) return;
        var bands = GetActiveEqBands();
        bands[index] = Math.Clamp(gain, -12.0, 12.0);
        _services.Preferences.Update(p =>
        {
            p.AudioEQEnabled = true;
            p.AudioEQPreset = "custom";
            p.AudioEQCustomBands = bands;
        });
        _services.CinemaPlayer.SetAudioFilterChain(AudioDspPresets.BuildCustomBandsFilterString(bands, enabled: true));
    }

    public void AdjustAudioDelayMs(int deltaMs)
    {
        long next = MpvPlayerService.ClampAudioDelayMs(_audioDelayMs + deltaMs);
        _audioDelayMs = next;
        _services.Preferences.Update(p => p.AudioDelayMs = next);
        _services.CinemaPlayer.SetAudioDelay(next / 1000.0);
        OnPropertyChanged(nameof(AudioDelayMs));
    }

    public void SetVideoAspect(string aspect)
    {
        _videoAspect = string.IsNullOrWhiteSpace(aspect) ? "auto" : aspect;
        _services.CinemaPlayer.SetVideoAspectOverride(_videoAspect);
        OnPropertyChanged(nameof(VideoAspect));
    }

    public void SetVideoZoom(double zoom)
    {
        _videoZoom = double.IsFinite(zoom) ? Math.Clamp(zoom, -0.5, 1.0) : 0;
        _services.CinemaPlayer.SetVideoZoom(_videoZoom);
        OnPropertyChanged(nameof(VideoZoom));
    }

    public void RotateVideo90()
    {
        _videoRotateDeg = (_videoRotateDeg + 90) % 360;
        _services.CinemaPlayer.SetVideoTransform(_videoRotateDeg, _videoFlipH, _videoFlipV);
        OnPropertyChanged(nameof(VideoRotateDeg));
    }

    public void SetVideoFlip(bool flipH, bool flipV)
    {
        _videoFlipH = flipH;
        _videoFlipV = flipV;
        _services.CinemaPlayer.SetVideoTransform(_videoRotateDeg, _videoFlipH, _videoFlipV);
        OnPropertyChanged(nameof(VideoFlipH));
        OnPropertyChanged(nameof(VideoFlipV));
    }

    public void RefreshChapters()
    {
        Chapters.Clear();
        foreach (var (title, time) in _services.CinemaPlayer.GetChapters())
        {
            Chapters.Add(new CinemaChapterItem(title, time));
        }
    }

    public void RebuildQueueItems()
    {
        QueueItems.Clear();
        for (int i = 0; i < _playlist.Count; i++)
        {
            QueueItems.Add(new CinemaQueueItem(i, _playlist[i], Path.GetFileNameWithoutExtension(_playlist[i]), i == _playlistIndex));
        }
    }

    public void MoveQueueItem(int index, int delta)
    {
        int target = index + delta;
        if (index < 0 || index >= _playlist.Count || target < 0 || target >= _playlist.Count) return;
        string item = _playlist[index];
        _playlist.RemoveAt(index);
        _playlist.Insert(target, item);
        if (_playlistIndex == index) _playlistIndex = target;
        else if (_playlistIndex == target) _playlistIndex = index;
        RebuildQueueItems();
        OnPropertyChanged(nameof(CanPlayNext));
        OnPropertyChanged(nameof(CanPlayPrevious));
    }

    public void PlayQueueIndex(int index)
    {
        if (index < 0 || index >= _playlist.Count) return;
        _playlistIndex = index;
        LoadMedia(_playlist[index], playlist: null);
    }

    public string Title
    {
        get => _title;
        set => SetProperty(ref _title, value);
    }

    public string MediaBadge
    {
        get => _mediaBadge;
        set => SetProperty(ref _mediaBadge, value);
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

    public string StatusSeverity
    {
        get => _statusSeverity;
        set => SetProperty(ref _statusSeverity, value);
    }

    public bool IsPlaying
    {
        get => _isPlaying;
        set
        {
            if (SetProperty(ref _isPlaying, value))
            {
                OnPropertyChanged(nameof(PlayPauseGlyph));
                OnPropertyChanged(nameof(PlayPauseLabel));
            }
        }
    }

    public string PlayPauseGlyph => IsPlaying ? "\uE769" : "\uE768";
    public string PlayPauseLabel => IsPlaying
        ? (LocalizedStrings.Get("action_pause", "Pause"))
        : (LocalizedStrings.Get("library_play", "Play"));

    public bool IsMuted
    {
        get => _isMuted;
        set
        {
            if (SetProperty(ref _isMuted, value))
            {
                OnPropertyChanged(nameof(MuteGlyph));
            }
        }
    }

    public string MuteGlyph => IsMuted ? "\uE74F" : "\uE767";

    public bool IsFullscreen
    {
        get => _isFullscreen;
        set
        {
            if (SetProperty(ref _isFullscreen, value))
            {
                OnPropertyChanged(nameof(FullscreenGlyph));
            }
        }
    }

    public string FullscreenGlyph => IsFullscreen ? "\uE73F" : "\uE740";

    public bool AutoNext
    {
        get => _autoNext;
        set
        {
            if (_autoNext == value)
            {
                return;
            }
            if (!_services.Preferences.Update(p => p.AutoNextEpisode = value))
            {
                ShowStatus("Failed to save auto-next preference.", "Warning");
                OnPropertyChanged();
                return;
            }
            _autoNext = value;
            OnPropertyChanged();
        }
    }

    public bool LoopEnabled
    {
        get => _loopEnabled;
        set
        {
            if (_loopEnabled == value)
            {
                return;
            }
            if (!_services.Preferences.Update(p => p.LoopEnabled = value))
            {
                ShowStatus("Failed to save loop preference.", "Warning");
                OnPropertyChanged();
                return;
            }
            _loopEnabled = value;
            OnPropertyChanged();
            _services.CinemaPlayer.SetLoop(value);
        }
    }

    public double PositionSeconds
    {
        get => _positionSeconds;
        set
        {
            if (SetProperty(ref _positionSeconds, value))
            {
                OnPropertyChanged(nameof(PositionLabel));
                UpdateActiveSubtitles(value);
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

    public double VolumePercent
    {
        get => _volumePercent;
        set
        {
            double clamped = double.IsFinite(value) ? Math.Clamp(value, 0, 200) : 100;
            if (SetProperty(ref _volumePercent, clamped))
            {
                OnPropertyChanged(nameof(VolumeLabel));
                _services.CinemaPlayer.SetVolume(clamped);
                if (!_services.Preferences.Update(p => p.Volume = clamped / 100.0))
                {
                    ShowStatus("Failed to persist volume preference.", "Warning");
                }
                _services.Playback.UpdateState(PlaybackSourceKind.Cinema, volumePercent: clamped);
            }
        }
    }

    public string VolumeLabel => $"{Math.Round(VolumePercent)}%";

    public double PlaybackSpeed
    {
        get => _playbackSpeed;
        set
        {
            double clamped = MpvPlayerService.ClampSpeed(value);
            if (SetProperty(ref _playbackSpeed, clamped))
            {
                _services.CinemaPlayer.SetSpeed(clamped);
                if (!_services.Preferences.Update(p => p.PlaybackSpeed = clamped))
                {
                    ShowStatus("Failed to persist playback speed preference.", "Warning");
                }
                _services.Playback.UpdateState(PlaybackSourceKind.Cinema, speed: clamped);
            }
        }
    }

    public string PrimarySubtitleText
    {
        get => _primarySubtitleText;
        private set
        {
            if (SetProperty(ref _primarySubtitleText, value))
            {
                OnPropertyChanged(nameof(HasPrimarySubtitle));
                OnPropertyChanged(nameof(HasAnySubtitle));
                OnPropertyChanged(nameof(HasTopPrimarySubtitle));
                OnPropertyChanged(nameof(HasBottomPrimarySubtitle));
                OnPropertyChanged(nameof(HasTopSubtitleHost));
                OnPropertyChanged(nameof(HasBottomSubtitleBlock));
            }
        }
    }

    public string SecondarySubtitleText
    {
        get => _secondarySubtitleText;
        private set
        {
            if (SetProperty(ref _secondarySubtitleText, value))
            {
                OnPropertyChanged(nameof(HasSecondarySubtitle));
                OnPropertyChanged(nameof(HasAnySubtitle));
                OnPropertyChanged(nameof(HasTopAnchoredSecondarySubtitle));
                OnPropertyChanged(nameof(HasTopStackedSecondaryBelowPrimary));
                OnPropertyChanged(nameof(HasBottomStackedSecondarySubtitle));
                OnPropertyChanged(nameof(HasTopSubtitleHost));
                OnPropertyChanged(nameof(HasBottomSubtitleBlock));
            }
        }
    }

    public double PrimarySubOffsetSeconds
    {
        get => _primarySubOffsetSeconds;
        set
        {
            double clamped = Math.Clamp(value, -30.0, 30.0);
            if (SetProperty(ref _primarySubOffsetSeconds, clamped))
            {
                OnPropertyChanged(nameof(PrimarySubOffsetLabel));
                UpdateActiveSubtitles(PositionSeconds);
            }
        }
    }

    public string PrimarySubOffsetLabel => $"{PrimarySubOffsetSeconds:+0.0;-0.0;0.0}s";

    public double SecondarySubOffsetSeconds
    {
        get => _secondarySubOffsetSeconds;
        set
        {
            double clamped = Math.Clamp(value, -30.0, 30.0);
            if (SetProperty(ref _secondarySubOffsetSeconds, clamped))
            {
                OnPropertyChanged(nameof(SecondarySubOffsetLabel));
                UpdateActiveSubtitles(PositionSeconds);
            }
        }
    }

    public string SecondarySubOffsetLabel => $"{SecondarySubOffsetSeconds:+0.0;-0.0;0.0}s";

    public bool IsMiniPlayer
    {
        get => _isMiniPlayer;
        set => SetProperty(ref _isMiniPlayer, value);
    }

    public string SleepTimerLabel
    {
        get => _sleepTimerLabel;
        set
        {
            if (SetProperty(ref _sleepTimerLabel, value))
            {
                OnPropertyChanged(nameof(HasSleepTimer));
            }
        }
    }

    public bool SleepAtEndOfItem
    {
        get => _sleepAtEndOfItem;
        set
        {
            if (SetProperty(ref _sleepAtEndOfItem, value))
            {
                _services.CinemaSleepAtEndOfItem = value;
                OnPropertyChanged(nameof(HasSleepTimer));
            }
        }
    }

    public bool HasSleepTimer => SubtitleOverlayHelper.ComputeHasSleepTimer(SleepAtEndOfItem, SleepTimerLabel);

    public SubtitleStyleSpec SubtitleStyle => SubtitleOverlayHelper.ResolveStyleSpec(_services.Preferences.Current);
    public double SubtitleFontSize => SubtitleStyle.FontSize;
    public double SecondarySubtitleFontSize => SubtitleStyle.SecondaryFontSize;
    public bool HasAbLoop => SubtitleOverlayHelper.ComputeHasAbLoop(_abLoopA, _abLoopB);
    public string AbLoopBadge => SubtitleOverlayHelper.FormatAbLoopBadge(_abLoopA, _abLoopB);

    public void SetAbLoopA()
    {
        _abLoopA = PositionSeconds;
        _services.CinemaPlayer.SetAbLoop(_abLoopA, _abLoopB);
        OnPropertyChanged(nameof(AbLoopBadge));
        OnPropertyChanged(nameof(HasAbLoop));
        ShowStatus(LocalizedStrings.Format("cinema_winCinemastageviewmodelABLoopA", "A–B Loop A set at {0}", SubtitleOverlayHelper.FormatTimestamp(_abLoopA.Value)), "Informational");
    }

    public void SetAbLoopB()
    {
        double candidateB = PositionSeconds;
        double startA = _abLoopA ?? 0;
        if (candidateB <= startA + 0.2)
        {
            ShowStatus(LocalizedStrings.Get("abLoop_tooShort", "B must be >0.2s after A"), "Warning");
            return;
        }
        _abLoopA = startA;
        _abLoopB = candidateB;
        _services.CinemaPlayer.SetAbLoop(_abLoopA, _abLoopB);
        OnPropertyChanged(nameof(AbLoopBadge));
        OnPropertyChanged(nameof(HasAbLoop));
        ShowStatus(LocalizedStrings.Format("cinema_winCinemastageviewmodelABLoopActive", "A–B Loop active: {0}", AbLoopBadge), "Informational");
    }

    public void ClearAbLoop()
    {
        _abLoopA = null;
        _abLoopB = null;
        _services.CinemaPlayer.SetAbLoop(null, null);
        OnPropertyChanged(nameof(AbLoopBadge));
        OnPropertyChanged(nameof(HasAbLoop));
    }

    public bool HasPrimarySubtitle => !string.IsNullOrWhiteSpace(PrimarySubtitleText);
    public bool HasSecondarySubtitle => !string.IsNullOrWhiteSpace(SecondarySubtitleText);
    public bool HasAnySubtitle => HasPrimarySubtitle || HasSecondarySubtitle;
    public bool IsPrimaryAtTop => string.Equals(SubtitleStyle.VerticalPosition, "top", StringComparison.OrdinalIgnoreCase);
    public bool HasTopPrimarySubtitle => HasPrimarySubtitle && IsPrimaryAtTop;
    public bool HasBottomPrimarySubtitle => HasPrimarySubtitle && !IsPrimaryAtTop;
    public bool HasTopAnchoredSecondarySubtitle => HasSecondarySubtitle && SubtitleStyle.SecondaryTopAnchored;
    public bool HasTopStackedSecondaryBelowPrimary => HasSecondarySubtitle && IsPrimaryAtTop && !SubtitleStyle.SecondaryTopAnchored;
    public bool HasBottomStackedSecondarySubtitle => HasSecondarySubtitle && !IsPrimaryAtTop && !SubtitleStyle.SecondaryTopAnchored;
    public bool HasTopSubtitleHost => HasTopPrimarySubtitle || HasTopAnchoredSecondarySubtitle || HasTopStackedSecondaryBelowPrimary;
    public bool HasBottomSubtitleBlock => HasBottomPrimarySubtitle || HasBottomStackedSecondarySubtitle;

    public bool HasMediaLoaded
    {
        get => _hasMediaLoaded;
        private set => SetProperty(ref _hasMediaLoaded, value);
    }

    public bool IsScrubbing
    {
        get => _isScrubbing;
        set => _isScrubbing = value;
    }

    public string CurrentMediaPath => _currentMediaPath;
    public bool CanPlayNext => _playlist.Count > 1 && _playlistIndex >= 0 && _playlistIndex + 1 < _playlist.Count;
    public bool CanPlayPrevious => _playlist.Count > 1 && _playlistIndex > 0;

    public CinemaStageViewModel(AppServices services)
    {
        _services = services;
        _volumePercent = Math.Round(Math.Clamp(services.Preferences.Current.Volume * 100.0, 0, 200));
        _playbackSpeed = MpvPlayerService.ClampSpeed(services.Preferences.Current.PlaybackSpeed);
        _autoNext = services.Preferences.Current.AutoNextEpisode;
        _loopEnabled = services.Preferences.Current.LoopEnabled;
        _audioDelayMs = MpvPlayerService.ClampAudioDelayMs(services.Preferences.Current.AudioDelayMs);
        _isInspectorVisible = services.Preferences.Current.CinemaInspectorVisible;

        SubtitleOptions.Add(new SubtitleTrackOption("off", LocalizedStrings.Get("subtitle_off", "Off"), []));
    }

    public void SyncFromPreferences()
    {
        double vol = Math.Round(Math.Clamp(_services.Preferences.Current.Volume * 100.0, 0, 200));
        double spd = MpvPlayerService.ClampSpeed(_services.Preferences.Current.PlaybackSpeed);
        _volumePercent = vol;
        _playbackSpeed = spd;
        _autoNext = _services.Preferences.Current.AutoNextEpisode;
        _loopEnabled = _services.Preferences.Current.LoopEnabled;
        _audioDelayMs = MpvPlayerService.ClampAudioDelayMs(_services.Preferences.Current.AudioDelayMs);
        OnPropertyChanged(nameof(VolumePercent));
        OnPropertyChanged(nameof(VolumeLabel));
        OnPropertyChanged(nameof(PlaybackSpeed));
        OnPropertyChanged(nameof(AutoNext));
        OnPropertyChanged(nameof(LoopEnabled));
        OnPropertyChanged(nameof(AudioDelayMs));

        _services.CinemaPlayer.SetVolume(vol);
        _services.CinemaPlayer.SetSpeed(spd);
        _services.CinemaPlayer.SetLoop(_loopEnabled);
        _services.CinemaPlayer.SetAudioFilterChain(
            AudioDspPresets.BuildCustomBandsFilterString(GetActiveEqBands(), _services.Preferences.Current.AudioEQEnabled));
        _services.CinemaPlayer.SetAudioDelay(_audioDelayMs / 1000.0);
        NotifySubtitleStyleChanged();
    }

    public void NotifySubtitleStyleChanged()
    {
        OnPropertyChanged(nameof(SubtitleStyle));
        OnPropertyChanged(nameof(SubtitleFontSize));
        OnPropertyChanged(nameof(SecondarySubtitleFontSize));
        OnPropertyChanged(nameof(IsPrimaryAtTop));
        OnPropertyChanged(nameof(HasTopPrimarySubtitle));
        OnPropertyChanged(nameof(HasBottomPrimarySubtitle));
        OnPropertyChanged(nameof(HasTopAnchoredSecondarySubtitle));
        OnPropertyChanged(nameof(HasTopStackedSecondaryBelowPrimary));
        OnPropertyChanged(nameof(HasBottomStackedSecondarySubtitle));
        OnPropertyChanged(nameof(HasTopSubtitleHost));
        OnPropertyChanged(nameof(HasBottomSubtitleBlock));
    }

    public bool LoadMedia(
        string mediaPath,
        IReadOnlyList<string>? playlist = null,
        string? primarySubtitlePath = null,
        string? secondarySubtitlePath = null,
        double? resumePositionSeconds = null)
    {
        if (!_services.CinemaPlayer.IsAvailable)
        {
            ShowStatus(
                _services.CinemaPlayer.UnavailableReason
                ?? "libmpv-2.dll is unavailable. Stage libmpv-2.dll next to Scena.Windows.exe or set SCENA_LIBMPV_DLL.",
                "Error");
            return false;
        }

        _playlistIndex = PlaylistHelper.ApplySelection(_playlist, mediaPath, playlist);

        _currentMediaPath = mediaPath;
        _currentNavKey = $"cinema-{Guid.NewGuid():N}";
        _visitRecorded = false;
        _lastRecordedPosition = -1;
        _lastKnownDuration = 0;
        double? resumePos = resumePositionSeconds is > 0.5 && double.IsFinite(resumePositionSeconds.Value)
            ? resumePositionSeconds.Value
            : null;
        _pendingResumePositionSeconds = resumePos;
        _services.ActiveCinemaMediaPath = mediaPath;
        _services.ActiveCinemaNavKey = _currentNavKey;
        _services.ActiveCinemaTitle = Path.GetFileNameWithoutExtension(mediaPath);
        _services.ActiveCinemaSubtitle = Path.GetFileName(mediaPath);
        _services.ActiveCinemaRecorded = false;
        _services.CinemaAwaitingFileLoaded = true;
        _services.PendingCinemaResumePositionSeconds = resumePos;
        _services.ActiveCinemaLastRecordedPos = -1;
        _services.ActiveCinemaLastKnownDuration = 0;

        Title = Path.GetFileNameWithoutExtension(mediaPath);
        HasMediaLoaded = true;
        _lastPreconnectedKey = null;
        HasRenderedFirstFrame = false;
        StartupPosterUri = StreamStartupPolicy.IsRemoteHttpUri(mediaPath)
            ? null
            : LocalLibraryService.FindSidecarPosterForMedia(mediaPath);
        PrimarySubtitleText = string.Empty;
        SecondarySubtitleText = string.Empty;
        _primaryCues = [];
        _secondaryCues = [];
        ResetSubtitleOptions();

        // Clear any previous status banner strictly BEFORE loading media or subtitles
        // so subtitle parse/load warnings stay visible.
        StatusMessage = string.Empty;
        IsStatusOpen = false;

        if (!_services.Playback.ActivateSource(
                PlaybackSourceKind.Cinema,
                Title,
                Path.GetFileName(mediaPath),
                isPlaying: true,
                volumePercent: _volumePercent,
                speed: _playbackSpeed))
        {
            ShowStatus("Playback activation was superseded by another source.", "Warning");
            return false;
        }

        bool loaded = _services.CinemaPlayer.Load(mediaPath, autoPlay: true);
        if (!loaded)
        {
            _services.CinemaAwaitingFileLoaded = false;
            _services.PendingCinemaResumePositionSeconds = null;
            _pendingResumePositionSeconds = null;
            ShowStatus($"Failed to open media: {mediaPath}", "Error");
            return false;
        }

        // Apply preferences AFTER loadfile replaces the previous source so stale snapshots cannot attach to the new navKey.
        SyncFromPreferences();

        // Auto-discover sidecar subtitles matching media stem without duplicating explicit tracks.
        var discovered = SubtitleOverlayHelper.DiscoverSidecarSubtitles(mediaPath);
        string? explicitPrimaryFull = !string.IsNullOrWhiteSpace(primarySubtitlePath)
            ? Path.GetFullPath(primarySubtitlePath)
            : null;
        string? explicitSecondaryFull = !string.IsNullOrWhiteSpace(secondarySubtitlePath)
            ? Path.GetFullPath(secondarySubtitlePath)
            : null;

        string? chosenPrimaryFull = explicitPrimaryFull;
        if (!string.IsNullOrWhiteSpace(primarySubtitlePath))
        {
            LoadSubtitleFile(primarySubtitlePath, isSecondary: false, notifyOnSuccess: false);
        }
        else
        {
            var autoPrimary = discovered.FirstOrDefault(
                p => explicitSecondaryFull is null || !string.Equals(p, explicitSecondaryFull, StringComparison.OrdinalIgnoreCase));
            if (autoPrimary is not null)
            {
                chosenPrimaryFull = autoPrimary;
                LoadSubtitleFile(autoPrimary, isSecondary: false, notifyOnSuccess: false);
            }
        }

        if (!string.IsNullOrWhiteSpace(secondarySubtitlePath))
        {
            LoadSubtitleFile(secondarySubtitlePath, isSecondary: true, notifyOnSuccess: false);
        }
        else
        {
            var autoSecondary = discovered.FirstOrDefault(
                p => chosenPrimaryFull is null || !string.Equals(p, chosenPrimaryFull, StringComparison.OrdinalIgnoreCase));
            if (autoSecondary is not null)
            {
                LoadSubtitleFile(autoSecondary, isSecondary: true, notifyOnSuccess: false);
            }
        }

        OnPropertyChanged(nameof(CanPlayNext));
        OnPropertyChanged(nameof(CanPlayPrevious));
        RebuildQueueItems();
        _ = PushContextualRatingsForMediaAsync(mediaPath, Title);
        return true;
    }

    private async Task PushContextualRatingsForMediaAsync(string mediaPath, string title)
    {
        try
        {
            string? imdbId = null;
            int? year = null;
            if (_services.Kernel.IsAvailable)
            {
                var parsed = _services.Kernel.ParseMediaFilename(mediaPath);
                year = parsed.Year;
                if (!string.IsNullOrWhiteSpace(parsed.Title)) title = parsed.Title;
            }
            var resolved = await _services.Ratings.ResolveMediaRatingsAsync(
                title: title,
                year: year,
                knownImdbId: imdbId,
                subjectPinKey: LocalLibraryService.BuildPinSubjectKey(mediaPath));
            ContextualRatingsChanged?.Invoke(resolved);
        }
        catch { }
    }

    public bool LoadSubtitleFile(string path, bool isSecondary, bool notifyOnSuccess = true)
    {
        if (!_services.Kernel.IsAvailable)
        {
            ShowStatus("Rust spina_kernel.dll is unavailable; subtitle parsing requires the native core.", "Warning");
            return false;
        }

        string? format = SubtitleOverlayHelper.DetectFormat(path);
        if (format is null || !File.Exists(path))
        {
            ShowStatus($"Unsupported or missing subtitle file: {path}", "Warning");
            return false;
        }

        try
        {
            byte[] bytes = File.ReadAllBytes(path);
            var cues = _services.Kernel.ParseSubtitles(bytes, format);
            string id = $"{(isSecondary ? "sec" : "pri")}:{Path.GetFullPath(path)}";
            string label = SubtitleOverlayHelper.InferLabel(path);

            var existing = SubtitleOptions.FirstOrDefault(o => string.Equals(o.Id, id, StringComparison.OrdinalIgnoreCase));
            if (existing is null)
            {
                SubtitleOptions.Add(new SubtitleTrackOption(id, label, cues));
            }

            if (isSecondary)
            {
                _secondaryCues = cues;
                _secondaryEmbeddedTrackId = null;
            }
            else
            {
                _primaryCues = cues;
                _primaryEmbeddedTrackId = null;
            }
            SyncNativeEmbeddedSubtitleTrack();
            UpdateActiveSubtitles(PositionSeconds);
            if (notifyOnSuccess)
            {
                ShowStatus($"Loaded {(isSecondary ? "secondary" : "primary")} subtitle: {Path.GetFileName(path)} ({cues.Count} cues)", "Informational");
            }
            return true;
        }
        catch (Exception ex)
        {
            ShowStatus($"Subtitle parse error: {ex.Message}", "Warning");
            return false;
        }
    }

    public void SelectPrimarySubtitle(SubtitleTrackOption? option)
    {
        if (option?.EmbeddedTrackId is { } sid)
        {
            _primaryCues = [];
            _primaryEmbeddedTrackId = sid;
        }
        else
        {
            _primaryCues = option?.Cues ?? [];
            _primaryEmbeddedTrackId = null;
        }
        SyncNativeEmbeddedSubtitleTrack();
        UpdateActiveSubtitles(PositionSeconds);
    }

    public void SelectSecondarySubtitle(SubtitleTrackOption? option)
    {
        if (option?.EmbeddedTrackId is { } sid)
        {
            _secondaryCues = [];
            _secondaryEmbeddedTrackId = sid;
        }
        else
        {
            _secondaryCues = option?.Cues ?? [];
            _secondaryEmbeddedTrackId = null;
        }
        SyncNativeEmbeddedSubtitleTrack();
        UpdateActiveSubtitles(PositionSeconds);
    }

    private void SyncNativeEmbeddedSubtitleTrack()
    {
        int? activeSid = _primaryEmbeddedTrackId ?? _secondaryEmbeddedTrackId;
        if (activeSid is > 0)
        {
            _services.CinemaPlayer.SetSubtitleTrack(activeSid.Value, renderNative: true);
        }
        else
        {
            // Keep native mpv sub renderer disabled so dual XAML overlay never doubles text.
            _services.CinemaPlayer.SetSubtitleTrack(0, renderNative: false);
        }
    }

    public void RefreshTracks()
    {
        AudioTracks.Clear();
        var tracks = _services.CinemaPlayer.GetTracks();
        foreach (var track in tracks.Where(t => string.Equals(t.Type, "audio", StringComparison.OrdinalIgnoreCase)))
        {
            AudioTracks.Add(track);
        }

        string embeddedPrefix = LocalizedStrings.Get("subtitle_embeddedLabel", "Embedded");
        var seenSubIds = new HashSet<string>(SubtitleOptions.Select(o => o.Id), StringComparer.OrdinalIgnoreCase);
        foreach (var sub in tracks.Where(t => string.Equals(t.Type, "sub", StringComparison.OrdinalIgnoreCase)))
        {
            string id = $"emb:{sub.Id}";
            if (seenSubIds.Add(id))
            {
                string label = $"{embeddedPrefix} · {sub.DisplayLabel}";
                SubtitleOptions.Add(new SubtitleTrackOption(id, label, [], EmbeddedTrackId: sub.Id));
            }
        }
    }

    private static bool SourcesMatch(string? a, string? b)
    {
        if (string.IsNullOrWhiteSpace(a) || string.IsNullOrWhiteSpace(b))
        {
            return false;
        }
        return string.Equals(a.Trim(), b.Trim(), StringComparison.OrdinalIgnoreCase);
    }

    public void OnFileLoaded(string loadedSource)
    {
        if (string.IsNullOrWhiteSpace(_currentMediaPath) || (!string.IsNullOrWhiteSpace(loadedSource) && !SourcesMatch(loadedSource, _currentMediaPath)))
        {
            return;
        }

        // AppServices.OnCinemaFileLoaded owns the authoritative resume seek + initial record even if this page navigated away.
        _visitRecorded = _services.ActiveCinemaRecorded;
        _lastRecordedPosition = _services.ActiveCinemaLastRecordedPos;
        _pendingResumePositionSeconds = _services.PendingCinemaResumePositionSeconds;
        if (_lastRecordedPosition > 0)
        {
            PositionSeconds = _lastRecordedPosition;
        }
        RefreshChapters();
        RebuildQueueItems();
    }

    public void OnEndOfFile(string finishedSource)
    {
        if (SleepAtEndOfItem || _services.CinemaSleepTriggeredPending)
        {
            _services.CinemaSleepTriggeredPending = false;
            SleepAtEndOfItem = false;
            SleepTimerLabel = LocalizedStrings.Get("sleepTimer_off", "Off");
            _services.CinemaPlayer.Pause();
            ShowStatus(LocalizedStrings.Get("sleepTimer_cancelled", "Sleep timer stopped playback at end of item."), "Informational");
            return;
        }
        // Authoritative EOF completion recording now executes in AppServices.OnCinemaEof BEFORE PlayNext runs.
        if (string.IsNullOrWhiteSpace(_currentMediaPath) || (!string.IsNullOrWhiteSpace(finishedSource) && !SourcesMatch(finishedSource, _currentMediaPath)))
        {
            return;
        }
        _lastRecordedPosition = _services.ActiveCinemaLastRecordedPos;
    }

    public void ApplyPlayerState(MpvStateSnapshot snapshot)
    {
        // Guard against stale snapshots from a previously loaded source during rapid track transitions.
        if (!string.IsNullOrWhiteSpace(_currentMediaPath)
            && !string.IsNullOrWhiteSpace(snapshot.CurrentSource)
            && !SourcesMatch(snapshot.CurrentSource, _currentMediaPath))
        {
            return;
        }

        if (snapshot.IsLoaded || !string.IsNullOrWhiteSpace(snapshot.CurrentSource))
        {
            HasMediaLoaded = true;
            if (!string.IsNullOrWhiteSpace(snapshot.CurrentSource))
            {
                if (string.IsNullOrWhiteSpace(_currentMediaPath)
                    && SourcesMatch(snapshot.CurrentSource, _services.ActiveCinemaMediaPath))
                {
                    _currentNavKey = _services.ActiveCinemaNavKey ?? string.Empty;
                    _visitRecorded = _services.ActiveCinemaRecorded;
                    _lastRecordedPosition = _services.ActiveCinemaLastRecordedPos;
                    _lastKnownDuration = _services.ActiveCinemaLastKnownDuration;
                }
                _currentMediaPath = snapshot.CurrentSource!;
                Title = !string.IsNullOrWhiteSpace(snapshot.MediaTitle)
                    ? snapshot.MediaTitle!
                    : Path.GetFileNameWithoutExtension(snapshot.CurrentSource!);
            }
        }
        IsPlaying = snapshot.IsPlaying;
        IsMuted = snapshot.IsMuted;
        IsBuffering = snapshot.IsBuffering;
        BufferPercent = snapshot.BufferPercent;
        if (!HasRenderedFirstFrame && snapshot.IsPlaying && snapshot.PositionSeconds > 0.15)
        {
            MarkFirstVideoFrameRendered();
        }
        string? nextPreconnect = StreamStartupPolicy.ResolveNextQueuePreconnectUrl(
            _playlist,
            _playlistIndex,
            snapshot.PositionSeconds,
            DurationSeconds,
            _services.CinemaPlayer.IsPrivateSession);
        if (nextPreconnect is not null)
        {
            string key = $"{_currentNavKey}|{nextPreconnect}";
            if (!string.Equals(_lastPreconnectedKey, key, StringComparison.Ordinal))
            {
                _lastPreconnectedKey = key;
                (PreconnectHandler ?? DefaultPreconnectRemoteUrl)(nextPreconnect);
            }
        }
        if (!_isScrubbing && (snapshot.IsLoaded || snapshot.PositionSeconds > 0))
        {
            PositionSeconds = snapshot.PositionSeconds;
        }
        if (snapshot.DurationSeconds > 0)
        {
            DurationSeconds = snapshot.DurationSeconds;
            _lastKnownDuration = snapshot.DurationSeconds;
            _services.ActiveCinemaLastKnownDuration = snapshot.DurationSeconds;
        }

        string res = snapshot.VideoWidth > 0 && snapshot.VideoHeight > 0
            ? $"{snapshot.VideoWidth}×{snapshot.VideoHeight}"
            : string.Empty;
        string hw = string.IsNullOrWhiteSpace(snapshot.HwdecCurrent) ? "sw" : snapshot.HwdecCurrent;
        string codec = string.IsNullOrWhiteSpace(snapshot.VideoCodec) ? string.Empty : snapshot.VideoCodec;
        var badgeParts = new[] { res, codec, $"hwdec:{hw}" }.Where(p => !string.IsNullOrWhiteSpace(p));
        MediaBadge = string.Join(" · ", badgeParts);

        _services.Playback.UpdateState(
            PlaybackSourceKind.Cinema,
            isPlaying: snapshot.IsPlaying,
            title: Title,
            subtitle: MediaBadge,
            positionSeconds: snapshot.PositionSeconds,
            durationSeconds: snapshot.DurationSeconds);

        // Keep app-lifetime subtitle metadata fresh and ignore unloaded EOF resets or pending new opens.
        if (!string.IsNullOrWhiteSpace(MediaBadge)
            && SourcesMatch(_services.ActiveCinemaMediaPath, _currentMediaPath))
        {
            _services.ActiveCinemaSubtitle = MediaBadge;
        }
        if (!string.IsNullOrWhiteSpace(Title)
            && SourcesMatch(_services.ActiveCinemaMediaPath, _currentMediaPath))
        {
            _services.ActiveCinemaTitle = Title;
        }

        if (!snapshot.IsLoaded || _services.CinemaAwaitingFileLoaded || _services.PendingCinemaResumePositionSeconds is > 0.5)
        {
            return;
        }

        _visitRecorded = _services.ActiveCinemaRecorded;
        if (_visitRecorded
            && !string.IsNullOrWhiteSpace(_currentMediaPath)
            && !string.IsNullOrWhiteSpace(_currentNavKey)
            && (Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 5.0
                || (!snapshot.IsPlaying && snapshot.PositionSeconds > 0 && Math.Abs(snapshot.PositionSeconds - _lastRecordedPosition) >= 1.0)))
        {
            _lastRecordedPosition = snapshot.PositionSeconds;
            _services.ActiveCinemaLastRecordedPos = snapshot.PositionSeconds;
            string? localPoster = LocalLibraryService.FindSidecarPosterForMedia(_currentMediaPath);
            _services.WatchHistory.RecordLocalMediaVisit(
                _currentMediaPath,
                Title,
                subtitle: string.IsNullOrWhiteSpace(MediaBadge) ? Path.GetFileName(_currentMediaPath) : MediaBadge,
                artworkUrl: localPoster,
                positionSeconds: snapshot.PositionSeconds,
                durationSeconds: _lastKnownDuration > 0 ? _lastKnownDuration : snapshot.DurationSeconds,
                navigationKey: _currentNavKey);
        }
    }

    public void TogglePlayPause()
    {
        if (!HasMediaLoaded)
        {
            return;
        }
        var snap = _services.CinemaPlayer.State;
        if (!snap.IsLoaded && !string.IsNullOrWhiteSpace(_currentMediaPath))
        {
            LoadMedia(_currentMediaPath, playlist: null);
            return;
        }
        if (snap.IsPaused)
        {
            if (_services.Playback.ActivateSource(PlaybackSourceKind.Cinema, Title, MediaBadge, isPlaying: true))
            {
                _services.CinemaPlayer.Play();
            }
        }
        else
        {
            _services.CinemaPlayer.Pause();
            _services.Playback.ReportPaused(PlaybackSourceKind.Cinema);
        }
    }

    public void ToggleMute()
    {
        bool next = !IsMuted;
        _services.CinemaPlayer.SetMuted(next);
        IsMuted = next;
    }

    public bool PlayNext()
    {
        if (!CanPlayNext)
        {
            return false;
        }
        _playlistIndex++;
        return LoadMedia(_playlist[_playlistIndex], playlist: null);
    }

    public bool PlayPrevious()
    {
        if (!CanPlayPrevious)
        {
            return false;
        }
        _playlistIndex--;
        return LoadMedia(_playlist[_playlistIndex], playlist: null);
    }

    public void CaptureScreenshot()
    {
        if (!HasMediaLoaded)
        {
            return;
        }
        string picturesDir = Environment.GetFolderPath(Environment.SpecialFolder.MyPictures);
        string folder = Path.Combine(string.IsNullOrWhiteSpace(picturesDir) ? Path.GetTempPath() : picturesDir, "Scena");
        string stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        string target = Path.Combine(folder, $"scena-{stamp}.png");
        bool includeSubs = _services.Preferences.Current.ScreenshotIncludeSubtitles;
        if (_services.CinemaPlayer.CaptureScreenshot(target, out string? error, includeSubtitles: includeSubs))
        {
            ShowStatus($"Screenshot saved: {target}", "Success");
        }
        else
        {
            ShowStatus(error ?? "Failed to capture video frame.", "Warning");
        }
    }

    public void ShowStatus(string message, string severity)
    {
        StatusMessage = message;
        StatusSeverity = severity;
        IsStatusOpen = true;
    }

    private void ResetSubtitleOptions()
    {
        _primaryEmbeddedTrackId = null;
        _secondaryEmbeddedTrackId = null;
        _services.CinemaPlayer.SetSubtitleTrack(0, renderNative: false);
        SubtitleOptions.Clear();
        SubtitleOptions.Add(new SubtitleTrackOption("off", LocalizedStrings.Get("subtitle_off", "Off"), []));
    }

    private void UpdateActiveSubtitles(double timeSeconds)
    {
        PrimarySubtitleText = SubtitleOverlayHelper.ActiveCueText(_primaryCues, timeSeconds - _primarySubOffsetSeconds) ?? string.Empty;
        SecondarySubtitleText = SubtitleOverlayHelper.ActiveCueText(_secondaryCues, timeSeconds - _secondarySubOffsetSeconds) ?? string.Empty;
    }
}
