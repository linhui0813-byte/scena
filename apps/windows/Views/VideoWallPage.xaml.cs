using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed partial class VideoWallPage : Page, IStagePageActions
{
    private bool _suppressLayoutSelection;
    private DispatcherTimer? _directorTimer;
    private Window? _heroWindow;
    private Image? _heroImage;
    private SwapChainPanel? _heroSwapChainPanel;
    private VideoWallTileViewModel? _heroTile;

    public VideoWallViewModel ViewModel { get; }

    public VideoWallPage()
    {
        ViewModel = new VideoWallViewModel(App.Services, DispatcherQueue);
        ViewModel.OpenInCinemaHandler = path => WindowHelper.MainWindow?.OpenCinema(path);
        InitializeComponent();
        bool zh = LocalizedStrings.IsChinese;
        string pageTitle = LocalizedStrings.Get("nav_tubeWall", zh ? "视频墙" : "Video Wall");
        PageTitleText.Text = pageTitle;
        StatusInfoBar.Title = pageTitle;
        PageSubtitleText.Text = LocalizedStrings.Get("wall_tile_gridSubtitle", zh ? "多画面原生播放网格，严格保持单一路活动音频。" : "Multi-tile native playback grid with single active-audio switching.");
        StreamUrlBox.PlaceholderText = LocalizedStrings.Get("wall_tile_addURLPlaceholder", zh ? "串流 URL 或本地路径" : "Stream URL or local path");
        AddUrlLabel.Text = zh ? "添加 URL" : "Add URL";
        AddLocalTileLabel.Text = LocalizedStrings.Get("wall_tile_addTitle", zh ? "添加画面" : "Add Tile");
        WallLayoutStageRailItem.Content = LocalizedStrings.Get("wall_layout_stageRail", zh ? "主舞台 + 边栏" : "Stage + Rail");
        EmptyWallTitleText.Text = LocalizedStrings.Get("wall_tile_buildTitle", zh ? "构建视频墙" : "Build Your Video Wall");
        EmptyWallSubtitleText.Text = LocalizedStrings.Get("wall_tile_gridSubtitle", zh ? "添加本地视频或直播流地址；同一时间仅一个画面输出音频。" : "Add local video clips or live stream URLs. Strictly one tile carries active audio at a time while every other tile stays muted.");
        EmptyWallAddLabel.Text = LocalizedStrings.Get("wall_tile_addLocal", zh ? "添加本地视频分屏" : "Add Local Video Tile");
        ToolTipService.SetToolTip(DirectorToggleButton, LocalizedStrings.Get("wall_heatDirectorAutoSwitch", "Heat Director auto-switching"));
        ToolTipService.SetToolTip(BookmarkTileButton, LocalizedStrings.Get("wall_tile_bookmarkActive", "Bookmark active tile"));
        ToolTipService.SetToolTip(HeroWindowButton, LocalizedStrings.Get("wall_heroWindow", "Hero Window"));
        ToolTipService.SetToolTip(MuteAllButton, LocalizedStrings.Get("wall_tile_muteAll", "Mute all tiles"));
        WallOverflowAddStreamItem.Text = LocalizedStrings.Get("wall_tile_addStream", zh ? "添加串流分屏" : "Add stream tile");
        WallOverflowDirectorItem.Text = LocalizedStrings.Get("wall_heatDirector", zh ? "热度导演" : "Heat Director");
        WallOverflowBookmarkItem.Text = LocalizedStrings.Get("wall_tile_bookmarkActive", zh ? "为当前磁贴添加书签" : "Bookmark active tile");
        WallOverflowHeroItem.Text = LocalizedStrings.Get("wall_heroWindow", zh ? "主画面窗口" : "Hero Window");
        WallOverflowMuteAllItem.Text = LocalizedStrings.Get("wall_tile_muteAll", zh ? "静音所有分屏" : "Mute all tiles");

        SyncLayoutSelector(ViewModel.Layout);
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public static Visibility BoolToVis(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public static Thickness AudioBorderThickness(bool isActive) =>
        isActive ? new Thickness(2) : new Thickness(1);

    public static Brush AudioBorderBrush(bool isActive)
    {
        string key = isActive ? "ScenaBrushPrimary" : "ScenaCinemaRimBrush";
        if (Application.Current.Resources.TryGetValue(key, out object? res) && res is Brush brush)
        {
            return brush;
        }
        return (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"];
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        ViewModel.LoadTiles();
        DispatcherQueue.TryEnqueue(() => UpdateTileSizes(WallGridView.ActualWidth, WallGridView.ActualHeight));
    }

    internal void PrepareForWindowClose()
    {
        _directorTimer?.Stop();
        _directorTimer = null;
        ReleaseHeroWindow();
        ViewModel.Dispose();
    }

    private void ReleaseHeroWindow()
    {
        _heroTile?.DetachHeroSurface();
        _heroTile = null;
        var win = _heroWindow;
        _heroWindow = null;
        _heroSwapChainPanel = null;
        _heroImage = null;
        try { win?.Close(); } catch { }
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        PrepareForWindowClose();
    }

    private void SyncLayoutSelector(string layout)
    {
        _suppressLayoutSelection = true;
        LayoutComboBox.SelectedIndex = layout switch
        {
            "stageRail" => 0,
            "1x2" => 1,
            "2x3" => 3,
            _ => 2,
        };
        _suppressLayoutSelection = false;
    }

    private void WallOverflowDirector_Click(object sender, RoutedEventArgs e)
    {
        ViewModel.DirectorRunning = !ViewModel.DirectorRunning;
        DirectorToggleButton_Click(sender, e);
    }

    private void DirectorToggleButton_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel.DirectorRunning)
        {
            _directorTimer ??= new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
            _directorTimer.Tick -= OnDirectorTick;
            _directorTimer.Tick += OnDirectorTick;
            _directorTimer.Start();
        }
        else
        {
            _directorTimer?.Stop();
        }
    }

    private void OnDirectorTick(object? sender, object e)
    {
        ViewModel.TickDirector();
        SyncHeroSurface();
    }

    private void BookmarkTileButton_Click(object sender, RoutedEventArgs e) => ViewModel.BookmarkActiveTile();

    private void HeroWindowButton_Click(object sender, RoutedEventArgs e)
    {
        if (_heroWindow is not null)
        {
            try { _heroWindow.Activate(); } catch { }
            SyncHeroSurface();
            return;
        }
        var swapPanel = new SwapChainPanel
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(swapPanel, "WallHeroSwapChainPanel");
        var img = new Image { Stretch = Stretch.Uniform };
        var host = new Grid { Background = new SolidColorBrush(global::Windows.UI.Color.FromArgb(255, 5, 6, 8)) };
        host.Children.Add(swapPanel);
        host.Children.Add(img);
        var win = new Window { Title = "Scena — Video Wall Hero", Content = host };
        swapPanel.Loaded += (_, _) => SyncHeroSurface();
        swapPanel.SizeChanged += (_, _) => SyncHeroSurface();
        win.Closed += (_, _) =>
        {
            _heroTile?.DetachHeroSurface();
            _heroTile = null;
            _heroWindow = null;
            _heroSwapChainPanel = null;
            _heroImage = null;
        };
        _heroWindow = win;
        _heroSwapChainPanel = swapPanel;
        _heroImage = img;
        win.Activate();
        DispatcherQueue.TryEnqueue(SyncHeroSurface);
    }

    private void SyncHeroSurface()
    {
        if (_heroWindow is null) return;
        var active = ViewModel.Tiles.FirstOrDefault(t => t.IsAudioActive) ?? ViewModel.Tiles.FirstOrDefault();
        if (_heroTile != active)
        {
            _heroTile?.DetachHeroSurface();
            _heroTile = active;
        }
        if (active is null)
        {
            if (_heroSwapChainPanel is not null) _heroSwapChainPanel.Visibility = Visibility.Collapsed;
            if (_heroImage is not null) _heroImage.Source = null;
            return;
        }
        if (active.IsGpuRenderActive && _heroSwapChainPanel is not null)
        {
            if (_heroImage is not null) _heroImage.Visibility = Visibility.Collapsed;
            _heroSwapChainPanel.Visibility = Visibility.Visible;
            double w = _heroSwapChainPanel.ActualWidth;
            double h = _heroSwapChainPanel.ActualHeight;
            if (w > 0 && h > 0)
            {
                double scale = _heroSwapChainPanel.XamlRoot?.RasterizationScale ?? XamlRoot?.RasterizationScale ?? 1.0;
                if (!double.IsFinite(scale) || scale <= 0) scale = 1.0;
                active.AttachOrResizeHeroSurface(GetPanelNativePtr(_heroSwapChainPanel), w, h, scale);
            }
            return;
        }
        if (_heroSwapChainPanel is not null) _heroSwapChainPanel.Visibility = Visibility.Collapsed;
        if (_heroImage is not null)
        {
            _heroImage.Visibility = Visibility.Visible;
            _heroImage.Source = active.FrameBitmap;
        }
    }

    private void WallGridView_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateTileSizes(e.NewSize.Width, e.NewSize.Height);

    private void UpdateTileSizes(double containerWidth, double containerHeight)
    {
        if (containerWidth <= 0)
        {
            return;
        }
        if (WallGridView.ItemsPanelRoot is ItemsWrapGrid wrap)
        {
            int cols = containerWidth < 760 ? 1 : ViewModel.DesiredColumns;
            int rows = containerWidth < 760 ? Math.Max(1, ViewModel.Tiles.Count) : ViewModel.DesiredRows;
            double gap = 12.0;
            double tileWidth = Math.Max(260, (containerWidth - (cols * gap)) / cols);
            double heightBudget = containerHeight > 0
                ? (containerHeight - (rows * gap)) / rows
                : Math.Round(tileWidth * 0.62);
            double minTileHeight = rows == 1 ? 340 : 240;
            double tileHeight = Math.Max(minTileHeight, Math.Min(heightBudget, Math.Round(tileWidth * 0.72)));
            wrap.ItemWidth = tileWidth;
            wrap.ItemHeight = tileHeight;
            wrap.MaximumRowsOrColumns = cols;

            double scale = XamlRoot?.RasterizationScale ?? 1.0;
            if (!double.IsFinite(scale) || scale <= 0)
            {
                scale = 1.0;
            }
            int pxW = (int)Math.Round(tileWidth * scale);
            int pxH = (int)Math.Round(Math.Max(120, tileHeight - 40) * scale);
            foreach (var tile in ViewModel.Tiles)
            {
                tile.SetRenderSize(pxW, pxH);
            }
        }
    }

    private async void AddLocalTileButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker
            {
                SuggestedStartLocation = PickerLocationId.VideosLibrary,
            };
            foreach (string ext in LocalLibraryService.SupportedVideoExtensions)
            {
                picker.FileTypeFilter.Add(ext);
            }
            if (WindowHelper.MainWindow is { } win)
            {
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(win));
            }
            var file = await picker.PickSingleFileAsync();
            if (file is not null)
            {
                ViewModel.AddTile(Path.GetFileNameWithoutExtension(file.Path), file.Path, "local");
                UpdateTileSizes(WallGridView.ActualWidth, WallGridView.ActualHeight);
                SyncHeroSurface();
            }
        }
        catch (Exception ex)
        {
            ViewModel.ShowError($"Failed to open video picker: {ex.Message}");
        }
    }

    private void AddStreamButton_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel.AddTileFromInput())
        {
            UpdateTileSizes(WallGridView.ActualWidth, WallGridView.ActualHeight);
            SyncHeroSurface();
        }
    }

    private void LayoutComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressLayoutSelection)
        {
            return;
        }
        if (LayoutComboBox.SelectedItem is ComboBoxItem item && item.Tag is string layout)
        {
            ViewModel.Layout = layout;
            UpdateTileSizes(WallGridView.ActualWidth, WallGridView.ActualHeight);
        }
    }

    private void MuteAllButton_Click(object sender, RoutedEventArgs e)
    {
        ViewModel.MuteAll();
        SyncHeroSurface();
    }

    private void TileSwapChainPanel_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is SwapChainPanel panel && panel.Tag is VideoWallTileViewModel tile)
        {
            UpdateTileSwapChain(panel, tile, panel.ActualWidth, panel.ActualHeight);
        }
    }

    private void TileSwapChainPanel_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (sender is SwapChainPanel panel && panel.Tag is VideoWallTileViewModel tile)
        {
            UpdateTileSwapChain(panel, tile, e.NewSize.Width, e.NewSize.Height);
        }
    }

    private void TileSwapChainPanel_Unloaded(object sender, RoutedEventArgs e)
    {
        if (sender is SwapChainPanel panel && panel.Tag is VideoWallTileViewModel tile)
        {
            tile.DetachGpuSurface(GetPanelNativePtr(panel));
        }
    }

    private void UpdateTileSwapChain(SwapChainPanel panel, VideoWallTileViewModel tile, double width, double height)
    {
        if (width <= 0 || height <= 0)
        {
            return;
        }
        double scale = panel.XamlRoot?.RasterizationScale ?? XamlRoot?.RasterizationScale ?? 1.0;
        if (!double.IsFinite(scale) || scale <= 0)
        {
            scale = 1.0;
        }
        tile.AttachOrResizeGpuSurface(GetPanelNativePtr(panel), width, height, scale);
    }

    private static IntPtr GetPanelNativePtr(SwapChainPanel panel)
    {
        if (panel is WinRT.IWinRTObject winRtObj && winRtObj.NativeObject is { } nativeObj)
        {
            return nativeObj.ThisPtr;
        }
        return IntPtr.Zero;
    }

    private void TileAudioButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is VideoWallTileViewModel tile)
        {
            ViewModel.SelectAudioTile(tile);
            SyncHeroSurface();
        }
    }

    private void TilePlayPauseButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is VideoWallTileViewModel tile)
        {
            tile.TogglePlayPause();
        }
    }

    private void TileOpenCinemaButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is VideoWallTileViewModel tile)
        {
            if (tile.IsWebTile && Uri.TryCreate(tile.SourceUri, UriKind.Absolute, out var webUri)
                && (string.Equals(webUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(webUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)))
            {
                var matched = App.Services.Channels.Channels.FirstOrDefault(c =>
                {
                    if (!Uri.TryCreate(c.Descriptor.HomeURL, UriKind.Absolute, out var home))
                    {
                        return false;
                    }
                    string apex = home.Host.StartsWith("www.", StringComparison.OrdinalIgnoreCase)
                        ? home.Host[4..]
                        : home.Host;
                    return string.Equals(webUri.Host, apex, StringComparison.OrdinalIgnoreCase)
                        || webUri.Host.EndsWith("." + apex, StringComparison.OrdinalIgnoreCase);
                });
                if (matched is not null && App.Services.ChannelsState.IsChannelEnabled(matched.PluginId))
                {
                    WindowHelper.MainWindow?.OpenChannelByPluginIdOrUrl(matched.PluginId, webUri.AbsoluteUri);
                }
                else
                {
                    _ = global::Windows.System.Launcher.LaunchUriAsync(webUri);
                }
                return;
            }
            tile.RequestOpenCinema();
        }
    }

    private void TileRemoveButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is VideoWallTileViewModel tile)
        {
            if (_heroTile == tile)
            {
                _heroTile.DetachHeroSurface();
                _heroTile = null;
            }
            tile.RequestRemove();
            SyncHeroSurface();
        }
    }

    public void FocusSearch() => StreamUrlBox.Focus(FocusState.Programmatic);
    public void RefreshContent()
    {
        _heroTile?.DetachHeroSurface();
        _heroTile = null;
        ViewModel.LoadTiles();
        UpdateTileSizes(WallGridView.ActualWidth, WallGridView.ActualHeight);
        SyncHeroSurface();
    }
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
