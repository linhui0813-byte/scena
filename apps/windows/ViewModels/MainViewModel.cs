using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class MainViewModel : ObservableObject
{
    private readonly AppServices _services;
    private bool _canGoBack;
    private string _activeTitle = LocalizedStrings.Get("nav_recentlyWatched", "Recently Enjoyed");
    private string _activeSubtitle = LocalizedStrings.IsChinese ? "统一观看记录" : "Unified History";
    private string _imdbPillText = "IMDb";
    private string _imdbPillTooltip = LocalizedStrings.Get("inspector_ratingsDownloadHint", "IMDb local ratings index status");
    private bool _isDoubanEnabled;
    private bool _isSecretRevealed;
    private string _bannerMessage = string.Empty;
    private bool _isBannerOpen;

    public MainViewModel(AppServices services)
    {
        _services = services;
        _isDoubanEnabled = services.Preferences.Current.DoubanEnabled;
        RefreshRatingsPills();
        CheckStartupDiagnostics();
    }

    public bool CanGoBack
    {
        get => _canGoBack;
        set => SetProperty(ref _canGoBack, value);
    }

    public string ActiveTitle
    {
        get => _activeTitle;
        set => SetProperty(ref _activeTitle, value);
    }

    public string ActiveSubtitle
    {
        get => _activeSubtitle;
        set => SetProperty(ref _activeSubtitle, value);
    }

    public string ImdbPillText
    {
        get => _imdbPillText;
        private set => SetProperty(ref _imdbPillText, value);
    }

    public string ImdbPillTooltip
    {
        get => _imdbPillTooltip;
        private set => SetProperty(ref _imdbPillTooltip, value);
    }

    public bool IsDoubanEnabled
    {
        get => _isDoubanEnabled;
        set => SetProperty(ref _isDoubanEnabled, value);
    }

    public bool IsSecretRevealed
    {
        get => _isSecretRevealed;
        set => SetProperty(ref _isSecretRevealed, value);
    }

    public bool IsBuiltInPluginEnabled(string pluginId) =>
        !_services.Preferences.Current.DisabledBuiltInPlugins.Contains(pluginId, StringComparer.OrdinalIgnoreCase);

    public string BannerMessage
    {
        get => _bannerMessage;
        set => SetProperty(ref _bannerMessage, value);
    }

    public bool IsBannerOpen
    {
        get => _isBannerOpen;
        set => SetProperty(ref _isBannerOpen, value);
    }

    public void RefreshRatingsPills()
    {
        var status = _services.Ratings.GetIMDbStatus();
        if (status.Exists && status.RowCount > 0)
        {
            ImdbPillText = $"IMDb · {FormatCompactCount(status.RowCount)}";
            ImdbPillTooltip = LocalizedStrings.Format("settings_ratingsImdbStatusReadyFormat", "Local IMDb SQLite index loaded ({0} titles).", status.RowCount.ToString("N0"));
        }
        else
        {
            ImdbPillText = "IMDb";
            ImdbPillTooltip = LocalizedStrings.Get("settings_ratingsImdbStatusMissing", "Local IMDb SQLite ratings index is not installed yet.");
        }
        IsDoubanEnabled = _services.Preferences.Current.DoubanEnabled;
    }

    public void CheckStartupDiagnostics()
    {
        if (!_services.Kernel.IsAvailable)
        {
            BannerMessage = _services.Kernel.UnavailableReason
                ?? "Native Rust core DLL is not loaded. Channel validation and persistence are limited.";
            IsBannerOpen = true;
            return;
        }

        if (_services.Channels.LoadErrors.Count > 0)
        {
            BannerMessage = $"{_services.Channels.LoadErrors.Count} channel manifest issue(s): {_services.Channels.LoadErrors[0]}";
            IsBannerOpen = true;
        }
    }

    public IReadOnlyList<ChannelInfo> GetPinnedChannels()
    {
        if (!_services.ChannelsState.MasterEnabled)
        {
            return [];
        }
        var pinned = _services.ChannelsState.State.PinnedIds;
        if (pinned.Count == 0)
        {
            return [];
        }
        var result = new List<ChannelInfo>();
        foreach (string id in pinned)
        {
            var ch = _services.Channels.FindByPluginId(id);
            if (ch is not null && _services.ChannelsState.IsChannelVisible(ch.PluginId, IsSecretRevealed))
            {
                result.Add(ch);
            }
        }
        return result;
    }

    public IReadOnlyList<ChannelInfo> GetSecretChannels()
    {
        if (!_services.ChannelsState.MasterEnabled || !IsSecretRevealed)
        {
            return [];
        }
        return _services.ChannelsState.OrderChannels(
            _services.Channels.Channels.Where(c =>
                _services.ChannelsState.IsChannelSecret(c.PluginId)
                && _services.ChannelsState.IsChannelEnabled(c.PluginId)));
    }

    public IReadOnlyList<ChannelInfo> GetEnabledChannels(ChannelSection section)
    {
        if (!_services.ChannelsState.MasterEnabled)
        {
            return [];
        }
        var pinnedSet = new HashSet<string>(_services.ChannelsState.State.PinnedIds, StringComparer.OrdinalIgnoreCase);
        return _services.ChannelsState.OrderChannels(
            _services.Channels.Channels.Where(c =>
                c.Section == section
                && !pinnedSet.Contains(c.PluginId)
                && !_services.ChannelsState.IsChannelSecret(c.PluginId)
                && _services.ChannelsState.IsChannelEnabled(c.PluginId)));
    }

    private static string FormatCompactCount(long count)
    {
        if (count >= 1_000_000) return $"{count / 1_000_000.0:0.0}M";
        if (count >= 1_000) return $"{count / 1_000.0:0}K";
        return count.ToString();
    }
}
