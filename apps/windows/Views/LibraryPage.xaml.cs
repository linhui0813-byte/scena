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
        PageTitleText.Text = LocalizedStrings.Get("nav_localMedia", "Local Media");
        SearchBox.PlaceholderText = LocalizedStrings.Get("library_searchVideos", "Search media");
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
