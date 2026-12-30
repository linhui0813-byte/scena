using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;

namespace Scena.Windows.Views;

public sealed partial class RecentlyEnjoyedPage : Page, IStagePageActions
{
    public static string RemoveHistoryLabel =>
        LocalizedStrings.Get("history_remove", LocalizedStrings.IsChinese ? "从最近观看移除" : "Remove from Recently Watched");

    public RecentlyEnjoyedViewModel ViewModel { get; }

    public RecentlyEnjoyedPage()
    {
        ViewModel = new RecentlyEnjoyedViewModel(App.Services);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.Get("nav_recentlyWatched", zh ? "最近畅享" : "Recently Enjoyed");
        PageSubtitleText.Text = zh
            ? "在共享频道、播客和本地媒体间继续观看、收听与阅读。"
            : "Continue watching, listening, and reading across shared channels, podcasts, and local media.";
        FilterAll.Text = LocalizedStrings.Get("history_filterAll", zh ? "全部" : "All");
        FilterWatching.Text = LocalizedStrings.Get("history_filterVideo", zh ? "观看" : "Watching");
        FilterListening.Text = LocalizedStrings.Get("history_filterAudio", zh ? "聆听" : "Listening");
        FilterReading.Text = LocalizedStrings.Get("history_filterReading", zh ? "阅读" : "Reading");
        SearchBox.PlaceholderText = LocalizedStrings.Get("history_searchPlaceholder", zh ? "搜索观看记录" : "Search watch history");
        EmptyTitleText.Text = LocalizedStrings.Get("history_emptyTitle", zh ? "暂无观看记录" : "Nothing Watched Yet");
        EmptySubtitleText.Text = LocalizedStrings.Get("history_emptySubtitle", zh ? "播放本地视频、收听播客或打开已启用的频道后将显示在这里。" : "Play a local video, listen to a podcast, or open any enabled streaming channel to see items here.");
        HistoryStatusInfoBar.Title = LocalizedStrings.Get("nav_recentlyWatched", zh ? "历史通知" : "History Notice");
        UpdatePauseLabel();
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public Visibility InvertBoolToVisibility(bool value) =>
        value ? Visibility.Collapsed : Visibility.Visible;

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        ViewModel.Refresh();
        UpdatePauseLabel();
    }

    private void UpdatePauseLabel()
    {
        PauseHistoryLabel.Text = ViewModel.IsHistoryPaused
            ? (LocalizedStrings.IsChinese ? "恢复记录" : "Resume History")
            : LocalizedStrings.Get("settings_pauseHistory", "Pause Watch History");
    }

    private void FilterBar_SelectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (sender.SelectedItem?.Tag is string tag)
        {
            ViewModel.SelectedFilter = tag;
        }
    }

    private void PauseHistoryButton_Click(object sender, RoutedEventArgs e)
    {
        ViewModel.TogglePauseHistory();
        UpdatePauseLabel();
    }

    private async void ClearHistoryButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var dialog = new ContentDialog
            {
                Title = LocalizedStrings.Get("settings_clearHistoryConfirmTitle", "Clear Recently Watched?"),
                Content = LocalizedStrings.Get(
                    "settings_clearHistoryConfirmMessage",
                    "This deletes all watch history entries and cached thumbnails. Your hidden folders list is kept."),
                PrimaryButtonText = LocalizedStrings.Get("settings_clearHistoryAction", "Clear History"),
                CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
            };
            var result = await dialog.ShowAsync();
            if (result == ContentDialogResult.Primary)
            {
                ViewModel.ClearHistory();
            }
        }
        catch (Exception ex)
        {
            WindowHelper.MainWindow?.ShowNotice($"Failed to clear history: {ex.Message}");
        }
    }

    private void RemoveEntryButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is HistoryCardItem card)
        {
            ViewModel.RemoveEntry(card);
        }
    }

    private void RemoveEntryMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is HistoryCardItem card)
        {
            ViewModel.RemoveEntry(card);
        }
    }

    private void HistoryGrid_ItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is not HistoryCardItem card)
        {
            return;
        }

        if (WindowHelper.MainWindow is { } win)
        {
            bool isPodcast = string.Equals(card.SourceKind, "podcast", StringComparison.OrdinalIgnoreCase)
                || string.Equals(card.SourcePluginId, "com.scenaplayer.plugin.podcasts", StringComparison.OrdinalIgnoreCase);
            if (isPodcast)
            {
                win.OpenPodcasts(resumeTarget: card.ResumeTarget, resumePositionSeconds: card.ResumePositionSeconds);
                return;
            }

            bool isStream = string.Equals(card.SourceKind, "stream", StringComparison.OrdinalIgnoreCase)
                || (Uri.TryCreate(card.ResumeTarget, UriKind.Absolute, out var streamUri)
                    && (string.Equals(streamUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                        || string.Equals(streamUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase))
                    && string.Equals(card.SourcePluginId, "com.scenaplayer.plugin.tubewall", StringComparison.OrdinalIgnoreCase));
            if (isStream)
            {
                win.OpenCinema(card.ResumeTarget, resumePositionSeconds: card.ResumePositionSeconds);
                return;
            }

            bool isLocal = string.Equals(card.SourceKind, "localFile", StringComparison.OrdinalIgnoreCase)
                || string.Equals(card.SourcePluginId, "com.scenaplayer.plugin.library", StringComparison.OrdinalIgnoreCase)
                || (!string.IsNullOrWhiteSpace(card.ResumeTarget)
                    && !card.ResumeTarget.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
                    && !card.ResumeTarget.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
                    && Path.IsPathRooted(card.ResumeTarget));
            if (isLocal)
            {
                if (File.Exists(card.ResumeTarget))
                {
                    win.OpenCinema(card.ResumeTarget, resumePositionSeconds: card.ResumePositionSeconds);
                }
                else
                {
                    win.OpenLocalLibrary(card.ResumeTarget);
                }
                return;
            }

            var channel = App.Services.Channels.FindByPluginId(card.SourcePluginId);
            if (channel is not null && !App.Services.ChannelsState.IsChannelEnabled(channel.PluginId))
            {
                win.ShowNotice($"Channel '{channel.Name}' is disabled. Enable it in Settings → Channels & Plugins to open it.");
                return;
            }
            win.OpenChannelByPluginIdOrUrl(card.SourcePluginId, card.ResumeTarget);
        }
    }

    public void FocusSearch() => SearchBox.Focus(FocusState.Programmatic);
    public void RefreshContent()
    {
        ViewModel.Refresh();
        UpdatePauseLabel();
    }
    public bool TryNavigateBack() => false;
    public bool TryNavigateForward() => false;

    public void HandleEscape()
    {
        if (!string.IsNullOrEmpty(ViewModel.SearchQuery))
        {
            ViewModel.SearchQuery = string.Empty;
        }
    }
}
