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
    public static string RemoveHiddenFolderLabel =>
        LocalizedStrings.Get("settings_removeHiddenFolder", LocalizedStrings.IsChinese ? "移除" : "Remove");

    public static Visibility BoolToVis(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    private bool _suppressTabSelection;
    private bool _suppressComboEvents;
    private string? _latestReleaseUrl;

    public SettingsViewModel ViewModel { get; }

    public SettingsPage()
    {
        ViewModel = new SettingsViewModel(
            App.Services,
            onThemeChanged: theme => WindowHelper.MainWindow?.ApplyTheme(theme),
            onCatalogChanged: () => WindowHelper.MainWindow?.OnCatalogChanged(),
            onRatingsChanged: () => WindowHelper.MainWindow?.OnRatingsChanged(),
            onDockAnimationChanged: enabled => WindowHelper.MainWindow?.OnDockAnimationChanged(enabled),
            onChannelSessionInvalidated: pluginId => WindowHelper.MainWindow?.EvictChannelSession(pluginId));
        InitializeComponent();
        ApplyLocalization();
        bool isDarkIcons = MainWindow.ResolveEffectiveIsDark(WindowHelper.MainWindow?.ActiveTheme ?? App.Services.Preferences.Current.Theme);
        ImdbIndexExpander.HeaderIcon = ChannelIconFactory.CreateNavIcon("imdb", isDarkIcons, "\uE734");
        DoubanExpander.HeaderIcon = ChannelIconFactory.CreateNavIcon("douban", isDarkIcons, "\uE8F2");
        SyncCombosFromViewModel();
        ViewModel.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName is nameof(SettingsViewModel.SubtitleFontFamily)
                or nameof(SettingsViewModel.SubtitleFontSize)
                or nameof(SettingsViewModel.SubtitleFontWeight)
                or nameof(SettingsViewModel.SubtitleTextColor)
                or nameof(SettingsViewModel.SubtitleBackdropStyle)
                or nameof(SettingsViewModel.SubtitleVerticalPosition)
                or nameof(SettingsViewModel.SubtitleVerticalMarginPercent)
                or nameof(SettingsViewModel.SecondarySubtitleTopAnchored))
            {
                UpdateSubtitlePreview();
            }
        };
        UpdateSubtitlePreview();
    }

    private void ApplyLocalization()
    {
        bool zh = LocalizedStrings.IsChinese;
        PageTitleText.Text = LocalizedStrings.SettingsTitle;
        PageSubtitleText.Text = zh
            ? "管理外观、播放、共享频道、插件、视频墙与本地评分。"
            : "Manage appearance, playback, channels, plugins, video wall, and local ratings.";
        SettingsStatusInfoBar.Title = LocalizedStrings.SettingsTitle;

        TabGeneral.Text = LocalizedStrings.Get("settings_tab_general", zh ? "通用" : "General");
        TabPlayback.Text = LocalizedStrings.Get("settings_tab_playback", zh ? "播放" : "Playback");
        TabChannels.Text = LocalizedStrings.Get("settings_tab_channels", zh ? "频道" : "Channels");
        TabPlugins.Text = LocalizedStrings.Get("settings_tab_plugins", zh ? "插件" : "Plugins");
        TabVideoWall.Text = LocalizedStrings.Get("settings_tab_videoWall", zh ? "视频墙" : "Video Wall");
        TabRatings.Text = LocalizedStrings.Get("settings_tab_ratings", zh ? "评分" : "Ratings");

        ThemeSystemRadio.Content = LocalizedStrings.Get("settings_appearanceSystem", zh ? "跟随系统" : "System");
        ThemeDarkRadio.Content = LocalizedStrings.Get("settings_appearanceDark", zh ? "深色" : "Dark");
        ThemeLightRadio.Content = LocalizedStrings.Get("settings_appearanceLight", zh ? "浅色" : "Light");
        AppearanceCard.Header = LocalizedStrings.Get("settings_appearance", zh ? "外观" : "Appearance");
        AppearanceCard.Description = zh
            ? "选择 Windows 11 Mica 界面主题，并同步 WebView2 网页配色。"
            : "Choose the active Windows 11 Mica surface theme and sync WebView2 color scheme.";
        CloseToTrayCard.Header = zh ? "关闭窗口时最小化到托盘" : "Close to System Tray";
        CloseToTrayCard.Description = zh ? "点击关闭按钮时保持后台播放；从托盘菜单选择退出可完全关闭。" : "Keep playing in background when closing the window; quit from the tray menu to exit.";
        DockAnimationCard.Header = LocalizedStrings.Get("settings_taskbarAnimationEnabled", zh ? "播放时开启动态任务栏和系统托盘图标" : "Animate taskbar & system tray icon while playing");
        DockAnimationCard.Description = LocalizedStrings.Get("settings_taskbarAnimationEnabledDesc", zh ? "播放时旋转任务栏和系统托盘中的 Scena 卷盘图标，即使已隐藏至托盘也会保持动画。" : "Spin the Scena reel icon on the taskbar and tray during playback, even when hidden to tray.");
        HistoryPrivacyExpander.Header = zh ? "观看历史与隐私" : "Watch History & Privacy";
        HistoryPrivacyExpander.Description = zh ? "暂停记录、清空历史或隐藏私密文件夹。" : "Pause recording, clear history, or hide private folders from Library and Recently Enjoyed.";
        PauseHistoryCard.Header = LocalizedStrings.Get("settings_pauseHistory", zh ? "暂停记录观看历史" : "Pause Watch History");
        ClearHistoryCard.Header = LocalizedStrings.Get("settings_clearHistory", zh ? "清空最近观看" : "Clear Recently Watched");
        HiddenFoldersCard.Header = LocalizedStrings.Get("settings_hiddenFolders", zh ? "隐藏文件夹" : "Hidden Folders");
        KernelStatusCard.Header = zh ? "共享 Rust 核心内核" : "Shared Rust Core Kernel";
        UpdatesCard.Header = LocalizedStrings.Get("updates_sectionTitle", zh ? "软件更新" : "Software Updates");
        UpdatesCard.Description = $"v{UpdateCheckerService.CurrentVersion}";
        CheckUpdatesButton.Content = LocalizedStrings.Get("updates_checkForUpdates", zh ? "检查更新…" : "Check for Updates…");
        OpenReleaseButton.Content = LocalizedStrings.Get("updates_openReleasePage", zh ? "查看发布页面" : "View Release");
        SupportDirCard.Header = LocalizedStrings.Get("settings_appSupportDir", zh ? "应用数据目录" : "App Support Directory");
        SettingsClearHistoryButton.Content = LocalizedStrings.Get("settings_clearHistory", zh ? "清除最近观看…" : "Clear History…");
        AddHiddenFolderButton.Content = LocalizedStrings.Get("settings_addHiddenFolder", zh ? "添加文件夹…" : "Add Folder…");

        DefaultVolumeCard.Header = zh ? "默认音量" : "Default Volume";
        DefaultVolumeCard.Description = zh ? "来源于 SpinaDefaults（支持最高 200% 软限幅增益）。" : "Seeded from SpinaDefaults (soft-limiter aware up to 200% boost).";
        PlaybackSpeedCard.Header = LocalizedStrings.Get("settings_playbackSpeed", zh ? "播放速度" : "Playback Speed");
        PlaybackSpeedCard.Description = LocalizedStrings.Get("settings_playbackDefaultRate", zh ? "新会话默认倍速。" : "Default speed multiplier for new sessions.");
        QueueLoopExpander.Header = zh ? "队列与循环" : "Queue & Loop Behavior";
        AutoNextCard.Header = LocalizedStrings.Get("settings_autoNextEpisode", zh ? "自动播放下一集" : "Auto-Next Episode");
        LoopCard.Header = zh ? "循环播放" : "Loop Playback";
        AudioDspExpander.Header = LocalizedStrings.Get("audio_dspSection", "Audio DSP");
        AudioDspExpander.Description = zh ? "Cinema 与播客实时 10 段均衡与音频延迟。" : "Real-time mpv 10-band EQ preset and audio delay.";
        AudioEqEnableCard.Header = LocalizedStrings.Get("audio_eqEnable", zh ? "10 段均衡器" : "10-Band EQ");
        AudioEqPresetCard.Header = LocalizedStrings.Get("audio_eqPreset", zh ? "预设" : "Preset");
        EqFlatItem.Content = LocalizedStrings.Get("audio_eqPreset_flat", zh ? "平坦" : "Flat");
        EqDialogueItem.Content = LocalizedStrings.Get("audio_eqPreset_dialogue", zh ? "对白 / 人声" : "Dialogue / Voice");
        EqBassItem.Content = LocalizedStrings.Get("audio_eqPreset_bassBoost", zh ? "重低音" : "Bass Boost");
        EqCinemaItem.Content = LocalizedStrings.Get("audio_eqPreset_cinema", zh ? "影院" : "Cinema");
        EqMusicItem.Content = LocalizedStrings.Get("audio_eqPreset_music", zh ? "音乐" : "Music");
        EqLateNightItem.Content = LocalizedStrings.Get("audio_eqPreset_lateNight", zh ? "深夜模式" : "Late Night");
        EqTrebleItem.Content = LocalizedStrings.Get("audio_eqPreset_trebleLift", zh ? "高频提升" : "Treble Lift");
        AudioDelayCard.Header = LocalizedStrings.Get("audio_delay", zh ? "音频延迟 (ms)" : "Audio Delay (ms)");
        SubtitleStudioExpander.Header = LocalizedStrings.Get("subtitle_studioTitle", zh ? "字幕工坊" : "Subtitle Studio");
        SubtitleStudioExpander.Description = zh ? "自定义字体、字号、粗细、颜色、背景样式与位置。" : "Customize font family, size, weight, color, backdrop style, and position.";
        SubPreviewCard.Header = LocalizedStrings.IsChinese ? "实时预览" : "Live Preview";
        SubPreviewCard.Description = LocalizedStrings.IsChinese ? "更改立即反映在影院双语字幕中。" : "Updates reflect live on the Cinema dual-subtitle stage.";
        SubFontSizeCard.Header = LocalizedStrings.Get("subtitle_size", zh ? "字号" : "Size");
        SubFontFamilyCard.Header = LocalizedStrings.Get("subtitle_fontFamily", zh ? "字体" : "Font Family");
        SubFontSystemItem.Content = LocalizedStrings.Get("settings_appearanceSystem", zh ? "跟随系统" : "System");
        SubFontWeightCard.Header = LocalizedStrings.Get("subtitle_fontWeight", zh ? "字重" : "Weight");
        SubWeightRegularItem.Content = LocalizedStrings.Get("subtitle_weightRegular", zh ? "常规" : "Regular");
        SubWeightMediumItem.Content = LocalizedStrings.Get("subtitle_weightMedium", zh ? "中等" : "Medium");
        SubWeightSemiboldItem.Content = LocalizedStrings.Get("subtitle_weightSemibold", zh ? "半粗" : "Semibold");
        SubWeightBoldItem.Content = LocalizedStrings.Get("subtitle_weightBold", zh ? "粗体" : "Bold");
        SubTextColorCard.Header = LocalizedStrings.Get("subtitle_textColor", zh ? "颜色" : "Color");
        SubColorWhiteItem.Content = zh ? "白色" : "White";
        SubColorYellowItem.Content = zh ? "琥珀黄" : "Yellow";
        SubColorCyanItem.Content = zh ? "青色" : "Cyan";
        SubColorGreenItem.Content = zh ? "柔绿" : "Green";
        SubBackdropCard.Header = LocalizedStrings.Get("subtitle_backdrop", zh ? "背景样式" : "Backdrop");
        SubShadowItem.Content = LocalizedStrings.Get("subtitle_backdropCinemaShadow", zh ? "影院阴影" : "Cinema Shadow");
        SubPillItem.Content = LocalizedStrings.Get("subtitle_backdropTranslucentPill", zh ? "半透明胶囊" : "Translucent Pill");
        SubHighContrastItem.Content = LocalizedStrings.Get("subtitle_backdropHighContrastBox", zh ? "高对比度底框" : "High Contrast Box");
        SubPositionCard.Header = LocalizedStrings.Get("subtitle_verticalPosition", zh ? "垂直位置" : "Position");
        SubPosBottomItem.Content = LocalizedStrings.Get("subtitle_positionBottom", zh ? "底部" : "Bottom");
        SubPosLowerItem.Content = LocalizedStrings.Get("subtitle_positionLower", zh ? "贴近底边" : "Lower");
        SubPosTopItem.Content = LocalizedStrings.Get("subtitle_positionTop", zh ? "顶部" : "Top");
        SubMarginCard.Header = LocalizedStrings.Get("subtitle_verticalMargin", zh ? "垂直边距 (%)" : "Vertical Margin (%)");
        SubSecondaryTopCard.Header = LocalizedStrings.Get("subtitle_secondaryTopAnchored", zh ? "副字幕置于顶部" : "Anchor Secondary Subtitle at Top");
        ScreenshotSubsCard.Header = zh ? "截图包含字幕" : "Include Subtitles in Screenshots";

        LegacyProfileInfoBar.Title = zh ? "共享 SSO 配置文件迁移" : "Shared SSO Profile Migration";
        MasterChannelsCard.Header = LocalizedStrings.Get("settings_masterWebChannels", zh ? "启用网页频道" : "Enable Web Channels");
        MasterChannelsCard.Description = zh ? "统一控制侧栏所有网页频道，持久化于 channels-state.json。" : "Master toggle persisted via Rust core in channels-state.json.";
        ChannelsHintText.Text = zh
            ? "默认频道共享 SSO；可置顶、排序、设为私密（Ctrl+Alt+Shift+H）或按频道开启隔离。"
            : "Default channels share SSO. Pin, reorder, mark Secret (Ctrl+Alt+Shift+H), or isolate per channel.";
        ImportChannelButton.Content = zh ? "导入频道 JSON…" : "Import Channel JSON…";
        ResetSharedProfileButton.Content = LocalizedStrings.Get("settings_resetSharedProfile", zh ? "重置共享配置文件…" : "Reset Shared Profile…");

        string windowsScenaDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Scena");
        string pluginsHint = LocalizedStrings.Format(
            "settings_pluginsFooterFormat",
            zh
                ? "无需重启播放即可实时切换内置模块；将外部 JSON-RPC 插件放入 {0}\\Plugins。"
                : "Toggle capabilities live without restarting playback. Drop external JSON-RPC plugins into {0}\\Plugins. Web channels are managed in the Channels tab.",
            windowsScenaDir);
        PluginsHintText.Text = pluginsHint
            .Replace("Application Support/Scena/Plugins", ChannelCatalogService.DefaultUserPluginsDirectory, StringComparison.OrdinalIgnoreCase)
            .Replace("Application Support/Scena", windowsScenaDir, StringComparison.OrdinalIgnoreCase)
            .Replace("/Plugins", "\\Plugins", StringComparison.OrdinalIgnoreCase);
        YtDlpPluginCard.Header = zh ? "yt-dlp（外部 JSON-RPC）" : "yt-dlp (External JSON-RPC)";

        WallLayoutCard.Header = LocalizedStrings.Get("wall_directorAndLayoutSection", "Default Layout");
        WallStageRailItem.Content = LocalizedStrings.Get("wall_layout_stageRail", zh ? "主舞台 + 导轨" : "Stage + Rail");
        WallDirectorCard.Header = LocalizedStrings.Get("wall_directorMode", "Director Mode");
        WallDirectorHeatItem.Content = LocalizedStrings.Get("wall_director_smartHeat", zh ? "智能热度" : "Smart Heat");
        WallDirectorRandomItem.Content = LocalizedStrings.Get("wall_director_randomCruise", zh ? "随机巡航" : "Random");
        WallDirectorOffItem.Content = LocalizedStrings.Get("wall_director_off", zh ? "关闭" : "Off");
        WallMinHoldCard.Header = LocalizedStrings.Get("wall_minHold", "Min Hold (s)");
        WallMaxHoldCard.Header = LocalizedStrings.Get("wall_maxHold", "Max Hold (s)");
        WallCooldownCard.Header = LocalizedStrings.Get("wall_cooldown", "Cooldown (s)");
        WallPreCueCard.Header = LocalizedStrings.Get("wall_preCueHighlights", "Pre-Cue Highlights");
        WallCrossfadeCard.Header = LocalizedStrings.Get("wall_audioCrossfade", "Audio Crossfade");
        WallFavoritesCard.Header = LocalizedStrings.Get("wall_favoritesFolder", "Favorites Folder");
        WallFavoritesCard.Description = $"{ViewModel.WallFavoritesDir} · "
            + (zh ? "视频墙书签与集合保存在本地 video-wall.json 中。" : "Video Wall bookmarks and collections are stored locally in video-wall.json.");

        ImdbIndexExpander.Header = LocalizedStrings.Get("settings_ratingsImdbSection", "IMDb Ratings Index");
        DownloadImdbButton.Content = zh ? "一键下载更新" : "Download & Update";
        ImportImdbButton.Content = zh ? "导入本地 .gz…" : "Import .gz…";
        ImdbProgressCard.Header = zh ? "正在下载 title.ratings.tsv.gz…" : "Downloading title.ratings.tsv.gz…";
        ImdbWeeklyRefreshCard.Header = zh ? "每周自动检查更新" : "Weekly Auto-Refresh";
        ImdbWeeklyRefreshCard.Description = zh ? "在后台静默检查并刷新本地离线 IMDb SQLite 索引。" : "Silently refresh the local offline IMDb SQLite index every 7 days.";
        ImdbPathCard.Header = zh ? "IMDb 数据库路径" : "IMDb Database Path";
        TmdbExpander.Header = zh ? "TMDb 元数据与观看渠道" : "TMDb Metadata & Availability";
        TmdbApiKeyCard.Header = zh ? "API 密钥 / Bearer 令牌" : "API Key / Bearer Token";
        TmdbApiKeyBox.PlaceholderText = zh ? "v3 密钥或 v4 Bearer 令牌" : "v3 key or v4 Bearer token";
        TmdbApiKeyCard.Description = zh ? "可选；使用 Windows DPAPI 加密保存，绝不写入日志。" : "Optional; stored encrypted via Windows DPAPI and never logged.";
        SaveTmdbKeyButton.Content = zh ? "保存" : "Save";
        ClearTmdbKeyButton.Content = zh ? "清除" : "Clear";
        TmdbLanguageCard.Header = zh ? "元数据语言" : "Metadata Language";
        TmdbLangAutoItem.Content = LocalizedStrings.Get("settings_appearanceSystem", zh ? "跟随系统" : "Auto");
        DoubanExpander.Header = LocalizedStrings.Get("inspector_ratingDouban", zh ? "豆瓣评分（可选）" : "Douban Ratings (Optional)");
        ResetDoubanBreakerButton.Content = zh ? "重置熔断器" : "Reset Breaker";
        DoubanPillCard.Header = zh ? "在标题栏显示豆瓣评分" : "Show Douban Pill in Toolbar";
        DoubanPillCard.Description = LocalizedStrings.Get("settings_ratingsDoubanFooter", "Hidden by default. No anti-bot bypass or cookie forging.");
        DoubanLookupCard.Header = LocalizedStrings.Get("settings_ratingsDoubanEnable", "Enable Polite Lookup (Opt-in)");
        DoubanLookupCard.Description = LocalizedStrings.Get("settings_ratingsPolicyNote", "Disabled by default. Offline IMDb stays strictly local.");
        DoubanEndpointCard.Header = zh ? "自定义 HTTPS 接口（可选）" : "Custom HTTPS Endpoint (Optional)";
        DoubanEndpointCard.Description = zh ? "留空则使用官方 subject_suggest 礼貌查询。" : "Leave empty to use default polite subject_suggest.";
        DoubanTokenCard.Header = zh ? "Bearer 访问令牌（可选）" : "Bearer Token (Optional)";
        DoubanTokenCard.Description = zh ? "仅在自定义兼容端点需要时配置（DPAPI 加密）。" : "Optional token sent to your configured endpoint (DPAPI-protected).";
        SaveDoubanTokenButton.Content = zh ? "保存" : "Save";
        ClearDoubanTokenButton.Content = zh ? "清除" : "Clear";
        RatingsCacheMaintCard.Header = zh ? "评分缓存维护" : "Ratings Cache Maintenance";
        RatingsCacheMaintCard.Description = zh ? "清理过期记录或清空缓存同时保留手动锁定（Pins）。" : "Clear expired entries or wipe caches while preserving manual Fix Match pins.";
        ClearExpiredCacheButton.Content = zh ? "清理过期缓存" : "Clear Expired";
        ClearCacheKeepPinsButton.Content = zh ? "清空缓存（保留锁定）" : "Clear Cache (Keep Pins)";
    }

    private void SyncCombosFromViewModel()
    {
        _suppressComboEvents = true;
        try
        {
            SelectComboTag(AudioEqPresetCombo, ViewModel.AudioEQPreset);
            SelectComboTag(SubFontFamilyCombo, ViewModel.SubtitleFontFamily);
            SelectComboTag(SubFontWeightCombo, ViewModel.SubtitleFontWeight);
            SelectComboTag(SubTextColorCombo, ViewModel.SubtitleTextColor);
            SelectComboTag(SubBackdropCombo, ViewModel.SubtitleBackdropStyle);
            SelectComboTag(SubPositionCombo, ViewModel.SubtitleVerticalPosition);
            SelectComboTag(WallLayoutPrefCombo, ViewModel.WallLayoutStyle);
            SelectComboTag(WallDirectorCombo, ViewModel.WallDirectorMode);
            SelectComboTag(TmdbLanguageCombo, ViewModel.TmdbLanguage);
        }
        finally
        {
            _suppressComboEvents = false;
        }
    }

    private static void SelectComboTag(ComboBox combo, string tag)
    {
        for (int i = 0; i < combo.Items.Count; i++)
        {
            if (combo.Items[i] is ComboBoxItem item && string.Equals(item.Tag as string, tag, StringComparison.OrdinalIgnoreCase))
            {
                combo.SelectedIndex = i;
                return;
            }
        }
        if (combo.Items.Count > 0) combo.SelectedIndex = 0;
    }

    public Visibility BoolToVisibility(bool value) => value ? Visibility.Visible : Visibility.Collapsed;
    public bool InvertBool(bool value) => !value;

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
        ViewModel.PopulateChannels();
        SyncCombosFromViewModel();
        int tabIdx = e.Parameter is int idx ? Math.Clamp(idx, 0, 5) : 0;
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
                3 => TabPlugins,
                4 => TabVideoWall,
                5 => TabRatings,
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
        if (_suppressTabSelection) return;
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
        PluginsPanel.Visibility = index == 3 ? Visibility.Visible : Visibility.Collapsed;
        VideoWallSettingsPanel.Visibility = index == 4 ? Visibility.Visible : Visibility.Collapsed;
        RatingsPanel.Visibility = index == 5 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void AudioEqPresetCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && AudioEqPresetCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.AudioEQPreset = tag;
    }

    private void SubFontFamilyCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && SubFontFamilyCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.SubtitleFontFamily = tag;
    }

    private void SubFontWeightCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && SubFontWeightCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.SubtitleFontWeight = tag;
    }

    private void SubTextColorCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && SubTextColorCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.SubtitleTextColor = tag;
    }

    private void SubBackdropCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && SubBackdropCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.SubtitleBackdropStyle = tag;
    }

    private void SubPositionCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && SubPositionCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.SubtitleVerticalPosition = tag;
    }

    private void WallLayoutPrefCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && WallLayoutPrefCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.WallLayoutStyle = tag;
    }

    private void WallDirectorCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && WallDirectorCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.WallDirectorMode = tag;
    }

    private void LegacyNotice_Closed(InfoBar sender, InfoBarClosedEventArgs args)
    {
        if (args.Reason == InfoBarCloseReason.CloseButton)
        {
            ViewModel.DismissLegacyProfileNotice();
            if (ViewModel.ShowLegacyProfileNotice) LegacyProfileInfoBar.IsOpen = true;
        }
    }

    private void MoveChannelUpButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is ChannelToggleRow row) row.MoveUp();
    }

    private void MoveChannelDownButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is ChannelToggleRow row) row.MoveDown();
    }

    private void RemoveCustomChannelButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is ChannelToggleRow row) row.RequestRemoveCustom();
    }

    private void RemoveExtraHostButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is ChannelExtraHostItem item)
        {
            var row = ViewModel.ChannelRows.FirstOrDefault(r => string.Equals(r.Info.PluginId, item.PluginId, StringComparison.OrdinalIgnoreCase));
            row?.RemoveExtraHost(item.Host);
        }
    }

    private async void ImportChannelButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".json");
            if (WindowHelper.MainWindow is { } win)
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            var file = await picker.PickSingleFileAsync();
            if (file is null) return;
            string json = await File.ReadAllTextAsync(file.Path);
            ViewModel.ImportCustomChannelJson(json);
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to import channel manifest: {ex.Message}");
        }
    }

    private void TmdbLanguageCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_suppressComboEvents && TmdbLanguageCombo.SelectedItem is ComboBoxItem item && item.Tag is string tag)
            ViewModel.TmdbLanguage = tag;
    }

    private void SaveTmdbKeyButton_Click(object sender, RoutedEventArgs e)
    {
        string raw = TmdbApiKeyBox.Password;
        TmdbApiKeyBox.Password = string.Empty;
        ViewModel.SaveTmdbKey(raw);
    }

    private void ClearTmdbKeyButton_Click(object sender, RoutedEventArgs e) => ViewModel.ClearTmdbKey();

    private void SaveDoubanTokenButton_Click(object sender, RoutedEventArgs e)
    {
        string raw = DoubanTokenBox.Password;
        DoubanTokenBox.Password = string.Empty;
        ViewModel.SaveDoubanToken(raw);
    }

    private void ClearDoubanTokenButton_Click(object sender, RoutedEventArgs e) => ViewModel.ClearDoubanToken();
    private void ResetDoubanBreakerButton_Click(object sender, RoutedEventArgs e) => ViewModel.ResetDoubanBreaker();

    private async void DownloadImdbButton_Click(object sender, RoutedEventArgs e) =>
        await ViewModel.DownloadIMDbDatasetAsync();

    private void UpdateSubtitlePreview()
    {
        if (SubStudioPreviewPrimary is null || SubStudioPreviewPill is null) return;
        var spec = SubtitleOverlayHelper.ResolveStyleSpec(App.Services.Preferences.Current);
        var family = new Microsoft.UI.Xaml.Media.FontFamily(spec.FontFamily);
        var weight = spec.FontWeight switch
        {
            "regular" => Microsoft.UI.Text.FontWeights.Normal,
            "medium" => Microsoft.UI.Text.FontWeights.Medium,
            "bold" => Microsoft.UI.Text.FontWeights.Bold,
            _ => Microsoft.UI.Text.FontWeights.SemiBold,
        };
        double scaled = Math.Clamp(spec.FontSize * 0.45, 11, 22);
        SubStudioPreviewPrimary.FontFamily = family;
        SubStudioPreviewPrimary.FontWeight = weight;
        SubStudioPreviewPrimary.FontSize = scaled;
        SubStudioPreviewSecondary.FontFamily = family;
        SubStudioPreviewSecondary.FontSize = Math.Max(10, Math.Round(scaled * 0.78));

        string hex = spec.TextColorHex.TrimStart('#');
        if (hex.Length == 6)
        {
            var c = global::Windows.UI.Color.FromArgb(
                255,
                Convert.ToByte(hex[..2], 16),
                Convert.ToByte(hex[2..4], 16),
                Convert.ToByte(hex[4..6], 16));
            SubStudioPreviewPrimary.Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(c);
        }

        bool isShadow = string.Equals(spec.BackdropStyle, "cinemaShadow", StringComparison.OrdinalIgnoreCase);
        bool isHighContrast = string.Equals(spec.BackdropStyle, "highContrastBox", StringComparison.OrdinalIgnoreCase);
        SubStudioPreviewPill.Background = isShadow
            ? new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent)
            : (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources[isHighContrast ? "ScenaSubtitleHighContrastBrush" : "ScenaCinemaScrimBrush"];
        SubStudioPreviewPill.BorderThickness = isShadow ? new Thickness(0) : new Thickness(1);
        SubStudioPreviewPill.CornerRadius = new CornerRadius(isHighContrast ? 4 : 10);
        bool atTop = string.Equals(spec.VerticalPosition, "top", StringComparison.OrdinalIgnoreCase);
        double offset = Math.Clamp(spec.VerticalMarginPercent * 0.7, 2, 20);
        SubStudioPreviewPill.VerticalAlignment = atTop ? VerticalAlignment.Top : VerticalAlignment.Bottom;
        SubStudioPreviewPill.Margin = atTop ? new Thickness(0, offset, 0, 0) : new Thickness(0, 0, 0, offset);
    }

    private async void ImportImdbButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".gz");
            if (WindowHelper.MainWindow is { } win)
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            var file = await picker.PickSingleFileAsync();
            if (file is not null)
                await ViewModel.ImportIMDbGzipAsync(file.Path);
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to import IMDb archive: {ex.Message}");
        }
    }

    private void ClearExpiredCacheButton_Click(object sender, RoutedEventArgs e) => ViewModel.ClearExpiredRatingsCache();
    private void ClearCacheKeepPinsButton_Click(object sender, RoutedEventArgs e) => ViewModel.ClearRatingsCachesPreservingPins();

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
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
            var (ok, message) = await WebChannelStagePage.ResetSharedProfileAsync(App.Services.Preferences);
            if (ok) ViewModel.ReportSuccess(message);
            else ViewModel.ReportError(message);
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
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
                ViewModel.ClearWatchHistory();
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
            var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.VideosLibrary };
            picker.FileTypeFilter.Add("*");
            if (WindowHelper.MainWindow is { } win)
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            var folder = await picker.PickSingleFolderAsync();
            if (folder is not null && !string.IsNullOrWhiteSpace(folder.Path))
                ViewModel.AddHiddenFolder(folder.Path);
        }
        catch (Exception ex)
        {
            ViewModel.ReportError($"Failed to open folder picker: {ex.Message}");
        }
    }

    private void RemoveHiddenFolderButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string folder)
            ViewModel.RemoveHiddenFolder(folder);
    }

    private async void CheckUpdatesButton_Click(object sender, RoutedEventArgs e)
    {
        bool zh = LocalizedStrings.IsChinese;
        CheckUpdatesButton.IsEnabled = false;
        OpenReleaseButton.Visibility = Visibility.Collapsed;
        _latestReleaseUrl = null;
        UpdatesCard.Description = LocalizedStrings.Get("updates_checking", zh ? "正在检查更新…" : "Checking for updates…");
        try
        {
            var result = await UpdateCheckerService.CheckLatestReleaseAsync();
            if (!result.Succeeded)
            {
                UpdatesCard.Description = LocalizedStrings.Get("updates_checkFailed", zh ? "无法检查更新" : "Could not check for updates");
                return;
            }
            if (!result.HasUpdate)
            {
                UpdatesCard.Description = LocalizedStrings.Get("updates_upToDate", zh ? "Scena 已是最新版本" : "Scena is up to date");
                return;
            }
            UpdatesCard.Description = LocalizedStrings.Format(
                "updates_availableFormat",
                zh ? "有可用更新：{0}…" : "Update Available: {0}…",
                result.TagName ?? string.Empty);
            if (UpdateCheckerService.IsSafeReleaseUrl(result.ReleaseUrl))
            {
                _latestReleaseUrl = result.ReleaseUrl;
                OpenReleaseButton.Visibility = Visibility.Visible;
            }
        }
        finally
        {
            CheckUpdatesButton.IsEnabled = true;
        }
    }

    private async void OpenReleaseButton_Click(object sender, RoutedEventArgs e)
    {
        if (!UpdateCheckerService.IsSafeReleaseUrl(_latestReleaseUrl))
        {
            return;
        }
        if (Uri.TryCreate(_latestReleaseUrl, UriKind.Absolute, out var uri))
        {
            await global::Windows.System.Launcher.LaunchUriAsync(uri);
        }
    }

    public void FocusSearch() { }
    public void RefreshContent() => ViewModel.RefreshStatus();
    public bool TryNavigateBack() => false;
    public bool TryNavigateForward() => false;
    public void HandleEscape()
    {
        if (ViewModel.IsStatusOpen) ViewModel.IsStatusOpen = false;
    }
}
