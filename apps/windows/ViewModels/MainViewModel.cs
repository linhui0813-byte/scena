using CommunityToolkit.Mvvm.ComponentModel;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.ViewModels;

public sealed class MainViewModel : ObservableObject
{
    private readonly AppServices _services;
    private bool _canGoBack;
    private string _activeTitle = "Recently Enjoyed";
    private string _activeSubtitle = "Unified History";
    private string _imdbPillText = "IMDb";
    private string _imdbPillTooltip = "IMDb local ratings index status";
    private bool _isDoubanEnabled;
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
            ImdbPillTooltip = $"Local IMDb SQLite index loaded ({status.RowCount:N0} titles).";
        }
        else
        {
            ImdbPillText = "IMDb";
            ImdbPillTooltip = "Local IMDb SQLite ratings index is not installed yet.";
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

    public IReadOnlyList<ChannelInfo> GetEnabledChannels(ChannelSection section) =>
        _services.Channels.Channels
            .Where(c => c.Section == section && _services.Preferences.IsChannelEnabled(c.PluginId))
            .OrderByDescending(c => c.IsBuiltIn)
            .ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();

    private static string FormatCompactCount(long count)
    {
        if (count >= 1_000_000) return $"{count / 1_000_000.0:0.0}M";
        if (count >= 1_000) return $"{count / 1_000.0:0}K";
        return count.ToString();
    }
}
