using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class MainViewModel : ObservableObject
{
    private readonly AppServices _services;
    private bool _canGoBack;
    private string _activeTitle = LocalizedStrings.Get("nav_recentlyWatched", "Recently Enjoyed");
    private string _activeSubtitle = LocalizedStrings.Get("window_winMainwindowUnifiedHistory", "Unified History");
    private string _imdbPillText = string.Empty;
    private string _imdbPillTooltip = string.Empty;
    private bool _isImdbPillVisible;
    private string _doubanPillText = string.Empty;
    private string _doubanPillTooltip = string.Empty;
    private bool _isDoubanPillVisible;
    private bool _isDoubanEnabled;
    private ContextualRatingState? _contextualRatings;
    private bool _isSecretRevealed;
    private string _bannerMessage = string.Empty;
    private bool _isBannerOpen;

    public MainViewModel(AppServices services)
    {
        _services = services;
        _isDoubanEnabled = services.Preferences.Current.ShowDoubanInToolbar;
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

    public bool IsImdbPillVisible
    {
        get => _isImdbPillVisible;
        private set => SetProperty(ref _isImdbPillVisible, value);
    }

    public string DoubanPillText
    {
        get => _doubanPillText;
        private set => SetProperty(ref _doubanPillText, value);
    }

    public string DoubanPillTooltip
    {
        get => _doubanPillTooltip;
        private set => SetProperty(ref _doubanPillTooltip, value);
    }

    public bool IsDoubanPillVisible
    {
        get => _isDoubanPillVisible;
        private set => SetProperty(ref _isDoubanPillVisible, value);
    }

    public ContextualRatingState? ContextualRatings => _contextualRatings;

    public bool IsDoubanEnabled
    {
        get => _isDoubanEnabled;
        set
        {
            if (SetProperty(ref _isDoubanEnabled, value))
            {
                RefreshRatingsPills();
            }
        }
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

    public void SetContextualRatings(ContextualRatingState? state)
    {
        _contextualRatings = state;
        RefreshRatingsPills();
    }

    public void RefreshRatingsPills()
    {
        _isDoubanEnabled = _services.Preferences.Current.ShowDoubanInToolbar;
        OnPropertyChanged(nameof(IsDoubanEnabled));

        if (_contextualRatings is { } ctx)
        {
            IsImdbPillVisible = ctx.HasImdb;
            ImdbPillText = ctx.ImdbPillLabel;
            ImdbPillTooltip = ctx.ImdbTooltip;

            bool showDouban = _isDoubanEnabled && !string.IsNullOrWhiteSpace(ctx.Title);
            IsDoubanPillVisible = showDouban;
            DoubanPillText = ctx.DoubanPillLabel;
            DoubanPillTooltip = ctx.DoubanTooltip;
        }
        else
        {
            // Never display static global "IMDb · 1.4M" or "Douban" buttons on unrelated pages.
            IsImdbPillVisible = false;
            ImdbPillText = string.Empty;
            ImdbPillTooltip = string.Empty;
            IsDoubanPillVisible = false;
            DoubanPillText = string.Empty;
            DoubanPillTooltip = string.Empty;
        }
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
