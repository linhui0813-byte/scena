using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed record SubtitleTrackOption(string Id, string Label, IReadOnlyList<SubtitleCue> Cues);

public sealed class CinemaStageViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly List<string> _playlist = [];
    private int _playlistIndex = -1;

    private string _title = LocalizedStrings.Get("cinema_title", "Cinema Stage");
    private string _mediaBadge = LocalizedStrings.IsChinese ? "就绪" : "Ready";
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
    private string _currentMediaPath = string.Empty;
    private string _currentNavKey = string.Empty;
    private bool _visitRecorded;
    private double _lastRecordedPosition = -1;
    private double _lastKnownDuration;
    private double? _pendingResumePositionSeconds;
    private bool _hasMediaLoaded;
    private bool _isScrubbing;

    public ObservableCollection<MediaTrackInfo> AudioTracks { get; } = [];
    public ObservableCollection<SubtitleTrackOption> SubtitleOptions { get; } = [];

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
        ? (LocalizedStrings.IsChinese ? "暂停" : "Pause")
        : (LocalizedStrings.IsChinese ? "播放" : "Play");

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
            double clamped = double.IsFinite(value) ? Math.Clamp(value, 0, 150) : 100;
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
            double clamped = double.IsFinite(value) ? Math.Clamp(value, 0.5, 3.0) : 1.0;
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
        ShowStatus(LocalizedStrings.IsChinese
            ? $"A–B 循环起点 A 已设为 {SubtitleOverlayHelper.FormatTimestamp(_abLoopA.Value)}"
            : $"A–B Loop A set at {SubtitleOverlayHelper.FormatTimestamp(_abLoopA.Value)}", "Informational");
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
        ShowStatus(LocalizedStrings.IsChinese
            ? $"A–B 循环已启用：{AbLoopBadge}"
            : $"A–B Loop active: {AbLoopBadge}", "Informational");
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
        _volumePercent = Math.Round(Math.Clamp(services.Preferences.Current.Volume * 100.0, 0, 150));
        _playbackSpeed = Math.Clamp(services.Preferences.Current.PlaybackSpeed, 0.5, 3.0);
        _autoNext = services.Preferences.Current.AutoNextEpisode;
        _loopEnabled = services.Preferences.Current.LoopEnabled;

        SubtitleOptions.Add(new SubtitleTrackOption("off", LocalizedStrings.Get("subtitle_off", "Off"), []));
    }

    public void SyncFromPreferences()
    {
        double vol = Math.Round(Math.Clamp(_services.Preferences.Current.Volume * 100.0, 0, 150));
        double spd = Math.Clamp(_services.Preferences.Current.PlaybackSpeed, 0.5, 3.0);
        _volumePercent = vol;
        _playbackSpeed = spd;
        _autoNext = _services.Preferences.Current.AutoNextEpisode;
        _loopEnabled = _services.Preferences.Current.LoopEnabled;
        OnPropertyChanged(nameof(VolumePercent));
        OnPropertyChanged(nameof(VolumeLabel));
        OnPropertyChanged(nameof(PlaybackSpeed));
        OnPropertyChanged(nameof(AutoNext));
        OnPropertyChanged(nameof(LoopEnabled));

        _services.CinemaPlayer.SetVolume(vol);
        _services.CinemaPlayer.SetSpeed(spd);
        _services.CinemaPlayer.SetLoop(_loopEnabled);
        _services.CinemaPlayer.SetAudioFilterChain(
            AudioDspPresets.BuildFilterString(_services.Preferences.Current.AudioEQPreset, _services.Preferences.Current.AudioEQEnabled));
        _services.CinemaPlayer.SetAudioDelay(_services.Preferences.Current.AudioDelayMs / 1000.0);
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
        return true;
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
            }
            else
            {
                _primaryCues = cues;
            }
            // Keep native mpv sub renderer disabled so dual XAML overlay never doubles text.
            _services.CinemaPlayer.SetSubtitleTrack(0, renderNative: false);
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
        _primaryCues = option?.Cues ?? [];
        UpdateActiveSubtitles(PositionSeconds);
    }

    public void SelectSecondarySubtitle(SubtitleTrackOption? option)
    {
        _secondaryCues = option?.Cues ?? [];
        UpdateActiveSubtitles(PositionSeconds);
    }

    public void RefreshTracks()
    {
        AudioTracks.Clear();
        var tracks = _services.CinemaPlayer.GetTracks();
        foreach (var track in tracks.Where(t => string.Equals(t.Type, "audio", StringComparison.OrdinalIgnoreCase)))
        {
            AudioTracks.Add(track);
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
    }

    public void OnEndOfFile(string finishedSource)
    {
        if (SleepAtEndOfItem)
        {
            SleepAtEndOfItem = false;
            SleepTimerLabel = "Off";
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
        if (_services.CinemaPlayer.CaptureScreenshot(target, out string? error))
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
        SubtitleOptions.Clear();
        SubtitleOptions.Add(new SubtitleTrackOption("off", LocalizedStrings.Get("subtitle_off", "Off"), []));
    }

    private void UpdateActiveSubtitles(double timeSeconds)
    {
        PrimarySubtitleText = SubtitleOverlayHelper.ActiveCueText(_primaryCues, timeSeconds - _primarySubOffsetSeconds) ?? string.Empty;
        SecondarySubtitleText = SubtitleOverlayHelper.ActiveCueText(_secondaryCues, timeSeconds - _secondarySubOffsetSeconds) ?? string.Empty;
    }
}
