using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed partial class LibraryPage : Page, IStagePageActions
{
    public LibraryViewModel ViewModel { get; }

    public LibraryPage()
    {
        ViewModel = new LibraryViewModel(App.Services);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.Get("nav_localMedia", zh ? "本地媒体" : "Local Media");
        PageSubtitleText.Text = zh
            ? "通过 Rust 核心解析文件名与 NFO 元数据，支持本地海报与离线 IMDb 评分。"
            : "Parsed by Rust core filename & NFO engine with sidecar posters and offline IMDb lookups.";
        SearchBox.PlaceholderText = LocalizedStrings.Get("library_searchVideos", "Search library");
        AddFolderLabel.Text = LocalizedStrings.Get("settings_addLibraryFolder", "Add Folder");
        FilterAllItem.Text = LocalizedStrings.Get("library_filterAllMedia", "All");
        FilterMoviesItem.Text = LocalizedStrings.Get("library_filterMovies", "Movies");
        FilterTvItem.Text = LocalizedStrings.Get("library_filterTVShows", "TV Shows");
        FilterAudioItem.Text = LocalizedStrings.Get("library_filterAudio", "Audio");
        LibraryStatusInfoBar.Title = LocalizedStrings.Get("nav_localMedia", "Library Notice");
        DetailsHeaderText.Text = LocalizedStrings.Get("library_details", "Details");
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
            var match = ViewModel.Items.FirstOrDefault(
                i => string.Equals(i.FilePath, filePath, StringComparison.OrdinalIgnoreCase));
            if (match is not null)
            {
                ViewModel.SelectedItem = match;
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

    private void PlayInCinemaButton_Click(object sender, RoutedEventArgs e) => LaunchSelectedInCinema();

    private async void FixMatchButton_Click(object sender, RoutedEventArgs e)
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

    private void MediaGrid_DoubleTapped(object sender, Microsoft.UI.Xaml.Input.DoubleTappedRoutedEventArgs e) => LaunchSelectedInCinema();

    private void LaunchSelectedInCinema()
    {
        if (ViewModel.SelectedItem is not { } item || WindowHelper.MainWindow is not { } win)
        {
            return;
        }
        var playlist = ViewModel.Items.Select(i => i.FilePath).ToList();
        win.OpenCinema(item.FilePath, playlist);
    }

    public void FocusSearch() => SearchBox.Focus(FocusState.Programmatic);
    public void RefreshContent() => ViewModel.Reload();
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
