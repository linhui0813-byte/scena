using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class ChannelToggleRow : ObservableObject
{
    private readonly AppServices _services;
    private readonly Action _onChanged;
    private readonly Action<string> _onError;
    private bool _isEnabled;
    private bool _useIsolatedProfile;

    public ChannelInfo Info { get; }
    public string Name => Info.Name;
    public string CategoryLabel => Info.Section.ToString();
    public string StoreUuidShort => Info.DataStoreUuid.Length >= 8 ? Info.DataStoreUuid[..8] : Info.DataStoreUuid;
    public string DrmLabel => Info.DrmProtected ? "PlayReady / Widevine DRM" : "Standard Web";
    public string OriginLabel => Info.IsBuiltIn ? "Built-in" : "Plugin";
    public string IsolateAutomationName => LocalizedStrings.Format("settings_isolateChannelA11y", "Isolate profile for {0}", Name);
    public string EnableAutomationName => LocalizedStrings.Format("settings_enableChannelA11y", "Enable {0}", Name);
    public string ProfileBadgeLabel => WebChannelPolicyService.FormatProfileBadge(
        Info,
        _services.Preferences.IsChannelSecret(Info.PluginId),
        _useIsolatedProfile);

    public bool IsEnabled
    {
        get => _isEnabled;
        set
        {
            if (_isEnabled == value)
            {
                return;
            }
            if (!_services.Preferences.SetChannelEnabled(Info.PluginId, value))
            {
                _onError($"Failed to save enabled state for '{Info.Name}'. Preferences file may be locked or corrupt.");
                OnPropertyChanged();
                return;
            }
            _isEnabled = value;
            OnPropertyChanged();
            _onChanged();
        }
    }

    public bool UseIsolatedProfile
    {
        get => _useIsolatedProfile;
        set
        {
            if (_useIsolatedProfile == value)
            {
                return;
            }
            if (!_services.Preferences.SetChannelIsolated(Info.PluginId, value))
            {
                _onError($"Failed to save profile isolation preference for '{Info.Name}'.");
                OnPropertyChanged();
                return;
            }
            _useIsolatedProfile = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(ProfileBadgeLabel));
        }
    }

    public ChannelToggleRow(ChannelInfo info, AppServices services, Action onChanged, Action<string> onError)
    {
        Info = info;
        _services = services;
        _onChanged = onChanged;
        _onError = onError;
        _isEnabled = services.Preferences.IsChannelEnabled(info.PluginId);
        _useIsolatedProfile = services.Preferences.IsChannelIsolated(info.PluginId);
    }
}

public sealed class SettingsViewModel : ObservableObject
{
    private readonly AppServices _services;
    private readonly Action<string> _onThemeChanged;
    private readonly Action _onCatalogChanged;
    private readonly Action _onRatingsChanged;

    private int _selectedTabIndex;
    private double _volumePercent;
    private double _playbackSpeed;
    private bool _autoNextEpisode;
    private bool _loopEnabled;
    private bool _doubanEnabled;
    private bool _isHistoryPaused;
    private bool _showLegacyProfileNotice;
    private string _imdbStatusSummary = string.Empty;
    private string _imdbPathText = string.Empty;
    private string _kernelStatusSummary = string.Empty;
    private string _supportDirText = string.Empty;
    private string _statusMessage = string.Empty;
    private bool _isStatusOpen;
    private string _statusSeverity = "Informational";

    public ObservableCollection<ChannelToggleRow> ChannelRows { get; } = [];
    public ObservableCollection<string> HiddenFolders { get; } = [];

    public int SelectedTabIndex
    {
        get => _selectedTabIndex;
        set => SetProperty(ref _selectedTabIndex, value);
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

    public string StatusSeverity
    {
        get => _statusSeverity;
        private set => SetProperty(ref _statusSeverity, value);
    }

    public bool ShowLegacyProfileNotice
    {
        get => _showLegacyProfileNotice;
        private set => SetProperty(ref _showLegacyProfileNotice, value);
    }

    public string LegacyProfileNoticeText => LocalizedStrings.Get(
        "settings_legacyProfilesNotice",
        "Legacy per-channel profiles were detected. Default channels now share one SSO profile, so a one-time sign-in may be needed.");

    public string CurrentTheme => _services.Preferences.Current.Theme?.Trim().ToLowerInvariant() switch
    {
        "light" => "light",
        "system" => "system",
        _ => "dark",
    };

    public bool IsDarkTheme
    {
        get => CurrentTheme == "dark";
        set
        {
            if (value)
            {
                ApplyThemePreference("dark");
            }
        }
    }

    public bool IsLightTheme
    {
        get => CurrentTheme == "light";
        set
        {
            if (value)
            {
                ApplyThemePreference("light");
            }
        }
    }

    public bool IsSystemTheme
    {
        get => CurrentTheme == "system";
        set
        {
            if (value)
            {
                ApplyThemePreference("system");
            }
        }
    }

    private void ApplyThemePreference(string next)
    {
        if (string.Equals(CurrentTheme, next, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }
        if (!_services.Preferences.Update(p => p.Theme = next))
        {
            ReportError("Failed to save theme preference. Preferences file may be locked or corrupt.");
            NotifyThemeChanged();
            return;
        }
        NotifyThemeChanged();
        _onThemeChanged(next);
    }

    private void NotifyThemeChanged()
    {
        OnPropertyChanged(nameof(CurrentTheme));
        OnPropertyChanged(nameof(IsDarkTheme));
        OnPropertyChanged(nameof(IsLightTheme));
        OnPropertyChanged(nameof(IsSystemTheme));
    }

    public double VolumePercent
    {
        get => _volumePercent;
        set
        {
            double normalized = double.IsFinite(value)
                ? Math.Clamp(value, 0.0, 150.0)
                : Math.Round(Spina.Generated.SpinaDefaults.Volume * 100.0);
            if (Math.Abs(_volumePercent - normalized) < 0.001)
            {
                if (!double.IsFinite(value))
                {
                    OnPropertyChanged();
                }
                return;
            }
            double normalizedVolume = Math.Clamp(normalized / 100.0, 0.0, 1.5);
            if (!_services.Preferences.Update(p => p.Volume = normalizedVolume))
            {
                ReportError("Failed to save default volume preference.");
                OnPropertyChanged();
                return;
            }
            _volumePercent = normalized;
            OnPropertyChanged();
            _services.CinemaPlayer.SetVolume(normalized);
            _services.PodcastPlayer.SetVolume(normalized);
        }
    }

    public double PlaybackSpeed
    {
        get => _playbackSpeed;
        set
        {
            double normalized = double.IsFinite(value)
                ? Math.Clamp(value, 0.5, 3.0)
                : 1.0;
            if (Math.Abs(_playbackSpeed - normalized) < 0.001)
            {
                if (!double.IsFinite(value))
                {
                    OnPropertyChanged();
                }
                return;
            }
            if (!_services.Preferences.Update(p => p.PlaybackSpeed = normalized))
            {
                ReportError("Failed to save default playback speed preference.");
                OnPropertyChanged();
                return;
            }
            _playbackSpeed = normalized;
            OnPropertyChanged();
            _services.CinemaPlayer.SetSpeed(normalized);
            _services.PodcastPlayer.SetSpeed(normalized);
        }
    }

    public bool AutoNextEpisode
    {
        get => _autoNextEpisode;
        set
        {
            if (_autoNextEpisode == value)
            {
                return;
            }
            if (!_services.Preferences.Update(p => p.AutoNextEpisode = value))
            {
                ReportError("Failed to save auto-next preference.");
                OnPropertyChanged();
                return;
            }
            _autoNextEpisode = value;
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
                ReportError("Failed to save loop preference.");
                OnPropertyChanged();
                return;
            }
            _loopEnabled = value;
            OnPropertyChanged();
            _services.CinemaPlayer.SetLoop(value);
        }
    }

    public bool DoubanEnabled
    {
        get => _doubanEnabled;
        set
        {
            if (_doubanEnabled == value)
            {
                return;
            }
            if (!_services.Preferences.Update(p => p.DoubanEnabled = value))
            {
                ReportError("Failed to save Douban preference.");
                OnPropertyChanged();
                return;
            }
            _doubanEnabled = value;
            OnPropertyChanged();
            _onRatingsChanged();
        }
    }

    public bool IsHistoryPaused
    {
        get => _isHistoryPaused;
        set
        {
            if (_isHistoryPaused == value)
            {
                return;
            }
            if (!_services.WatchHistory.SetPaused(value))
            {
                ReportError(_services.WatchHistory.StatusMessage ?? "Failed to update Watch History pause state.");
                OnPropertyChanged();
                return;
            }
            _isHistoryPaused = value;
            OnPropertyChanged();
        }
    }

    public bool HasHiddenFolders => HiddenFolders.Count > 0;
    public bool HasNoHiddenFolders => HiddenFolders.Count == 0;

    public string ImdbStatusSummary
    {
        get => _imdbStatusSummary;
        private set => SetProperty(ref _imdbStatusSummary, value);
    }

    public string ImdbPathText
    {
        get => _imdbPathText;
        private set => SetProperty(ref _imdbPathText, value);
    }

    public string KernelStatusSummary
    {
        get => _kernelStatusSummary;
        private set => SetProperty(ref _kernelStatusSummary, value);
    }

    public string SupportDirText
    {
        get => _supportDirText;
        private set => SetProperty(ref _supportDirText, value);
    }

    public SettingsViewModel(
        AppServices services,
        Action<string> onThemeChanged,
        Action onCatalogChanged,
        Action onRatingsChanged)
    {
        _services = services;
        _onThemeChanged = onThemeChanged;
        _onCatalogChanged = onCatalogChanged;
        _onRatingsChanged = onRatingsChanged;

        _volumePercent = Math.Round(services.Preferences.Current.Volume * 100.0);
        _playbackSpeed = services.Preferences.Current.PlaybackSpeed;
        _autoNextEpisode = services.Preferences.Current.AutoNextEpisode;
        _loopEnabled = services.Preferences.Current.LoopEnabled;
        _doubanEnabled = services.Preferences.Current.DoubanEnabled;
        _isHistoryPaused = services.WatchHistory.Document.IsHistoryPaused;
        _supportDirText = services.Preferences.SupportDirectory;
        _imdbPathText = services.Preferences.ImdbDatabasePath;

        RefreshStatus();
        PopulateChannels();
        ReloadHiddenFolders();
    }

    public void RefreshStatus()
    {
        string kernelPart = _services.Kernel.IsAvailable
            ? $"Rust ABI v{_services.Kernel.AbiVersion} ({Path.GetFileName(_services.Kernel.ResolvedLibraryPath ?? "spina_kernel.dll")})"
            : $"Rust unavailable · {_services.Kernel.UnavailableReason}";
        string mpvPart = _services.CinemaPlayer.IsAvailable
            ? $"libmpv ready ({Path.GetFileName(_services.CinemaPlayer.ResolvedLibraryPath ?? "libmpv-2.dll")})"
            : "libmpv missing";
        KernelStatusSummary = $"{kernelPart} · {mpvPart}";

        var imdb = _services.Ratings.GetIMDbStatus();
        ImdbStatusSummary = imdb.Exists && imdb.RowCount > 0
            ? $"Installed · {imdb.RowCount:N0} ratings · Run {imdb.RunDate ?? "local"}"
            : "Not installed · Offline IMDb SQLite index is optional and can be imported via Rust core.";

        _isHistoryPaused = _services.WatchHistory.Document.IsHistoryPaused;
        OnPropertyChanged(nameof(IsHistoryPaused));

        var isolatedSet = new HashSet<string>(_services.Preferences.Current.IsolatedProfilePluginIds, StringComparer.OrdinalIgnoreCase);
        ShowLegacyProfileNotice = !_services.Preferences.Current.LegacyProfileNoticeDismissed
            && WebChannelPolicyService.DetectLegacyPerChannelProfiles(
                _services.Preferences.WebChannelsRootPath,
                _services.Channels.Channels,
                isolatedSet);

        ReloadHiddenFolders();
    }

    public void DismissLegacyProfileNotice()
    {
        if (!_services.Preferences.Update(p => p.LegacyProfileNoticeDismissed = true))
        {
            ReportError("Failed to save notice dismissal.");
            return;
        }
        ShowLegacyProfileNotice = false;
    }

    public void ClearWatchHistory()
    {
        if (_services.WatchHistory.ClearHistory())
        {
            ReportSuccess("Recently Watched history cleared. Hidden folders were kept.");
        }
        else
        {
            ReportError(_services.WatchHistory.StatusMessage ?? "Failed to clear watch history.");
        }
    }

    public void AddHiddenFolder(string folderPath)
    {
        if (_services.WatchHistory.AddHiddenFolder(folderPath))
        {
            ReloadHiddenFolders();
            ReportSuccess($"Hidden folder added: {folderPath}");
        }
        else
        {
            ReportError(_services.WatchHistory.StatusMessage ?? "Failed to add hidden folder.");
        }
    }

    public void RemoveHiddenFolder(string folderPath)
    {
        if (_services.WatchHistory.RemoveHiddenFolder(folderPath))
        {
            ReloadHiddenFolders();
        }
        else
        {
            ReportError(_services.WatchHistory.StatusMessage ?? "Failed to remove hidden folder.");
        }
    }

    public void ReportError(string message)
    {
        StatusMessage = message;
        StatusSeverity = "Error";
        IsStatusOpen = true;
    }

    public void ReportSuccess(string message)
    {
        StatusMessage = message;
        StatusSeverity = "Success";
        IsStatusOpen = true;
    }

    private void ReloadHiddenFolders()
    {
        HiddenFolders.Clear();
        var merged = _services.Preferences.Current.HiddenFolders
            .Concat(_services.WatchHistory.Document.HiddenFolderPaths)
            .Where(f => !string.IsNullOrWhiteSpace(f))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(f => f, StringComparer.OrdinalIgnoreCase);
        foreach (string folder in merged)
        {
            HiddenFolders.Add(folder);
        }
        OnPropertyChanged(nameof(HasHiddenFolders));
        OnPropertyChanged(nameof(HasNoHiddenFolders));
    }

    private void PopulateChannels()
    {
        ChannelRows.Clear();
        foreach (var ch in _services.Channels.Channels
                     .OrderByDescending(c => c.IsBuiltIn)
                     .ThenBy(c => c.Section)
                     .ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase))
        {
            ChannelRows.Add(new ChannelToggleRow(ch, _services, _onCatalogChanged, ReportError));
        }
    }
}
