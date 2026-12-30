using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed partial class LibraryPage : Page, IStagePageActions
{
    public static string PlayMenuLabel => LocalizedStrings.Get("library_play", LocalizedStrings.IsChinese ? "播放" : "Play");
    public static string PlayFromStartMenuLabel => LocalizedStrings.Get("library_playFromStart", LocalizedStrings.IsChinese ? "从头播放" : "Play from Start");
    public static string FixMatchMenuLabel => LocalizedStrings.Get("library_fixMatch", LocalizedStrings.IsChinese ? "修正匹配…" : "Fix Match…");
    public static string RevealMenuLabel => LocalizedStrings.IsChinese ? "在资源管理器中显示" : "Reveal in Explorer";
    public static string OpenInWallMenuLabel => LocalizedStrings.IsChinese ? "在视频墙打开" : "Open in Video Wall";
    public static string MarkWatchedMenuLabel => LocalizedStrings.Get("library_markWatched", LocalizedStrings.IsChinese ? "标记为已观看" : "Mark as Watched");
    public static string MarkUnwatchedMenuLabel => LocalizedStrings.Get("library_markUnwatched", LocalizedStrings.IsChinese ? "标记为未观看" : "Mark as Unwatched");

    public static Visibility BoolToVis(bool value) => value ? Visibility.Visible : Visibility.Collapsed;

    public LibraryViewModel ViewModel { get; }

    public LibraryPage()
    {
        ViewModel = new LibraryViewModel(App.Services);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.Get("nav_localMedia", zh ? "本地媒体" : "Local Media");
        PageSubtitleText.Text = zh
            ? "通过 Rust 核心解析文件名与 NFO 元数据，支持本地海报、剧集分组与离线 IMDb 评分。"
            : "Parsed by Rust core filename & NFO engine with sidecar posters, TV show grouping, and offline IMDb lookups.";
        SearchBox.PlaceholderText = LocalizedStrings.Get("library_searchVideos", "Search library");
        AddFolderLabel.Text = LocalizedStrings.Get("settings_addLibraryFolder", "Add Folder");
        FilterAllItem.Text = LocalizedStrings.Get("library_filterAllMedia", "All");
        FilterMoviesItem.Text = LocalizedStrings.Get("library_filterMovies", "Movies");
        FilterTvItem.Text = LocalizedStrings.Get("library_filterTVShows", "TV Shows");
        FilterAudioItem.Text = LocalizedStrings.Get("library_filterAudio", "Audio");
        BackFromShowLabel.Text = LocalizedStrings.Get("library_backToLibrary", zh ? "返回" : "Back");
        LibraryStatusInfoBar.Title = LocalizedStrings.Get("nav_localMedia", "Library Notice");
        PlayInCinemaLabel.Text = LocalizedStrings.Get("cinema_playInCinema", "Play in Cinema");
        FixMatchButton.Content = LocalizedStrings.Get("library_fixMatch", "Fix Match…");
        GenresHeaderText.Text = LocalizedStrings.Get("library_genres", "Genres");
        TagsHeaderText.Text = LocalizedStrings.Get("library_sourceTags", "Source Tags");
        CastHeaderText.Text = LocalizedStrings.Get("library_cast", "Cast");
        EmptyInspectorText.Text = LocalizedStrings.Get("library_selectItemHint", "Select an item to inspect filename tags, NFO metadata, and offline IMDb rating.");
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public Visibility InvertBoolToVisibility(bool value) =>
        value ? Visibility.Collapsed : Visibility.Visible;

    protected override async void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        await ViewModel.ReloadAsync();
        if (e.Parameter is string filePath && !string.IsNullOrWhiteSpace(filePath))
        {
            var match = ViewModel.Cards.FirstOrDefault(
                c => string.Equals(c.FilePath, filePath, StringComparison.OrdinalIgnoreCase)
                     || c.ShowEpisodes.Any(ep => string.Equals(ep.FilePath, filePath, StringComparison.OrdinalIgnoreCase)));
            if (match is not null)
            {
                ViewModel.SelectedCard = match;
            }
        }
    }

    private void FilterBar_SelectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (sender.SelectedItem?.Tag is string tag)
        {
            ViewModel.SelectedFilter = tag;
        }
    }

    private void BackFromShowButton_Click(object sender, RoutedEventArgs e) => ViewModel.ExitShowDrillIn();

    private void SeasonChipButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn)
        {
            ViewModel.ActiveSeasonFilter = btn.Tag is int s ? s : null;
        }
    }

    private async void AddFolderButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FolderPicker
            {
                SuggestedStartLocation = PickerLocationId.VideosLibrary,
            };
            picker.FileTypeFilter.Add("*");

            if (WindowHelper.MainWindow is { } win)
            {
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            }

            var folder = await picker.PickSingleFolderAsync();
            if (folder is not null && !string.IsNullOrWhiteSpace(folder.Path))
            {
                ViewModel.AddFolder(folder.Path);
            }
        }
        catch (Exception ex)
        {
            ViewModel.ShowError($"Failed to open folder picker: {ex.Message}");
        }
    }

    private void RemoveFolderButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string path)
        {
            ViewModel.RemoveFolder(path);
        }
    }

    private void LibraryCard_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.DataContext is LibraryCardEntry card)
        {
            ViewModel.SelectedCard = card;
        }
    }

    private void CardContextFlyout_Opening(object sender, object e)
    {
        if (sender is not MenuFlyout flyout)
        {
            return;
        }
        var sample = flyout.Items.OfType<MenuFlyoutItem>().FirstOrDefault()?.Tag as LibraryCardEntry;
        if (sample is null)
        {
            return;
        }
        bool isWatched = sample.IsWatched;
        bool isShow = sample.IsShowGroup;
        foreach (var item in flyout.Items.OfType<MenuFlyoutItem>())
        {
            string text = item.Text;
            if (text == MarkWatchedMenuLabel)
            {
                item.Visibility = isWatched ? Visibility.Collapsed : Visibility.Visible;
            }
            else if (text == MarkUnwatchedMenuLabel)
            {
                item.Visibility = isWatched ? Visibility.Visible : Visibility.Collapsed;
            }
            else if (text == RevealMenuLabel || text == OpenInWallMenuLabel)
            {
                item.Visibility = isShow ? Visibility.Collapsed : Visibility.Visible;
            }
        }
    }

    private void MenuPlay_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card)
        {
            ActivateCard(card, fromStart: false);
        }
    }

    private void MenuPlayFromStart_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card)
        {
            ActivateCard(card, fromStart: true);
        }
    }

    private async void MenuFixMatch_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card)
        {
            ViewModel.SelectedCard = card;
            await ShowFixMatchDialogAsync();
        }
    }

    private void MenuReveal_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card && card.FilePath is { } path)
        {
            try
            {
                if (File.Exists(path))
                {
                    Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = true });
                }
            }
            catch (Exception ex)
            {
                ViewModel.ShowError(ex.Message);
            }
        }
    }

    private void MenuOpenInWall_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card && card.PrimaryItem is { } media)
        {
            if (ViewModel.SendToVideoWall(media))
            {
                WindowHelper.MainWindow?.OpenVideoWall();
            }
        }
    }

    private void MenuMarkWatched_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card)
        {
            ViewModel.MarkCompleted(card, completed: true);
        }
    }

    private void MenuMarkUnwatched_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is LibraryCardEntry card)
        {
            ViewModel.MarkCompleted(card, completed: false);
        }
    }

    private void ToggleWatchedButton_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel.SelectedCard is { } card)
        {
            ViewModel.MarkCompleted(card, completed: !ViewModel.SelectedIsWatched);
        }
    }

    private void PlayInCinemaButton_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel.SelectedCard is { } card)
        {
            ActivateCard(card, fromStart: false);
        }
    }

    private async void FixMatchButton_Click(object sender, RoutedEventArgs e) => await ShowFixMatchDialogAsync();

    private async Task ShowFixMatchDialogAsync()
    {
        if (ViewModel.SelectedItem is not { } item) return;
        var existing = ViewModel.GetCurrentPin();
        var imdbBox = new TextBox
        {
            Header = LocalizedStrings.Get("library_fixMatchIMDbID", "IMDb ID (e.g. tt1375666)"),
            Text = existing?.ImdbId ?? item.ImdbId ?? string.Empty,
        };
        var tmdbBox = new TextBox
        {
            Header = "TMDb ID",
            Text = (existing?.TmdbId ?? item.TmdbId)?.ToString() ?? string.Empty,
        };
        var doubanBox = new TextBox
        {
            Header = LocalizedStrings.Get("library_fixMatchDoubanScore", "Douban Score (0–10)"),
            Text = existing?.DoubanScore?.ToString("0.0") ?? string.Empty,
        };
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(imdbBox);
        panel.Children.Add(tmdbBox);
        panel.Children.Add(doubanBox);

        var dialog = new ContentDialog
        {
            Title = LocalizedStrings.Get("library_fixMatch", "Fix Match…"),
            Content = panel,
            PrimaryButtonText = LocalizedStrings.Get("panel_ok", "Save"),
            SecondaryButtonText = LocalizedStrings.Get("library_fixMatchClear", "Clear Match"),
            CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = XamlRoot,
        };

        var result = await dialog.ShowAsync();
        if (result == ContentDialogResult.Secondary)
        {
            if (!ViewModel.ClearFixMatchPin(out string? err) && err is not null) ViewModel.ShowError(err);
            return;
        }
        if (result == ContentDialogResult.Primary)
        {
            long? tmdb = long.TryParse(tmdbBox.Text.Trim(), out long tv) ? tv : null;
            double? douban = double.TryParse(doubanBox.Text.Trim(), out double dv) ? dv : null;
            if (!ViewModel.SaveFixMatchPin(imdbBox.Text, tmdb, douban, out string? err) && err is not null)
                ViewModel.ShowError(err);
        }
    }

    private void MediaGrid_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (ViewModel.SelectedCard is not { } card)
        {
            return;
        }
        if (card.IsShowGroup)
        {
            ViewModel.OpenShowDrillIn(card);
            return;
        }
        ActivateCard(card, fromStart: false);
    }

    private void ActivateCard(LibraryCardEntry card, bool fromStart)
    {
        if (card.IsShowGroup && !fromStart && card.ShowEpisodes.Count > 0)
        {
            ViewModel.OpenShowDrillIn(card);
            return;
        }
        if (card.PrimaryItem is not { } item || WindowHelper.MainWindow is not { } win)
        {
            return;
        }
        var playlist = ViewModel.Items.Select(i => i.FilePath).ToList();
        double? resumePos = fromStart ? 0 : ViewModel.GetResumePosition(item.FilePath);
        win.OpenCinema(item.FilePath, playlist, resumePositionSeconds: resumePos);
    }

    public void FocusSearch() => SearchBox.Focus(FocusState.Programmatic);
    public void RefreshContent() => ViewModel.Reload();
    public bool TryNavigateBack()
    {
        if (ViewModel.IsDrilledIntoShow)
        {
            ViewModel.ExitShowDrillIn();
            return true;
        }
        return false;
    }
    public bool TryNavigateForward() => false;

    public void HandleEscape()
    {
        if (ViewModel.IsDrilledIntoShow)
        {
            ViewModel.ExitShowDrillIn();
            return;
        }
        if (!string.IsNullOrEmpty(ViewModel.SearchQuery))
        {
            ViewModel.SearchQuery = string.Empty;
        }
    }
}
