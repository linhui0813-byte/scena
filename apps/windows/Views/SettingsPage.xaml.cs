using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed partial class SettingsPage : Page, IStagePageActions
{
    public static string UseIsolatedProfileLabel =>
        LocalizedStrings.Get("webChannel_useIsolatedProfile", LocalizedStrings.IsChinese ? "使用独立配置文件" : "Use isolated profile");

    public static string RemoveHiddenFolderLabel =>
        LocalizedStrings.Get("settings_removeHiddenFolder", LocalizedStrings.IsChinese ? "移除" : "Remove");

    private bool _suppressTabSelection;

    public SettingsViewModel ViewModel { get; }

    public SettingsPage()
    {
        ViewModel = new SettingsViewModel(
            App.Services,
            onThemeChanged: theme => WindowHelper.MainWindow?.ApplyTheme(theme),
            onCatalogChanged: () => WindowHelper.MainWindow?.OnCatalogChanged(),
            onRatingsChanged: () => WindowHelper.MainWindow?.OnRatingsChanged());
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.SettingsTitle;
        PageSubtitleText.Text = zh
            ? "管理外观、共享 SSO 配置文件、观看历史隐私、播放默认设置、频道与本地评分。"
            : "Manage appearance, shared SSO profile, watch history privacy, playback defaults, channels, and local ratings.";
        TabGeneral.Text = LocalizedStrings.Get("settings_general", zh ? "通用" : "General");
        TabPlayback.Text = LocalizedStrings.Get("settings_playback", zh ? "播放" : "Playback");
        TabChannels.Text = LocalizedStrings.Get("settings_channelsAndPlugins", zh ? "频道与插件" : "Channels & Plugins");
        TabRatings.Text = LocalizedStrings.Get("inspector_ratingsSection", zh ? "评分" : "Ratings");
        ThemeSystemRadio.Content = LocalizedStrings.Get("settings_appearanceSystem", zh ? "跟随系统" : "System");
        ThemeDarkRadio.Content = LocalizedStrings.Get("settings_appearanceDark", zh ? "深色" : "Dark");
        ThemeLightRadio.Content = LocalizedStrings.Get("settings_appearanceLight", zh ? "浅色" : "Light");
        AppearanceCard.Header = LocalizedStrings.Get("settings_appearance", zh ? "外观" : "Appearance");
        AppearanceCard.Description = zh
            ? "选择 Windows 11 Mica 界面主题，并同步 WebView2 网页配色。"
            : "Choose the active Windows 11 Mica surface theme and sync WebView2 color scheme.";
        HistoryPrivacyExpander.Header = zh ? "观看历史与隐私" : "Watch History & Privacy";
        HistoryPrivacyExpander.Description = zh
            ? "暂停记录、清空历史，或将私密文件夹从最近畅享与媒体库扫描中隐藏。"
            : "Pause recording, clear history, or hide private local folders from Recently Enjoyed and Library scans.";
        PauseHistoryCard.Header = LocalizedStrings.Get("settings_pauseHistory", zh ? "暂停记录观看历史" : "Pause Watch History");
        PauseHistoryCard.Description = zh
            ? "停止记录新访问；仍可手动删除已有条目。"
            : "Stops recording new visits. You can still delete existing entries.";
        ClearHistoryCard.Header = zh ? "清空最近观看" : "Clear Recently Watched";
        ClearHistoryCard.Description = zh
            ? "删除所有历史记录，保留隐藏文件夹列表。"
            : "Deletes all history entries while keeping your hidden folders list.";
        HiddenFoldersCard.Header = LocalizedStrings.Get("settings_hiddenFolders", zh ? "隐藏文件夹" : "Hidden Folders");
        HiddenFoldersCard.Description = zh
            ? "隐藏文件夹内的文件将跳过扫描且不会记入观看历史。"
            : "Files inside hidden folders are skipped during scanning and never logged in watch history.";
        KernelStatusCard.Header = zh ? "共享 Rust 核心内核" : "Shared Rust Core Kernel";
        SupportDirCard.Header = zh ? "应用数据目录" : "App Support Directory";
        ChannelsHintText.Text = zh
            ? "默认频道共享同一个 SSO 配置文件。可按频道开启“隔离”以分离多账号 Cookie 与登录态。"
            : "Default channels share one SSO profile. Toggle Isolate per channel for multi-account or strict separation.";
        ResetSharedProfileButton.Content = LocalizedStrings.Get("settings_resetSharedProfile", zh ? "重置共享配置文件…" : "Reset Shared Profile…");
        LegacyProfileInfoBar.Title = zh ? "共享 SSO 配置文件迁移" : "Shared SSO Profile Migration";
        SettingsClearHistoryButton.Content = LocalizedStrings.Get("settings_clearHistory", zh ? "清除最近观看…" : "Clear Recently Watched…");
        AddHiddenFolderButton.Content = LocalizedStrings.Get("settings_addHiddenFolder", zh ? "添加文件夹…" : "Add Folder…");
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public InfoBarSeverity ToInfoBarSeverity(string severity) => severity switch
    {
        "Error" => InfoBarSeverity.Error,
        "Warning" => InfoBarSeverity.Warning,
        "Success" => InfoBarSeverity.Success,
        _ => InfoBarSeverity.Informational,
    };

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        ViewModel.RefreshStatus();
        int tabIdx = e.Parameter is int idx ? Math.Clamp(idx, 0, 3) : 0;
        SelectTab(tabIdx);
    }

    private void SelectTab(int index)
    {
        _suppressTabSelection = true;
        try
        {
            ViewModel.SelectedTabIndex = index;
            SettingsTabs.SelectedItem = index switch
            {
                1 => TabPlayback,
                2 => TabChannels,
                3 => TabRatings,
                _ => TabGeneral,
            };
            UpdateTabVisibility(index);
            WindowHelper.MainWindow?.UpdateSettingsSubtitle(index);
        }
        finally
        {
            _suppressTabSelection = false;
        }
    }

    private void SettingsTabs_SelectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (_suppressTabSelection)
        {
            return;
        }
        if (sender.SelectedItem?.Tag is string tag && int.TryParse(tag, out int idx))
        {
            ViewModel.SelectedTabIndex = idx;
            UpdateTabVisibility(idx);
            WindowHelper.MainWindow?.UpdateSettingsSubtitle(idx);
        }
    }

    private void UpdateTabVisibility(int index)
    {
        GeneralPanel.Visibility = index == 0 ? Visibility.Visible : Visibility.Collapsed;
        PlaybackPanel.Visibility = index == 1 ? Visibility.Visible : Visibility.Collapsed;
        ChannelsPanel.Visibility = index == 2 ? Visibility.Visible : Visibility.Collapsed;
        RatingsPanel.Visibility = index == 3 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void LegacyNotice_Closed(InfoBar sender, InfoBarClosedEventArgs args)
    {
        if (args.Reason == InfoBarCloseReason.CloseButton)
        {
            ViewModel.DismissLegacyProfileNotice();
            if (ViewModel.ShowLegacyProfileNotice)
            {
                LegacyProfileInfoBar.IsOpen = true;
            }
        }
    }

    private async void ResetSharedProfileButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var dialog = new ContentDialog
            {
                Title = LocalizedStrings.Get("settings_resetSharedProfileConfirmTitle", "Reset Shared Profile?"),
                Content = LocalizedStrings.Get(
                    "settings_resetSharedProfileConfirmMessage",
                    "This clears cookies and site data shared across default channels. You will need to sign in again."),
                PrimaryButtonText = LocalizedStrings.Get("settings_resetSharedProfileAction", "Reset Profile"),
                CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
            };
            var result = await dialog.ShowAsync();
            if (result != ContentDialogResult.Primary)
            {
                return;
            }
            var (ok, message) = await WebChannelStagePage.ResetSharedProfileAsync(App.Services.Preferences);
            if (ok)
            {
                ViewModel.ReportSuccess(message);
            }
            else
            {
                ViewModel.ReportError(message);
            }
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to reset shared profile: {ex.Message}");
        }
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
                ViewModel.ClearWatchHistory();
            }
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to clear watch history: {ex.Message}");
        }
    }

    private async void AddHiddenFolderButton_Click(object sender, RoutedEventArgs e)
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
                ViewModel.AddHiddenFolder(folder.Path);
            }
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to open folder picker: {ex.Message}");
        }
    }

    private void RemoveHiddenFolderButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string folder)
        {
            ViewModel.RemoveHiddenFolder(folder);
        }
    }

    public void FocusSearch() { }
    public void RefreshContent() => ViewModel.RefreshStatus();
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
