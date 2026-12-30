using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;

namespace Scena.Windows.Views;

public sealed partial class RecentlyEnjoyedPage : Page, IStagePageActions
{
    public static string RemoveHistoryLabel =>
        LocalizedStrings.Get("history_remove", LocalizedStrings.IsChinese ? "从最近观看移除" : "Remove from Recently Watched");

    public static string ResumeMenuLabel =>
        LocalizedStrings.Get("history_resume", LocalizedStrings.IsChinese ? "继续播放" : "Resume");

    public static string RevealMenuLabel =>
        LocalizedStrings.IsChinese ? "在资源管理器中显示" : "Reveal in Explorer";

    public static string HideFolderMenuLabel =>
        LocalizedStrings.Get("history_hideFolder", LocalizedStrings.IsChinese ? "在最近观看中隐藏文件夹" : "Hide Folder");

    public static Visibility BoolToVis(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public RecentlyEnjoyedViewModel ViewModel { get; }

    public RecentlyEnjoyedPage()
    {
        ViewModel = new RecentlyEnjoyedViewModel(App.Services);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.Get("nav_recentlyWatched", zh ? "最近畅享" : "Recently Enjoyed");
        PageSubtitleText.Text = LocalizedStrings.Get(
            "library_crossChannelSubtitle",
            zh
                ? "在共享频道、播客和本地媒体间继续观看、收听与阅读。"
                : "Continue watching, listening, and reading across shared channels, podcasts, and local media.");
        SearchBox.PlaceholderText = LocalizedStrings.Get("history_searchPlaceholder", zh ? "搜索观看记录" : "Search watch history");
        EmptyTitleText.Text = LocalizedStrings.Get("history_emptyTitle", zh ? "暂无观看记录" : "Nothing Watched Yet");
        EmptySubtitleText.Text = LocalizedStrings.Get(
            "library_emptyHistoryHint",
            zh
                ? "播放本地视频、收听播客或打开已启用的频道后将显示在这里。"
                : "Play a local video, listen to a podcast, or open any enabled streaming channel to see items here.");
        HistoryStatusInfoBar.Title = LocalizedStrings.Get("nav_recentlyWatched", zh ? "历史通知" : "History Notice");
        ToolTipService.SetToolTip(ClearHistoryButton, LocalizedStrings.Get("settings_clearHistory", zh ? "清除最近观看…" : "Clear watch history"));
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
        DispatcherQueue.TryEnqueue(() => UpdateCardSizes(HistoryGrid.ActualWidth));
    }

    private void UpdatePauseLabel()
    {
        bool paused = ViewModel.IsHistoryPaused;
        PauseHistoryIcon.Glyph = paused ? "\uE768" : "\uE769";
        PauseHistoryLabel.Text = paused
            ? (LocalizedStrings.IsChinese ? "恢复记录" : "Resume History")
            : LocalizedStrings.Get("settings_pauseHistory", "Pause Watch History");
        ToolTipService.SetToolTip(PauseHistoryButton, PauseHistoryLabel.Text);
    }

    private void HistoryGrid_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateCardSizes(e.NewSize.Width);

    private void UpdateCardSizes(double availableWidth)
    {
        if (availableWidth <= 0 || HistoryGrid.ItemsPanelRoot is not ItemsWrapGrid wrap)
        {
            return;
        }
        double gap = 12.0;
        double minCardWidth = availableWidth < 680 ? 210 : (availableWidth >= 1400 ? 260 : 238);
        int cols = Math.Max(1, (int)Math.Floor((availableWidth + gap) / (minCardWidth + gap)));
        if (availableWidth >= 1400 && cols < 4)
        {
            cols = 4;
        }
        double cardWidth = Math.Max(180, Math.Floor(((availableWidth - (cols * gap)) / cols)));
        double cardHeight = Math.Max(192, Math.Round((cardWidth * 0.62) + 58));
        wrap.ItemWidth = cardWidth;
        wrap.ItemHeight = cardHeight;
        wrap.MaximumRowsOrColumns = cols;
    }

    private void HistoryCard_PointerEntered(object sender, PointerRoutedEventArgs e) =>
        SetHoverRemoveOpacity(sender as FrameworkElement, 1.0);

    private void HistoryCard_PointerExited(object sender, PointerRoutedEventArgs e) =>
        SetHoverRemoveOpacity(sender as FrameworkElement, 0.0);

    private void HistoryCard_GotFocus(object sender, RoutedEventArgs e) =>
        SetHoverRemoveOpacity(sender as FrameworkElement, 1.0);

    private void HistoryCard_LostFocus(object sender, RoutedEventArgs e) =>
        SetHoverRemoveOpacity(sender as FrameworkElement, 0.0);

    private static void SetHoverRemoveOpacity(FrameworkElement? root, double opacity)
    {
        if (root?.FindName("HoverRemoveButton") is Button btn)
        {
            btn.Opacity = opacity;
        }
    }

    private void HistoryContextFlyout_Opening(object sender, object e)
    {
        // Reserved for future dynamic menu states; item visibility binds directly via x:Bind.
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

    private void ResumeEntryMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is HistoryCardItem card)
        {
            OpenHistoryCard(card);
        }
    }

    private void RevealEntryMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is HistoryCardItem card && !string.IsNullOrWhiteSpace(card.ResumeTarget))
        {
            try
            {
                if (File.Exists(card.ResumeTarget))
                {
                    Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{card.ResumeTarget}\"") { UseShellExecute = true });
                }
                else
                {
                    string? dir = Path.GetDirectoryName(card.ResumeTarget);
                    if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
                    {
                        Process.Start(new ProcessStartInfo("explorer.exe", $"\"{dir}\"") { UseShellExecute = true });
                    }
                }
            }
            catch (Exception ex)
            {
                WindowHelper.MainWindow?.ShowNotice(ex.Message);
            }
        }
    }

    private void HideFolderMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is HistoryCardItem card)
        {
            ViewModel.HideFolderForEntry(card);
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
        if (e.ClickedItem is HistoryCardItem card)
        {
            OpenHistoryCard(card);
        }
    }

    private static void OpenHistoryCard(HistoryCardItem card)
    {
        if (WindowHelper.MainWindow is not { } win)
        {
            return;
        }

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
            win.ShowNotice(LocalizedStrings.IsChinese
                ? $"频道“{channel.Name}”已禁用，请在“设置 → 频道”中启用。"
                : $"Channel '{channel.Name}' is disabled. Enable it in Settings → Channels to open it.");
            return;
        }
        win.OpenChannelByPluginIdOrUrl(card.SourcePluginId, card.ResumeTarget);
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
