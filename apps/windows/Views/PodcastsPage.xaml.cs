using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Models;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed record PodcastNavArgs(string? XmlPath, string? ResumeTarget = null, double? ResumePositionSeconds = null);

public sealed partial class PodcastsPage : Page, IStagePageActions
{
    private bool _isActive;
    private bool _suppressSeek;
    private bool _suppressSpeedChange;

    public PodcastsViewModel ViewModel { get; }

    public PodcastsPage()
    {
        ViewModel = new PodcastsViewModel(App.Services);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        string pageTitle = LocalizedStrings.Get("nav_podcasts", zh ? "播客" : "Podcasts");
        PageTitleText.Text = pageTitle;
        StatusInfoBar.Title = pageTitle;
        PageSubtitleText.Text = zh
            ? "通过 Rust 核心本地解析 RSS/Atom 与 OPML，并使用 libmpv 播放音频。"
            : "RSS/Atom & OPML parsed locally via Rust core with libmpv audio playback.";
        FeedUrlBox.PlaceholderText = zh ? "https:// 订阅源 URL 或 .xml" : "https:// feed URL or .xml";
        SubscribeLabel.Text = LocalizedStrings.Get("podcasts_addFeed", zh ? "添加订阅" : "Subscribe");
        ImportLabel.Text = LocalizedStrings.Get("podcasts_importShort", zh ? "导入…" : "Import");
        ExportLabel.Text = LocalizedStrings.Get("podcasts_exportShort", zh ? "导出…" : "Export");
        ShowsHeaderText.Text = LocalizedStrings.Get("podcasts_showsTitle", zh ? "节目" : "Shows");
        EmptyShowsText.Text = zh
            ? "订阅 HTTPS 源、导入 OPML 文件或打开本地 RSS XML 文件。"
            : "Subscribe to an HTTPS feed, import an OPML file, or open a local RSS XML fixture.";
        SelectShowHintText.Text = zh
            ? "请选择或添加播客节目以浏览剧集。"
            : "Select or add a podcast show to browse episodes.";
        ToolTipService.SetToolTip(ImportOpmlButton, LocalizedStrings.Get("podcasts_importOPML", "Import OPML…"));
        ToolTipService.SetToolTip(ExportOpmlButton, LocalizedStrings.Get("podcasts_exportOPML", "Export OPML…"));
        ToolTipService.SetToolTip(SearchPodcastsButton, LocalizedStrings.Get("podcasts_searchTitle", "Search Podcasts"));
        ToolTipService.SetToolTip(RefreshButton, LocalizedStrings.Get("tray_refreshFeedsShortcut", "Refresh feeds (F5)"));
        PodcastOverflowImportItem.Text = LocalizedStrings.Get("podcasts_importOPML", "Import OPML…");
        PodcastOverflowExportItem.Text = LocalizedStrings.Get("podcasts_exportOPML", "Export OPML…");
        PodcastOverflowSearchItem.Text = LocalizedStrings.Get("podcasts_searchTitle", "Search Podcasts");
        PodcastOverflowRefreshItem.Text = LocalizedStrings.Get("tray_refreshFeedsShortcut", "Refresh feeds (F5)");
        PodcastBack15Text.Text = LocalizedStrings.Get("cinema_back15Short", "-15s");
        PodcastFwd30Text.Text = LocalizedStrings.Get("cinema_forward30Short", "+30s");
        PodcastSeekSlider.AddHandler(PointerPressedEvent, new PointerEventHandler(PodcastSeekSlider_PointerPressed), handledEventsToo: true);
        PodcastSeekSlider.AddHandler(PointerReleasedEvent, new PointerEventHandler(PodcastSeekSlider_PointerReleased), handledEventsToo: true);
        PodcastSeekSlider.PointerCaptureLost += PodcastSeekSlider_PointerCaptureLost;
        SyncSpeedSelector(ViewModel.Speed);
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public Visibility InvertBoolToVisibility(bool value) =>
        value ? Visibility.Collapsed : Visibility.Visible;

    public bool InvertBool(bool value) => !value;

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        _isActive = true;

        var player = App.Services.PodcastPlayer;
        player.StateChanged += Player_StateChanged;
        player.FileLoaded += Player_FileLoaded;
        player.EndOfFileReached += Player_EndOfFileReached;
        player.PlaybackError += Player_PlaybackError;
        if (e.NavigationMode == NavigationMode.Back && player.State.IsLoaded)
        {
            _suppressSeek = true;
            ViewModel.ApplyPlayerState(player.State);
            _suppressSeek = false;
        }
        SyncSpeedSelector(ViewModel.Speed);

        if (e.NavigationMode != NavigationMode.Back && e.Parameter is PodcastNavArgs navArgs)
        {
            if (!string.IsNullOrWhiteSpace(navArgs.XmlPath)
                && File.Exists(navArgs.XmlPath)
                && App.Services.Podcasts.TryConsumeLaunchFeedPath(navArgs.XmlPath))
            {
                ViewModel.SubscribeLocalFile(navArgs.XmlPath);
            }
            else
            {
                ViewModel.ReloadShows();
            }
            if (!string.IsNullOrWhiteSpace(navArgs.ResumeTarget))
            {
                ViewModel.PlayEpisodeByResumeTarget(navArgs.ResumeTarget, navArgs.ResumePositionSeconds);
            }
        }
        else if (e.NavigationMode != NavigationMode.Back
                 && e.Parameter is string xmlPath
                 && !string.IsNullOrWhiteSpace(xmlPath)
                 && File.Exists(xmlPath)
                 && App.Services.Podcasts.TryConsumeLaunchFeedPath(xmlPath))
        {
            ViewModel.SubscribeLocalFile(xmlPath);
        }
        else
        {
            ViewModel.ReloadShows();
        }
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        _isActive = false;
        var player = App.Services.PodcastPlayer;
        player.StateChanged -= Player_StateChanged;
        player.FileLoaded -= Player_FileLoaded;
        player.EndOfFileReached -= Player_EndOfFileReached;
        player.PlaybackError -= Player_PlaybackError;
    }

    private void Player_FileLoaded(object? sender, string source)
    {
        if (!_isActive)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_isActive)
            {
                ViewModel.OnFileLoaded(source);
            }
        });
    }

    private void Player_EndOfFileReached(object? sender, string source)
    {
        if (!_isActive)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_isActive)
            {
                ViewModel.OnEndOfFile(source);
            }
        });
    }

    private void Player_StateChanged(object? sender, MpvStateSnapshot snapshot)
    {
        if (!_isActive)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_isActive)
            {
                return;
            }
            _suppressSeek = true;
            ViewModel.ApplyPlayerState(snapshot);
            SyncSpeedSelector(ViewModel.Speed);
            _suppressSeek = false;
        });
    }

    private void Player_PlaybackError(object? sender, string message)
    {
        if (!_isActive)
        {
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            ViewModel.StatusMessage = message;
            ViewModel.IsStatusOpen = true;
        });
    }

    private async void SubscribeButton_Click(object sender, RoutedEventArgs e) =>
        await ViewModel.SubscribeAsync();

    private async void FeedUrlBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            await ViewModel.SubscribeAsync();
        }
    }

    private async void LoadFeedFileButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".xml");
            picker.FileTypeFilter.Add(".rss");
            picker.FileTypeFilter.Add(".atom");
            if (WindowHelper.MainWindow is { } win)
            {
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            }
            var file = await picker.PickSingleFileAsync();
            if (file is not null)
            {
                ViewModel.SubscribeLocalFile(file.Path);
            }
        }
        catch (Exception ex)
        {
            ViewModel.StatusMessage = $"Failed to open feed XML: {ex.Message}";
            ViewModel.IsStatusOpen = true;
        }
    }

    private async void ImportOpmlButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".opml");
            picker.FileTypeFilter.Add(".xml");
            if (WindowHelper.MainWindow is { } win)
            {
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            }
            var file = await picker.PickSingleFileAsync();
            if (file is not null)
            {
                byte[] bytes = await File.ReadAllBytesAsync(file.Path);
                ViewModel.ImportOpmlBytes(bytes);
            }
        }
        catch (Exception ex)
        {
            ViewModel.StatusMessage = $"OPML import failed: {ex.Message}";
            ViewModel.IsStatusOpen = true;
        }
    }

    private async void ExportOpmlButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileSavePicker
            {
                SuggestedFileName = "scena-podcasts",
            };
            picker.FileTypeChoices.Add("OPML Subscriptions", [".opml"]);
            if (WindowHelper.MainWindow is { } win)
            {
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            }
            var file = await picker.PickSaveFileAsync();
            if (file is not null)
            {
                await File.WriteAllTextAsync(file.Path, ViewModel.ExportOpmlXml());
                ViewModel.StatusMessage = $"Exported OPML to {file.Path}";
                ViewModel.IsStatusOpen = true;
            }
        }
        catch (Exception ex)
        {
            ViewModel.StatusMessage = $"OPML export failed: {ex.Message}";
            ViewModel.IsStatusOpen = true;
        }
    }

    private async void RefreshButton_Click(object sender, RoutedEventArgs e) =>
        await ViewModel.RefreshAllAsync();

    private async void DownloadEpisodeButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is PodcastEpisode ep)
        {
            await ViewModel.DownloadEpisodeAsync(ep);
        }
    }

    private async void SearchPodcastsButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var queryBox = new TextBox { PlaceholderText = LocalizedStrings.Get("podcasts_searchPlaceholder", "Search podcasts…") };
            var queryDialog = new ContentDialog
            {
                Title = LocalizedStrings.Get("podcasts_searchTitle", "Search Podcasts"),
                Content = queryBox,
                PrimaryButtonText = LocalizedStrings.Get("panel_ok", "Search"),
                CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
                DefaultButton = ContentDialogButton.Primary,
                XamlRoot = XamlRoot,
            };
            if (await queryDialog.ShowAsync() != ContentDialogResult.Primary || string.IsNullOrWhiteSpace(queryBox.Text))
                return;

            var results = await ViewModel.SearchItunesAsync(queryBox.Text);
            if (results.Count == 0)
            {
                ViewModel.StatusMessage = "No matching podcasts found.";
                ViewModel.IsStatusOpen = true;
                return;
            }
            var list = new ListView { SelectionMode = ListViewSelectionMode.Single, Height = 280 };
            foreach (var r in results)
            {
                list.Items.Add(new ListViewItem { Content = $"{r.Title} — {r.Author}", Tag = r.FeedUrl });
            }
            list.SelectedIndex = 0;
            var pickDialog = new ContentDialog
            {
                Title = LocalizedStrings.Get("podcasts_searchResults", "Select Podcast to Subscribe"),
                Content = list,
                PrimaryButtonText = LocalizedStrings.Get("podcasts_addFeed", "Subscribe"),
                CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
                DefaultButton = ContentDialogButton.Primary,
                XamlRoot = XamlRoot,
            };
            if (await pickDialog.ShowAsync() == ContentDialogResult.Primary
                && list.SelectedItem is ListViewItem sel
                && sel.Tag is string feedUrl)
            {
                await ViewModel.SubscribeAsync(feedUrl);
            }
        }
        catch (Exception ex)
        {
            ViewModel.StatusMessage = $"Podcast search failed: {ex.Message}";
            ViewModel.IsStatusOpen = true;
        }
    }

    private void UnsubscribeButton_Click(object sender, RoutedEventArgs e) =>
        ViewModel.UnsubscribeSelected();

    private void EpisodesListView_ItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is PodcastEpisode episode)
        {
            ViewModel.PlayEpisode(episode);
        }
    }

    private void PlayEpisodeButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is PodcastEpisode episode)
        {
            ViewModel.PlayEpisode(episode);
        }
    }

    private void SkipBackButton_Click(object sender, RoutedEventArgs e) => ViewModel.SeekRelative(-15);
    private void SkipForwardButton_Click(object sender, RoutedEventArgs e) => ViewModel.SeekRelative(30);
    private void TogglePlayPauseButton_Click(object sender, RoutedEventArgs e) => ViewModel.TogglePlayPause();

    private void SyncSpeedSelector(double speed)
    {
        _suppressSpeedChange = true;
        int matchIdx = 1; // 1.0× default
        double bestDelta = double.MaxValue;
        for (int i = 0; i < PodcastSpeedComboBox.Items.Count; i++)
        {
            if (PodcastSpeedComboBox.Items[i] is ComboBoxItem item
                && double.TryParse(item.Tag as string, NumberStyles.Float, CultureInfo.InvariantCulture, out double val))
            {
                double delta = Math.Abs(val - speed);
                if (delta < bestDelta)
                {
                    bestDelta = delta;
                    matchIdx = i;
                }
            }
        }
        if (PodcastSpeedComboBox.SelectedIndex != matchIdx)
        {
            PodcastSpeedComboBox.SelectedIndex = matchIdx;
        }
        _suppressSpeedChange = false;
    }

    private void PodcastSeekSlider_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        ViewModel.IsScrubbing = true;
    }

    private void PodcastSeekSlider_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (ViewModel.IsScrubbing)
        {
            ViewModel.IsScrubbing = false;
            if (ViewModel.HasActiveEpisode)
            {
                ViewModel.SeekTo(PodcastSeekSlider.Value);
            }
        }
    }

    private void PodcastSeekSlider_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        if (ViewModel.IsScrubbing)
        {
            ViewModel.IsScrubbing = false;
            if (ViewModel.HasActiveEpisode)
            {
                ViewModel.SeekTo(PodcastSeekSlider.Value);
            }
        }
    }

    private void PodcastSeekSlider_ValueChanged(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (_suppressSeek || !ViewModel.HasActiveEpisode)
        {
            return;
        }
        if (ViewModel.IsScrubbing)
        {
            ViewModel.PositionSeconds = e.NewValue;
            return;
        }
        if (Math.Abs(e.NewValue - e.OldValue) >= 0.05)
        {
            ViewModel.SeekTo(e.NewValue);
        }
    }

    private void PodcastSpeedComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ViewModel is null || _suppressSpeedChange)
        {
            return;
        }
        if (PodcastSpeedComboBox.SelectedItem is ComboBoxItem item
            && double.TryParse(item.Tag as string, NumberStyles.Float, CultureInfo.InvariantCulture, out double val))
        {
            ViewModel.Speed = val;
        }
    }

    public void FocusSearch() => FeedUrlBox.Focus(FocusState.Programmatic);
    public void RefreshContent() => _ = ViewModel.RefreshAllAsync();
    public bool TryNavigateBack() => false;
    public bool TryNavigateForward() => false;
    public void HandleEscape()
    {
        if (ViewModel.IsStatusOpen)
        {
            ViewModel.IsStatusOpen = false;
        }
    }
}
