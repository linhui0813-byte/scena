using System.Globalization;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Navigation;
using Scena.Windows.Models;
using Scena.Windows.Services;
using Scena.Windows.ViewModels;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace Scena.Windows.Views;

public sealed record CinemaNavArgs(
    string? MediaPath,
    IReadOnlyList<string>? Playlist = null,
    string? PrimarySubtitlePath = null,
    string? SecondarySubtitlePath = null,
    double? ResumePositionSeconds = null);

public sealed partial class CinemaStagePage : Page, IStagePageActions
{
    private WriteableBitmap? _videoBitmap;
    private byte[] _uiFrameBuffer = [];
    private int _frameDispatchPending;
    private bool _isActive;
    private bool _eventsSubscribed;
    private bool _gpuSurfaceAttached;
    private bool _suppressSeekChange;
    private bool _suppressSpeedChange;
    private DispatcherTimer? _sleepTimer;
    private readonly Microsoft.UI.Dispatching.DispatcherQueue _dispatcher;

    public CinemaStageViewModel ViewModel { get; }

    public CinemaStagePage()
    {
        ViewModel = new CinemaStageViewModel(App.Services);
        _dispatcher = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        InitializeComponent();
        Unloaded += (_, _) => UnsubscribeAndDetach();
        CinemaInfoBar.Title = LocalizedStrings.Get("cinema_title", "Cinema Player");
        EmptyCinemaTitleText.Text = LocalizedStrings.Get("cinema_stageReady", "Cinema Stage Ready");
        EmptyCinemaSubtitleText.Text = LocalizedStrings.Get("cinema_stageReadyHint", "Open a file or select media from Local Media / Podcasts. Space plays/pauses; double-click toggles fullscreen.");
        EmptyCinemaOpenLabel.Text = LocalizedStrings.Get("cinema_openVideoFile", "Open Video File");
        CinemaOpenLabel.Text = LocalizedStrings.Get("panel_load", "Open");
        CinemaSub1Label.Text = LocalizedStrings.Get("cinema_subSlot1", "Sub 1");
        CinemaSub2Label.Text = LocalizedStrings.Get("cinema_subSlot2", "Sub 2");
        ToolTipService.SetToolTip(LoadSubPrimaryButton, LocalizedStrings.Get("cinema_loadPrimarySubtitle", "Load Primary Subtitle (.srt, .vtt, .ass, .ssa)"));
        ToolTipService.SetToolTip(LoadSubSecondaryButton, LocalizedStrings.Get("cinema_loadSecondarySubtitle", "Load Secondary Subtitle (.srt, .vtt, .ass, .ssa)"));
        ToolTipService.SetToolTip(ScreenshotButton, LocalizedStrings.Get("cinema_captureScreenshot", "Capture Frame Screenshot"));
        ToolTipService.SetToolTip(BackToLibraryButton, LocalizedStrings.Get("library_backToLocalMedia", "Back to Local Media"));

        SeekSlider.AddHandler(PointerPressedEvent, new PointerEventHandler(SeekSlider_PointerPressed), handledEventsToo: true);
        SeekSlider.AddHandler(PointerReleasedEvent, new PointerEventHandler(SeekSlider_PointerReleased), handledEventsToo: true);
        SyncSpeedSelector(ViewModel.PlaybackSpeed);
    }

    public Visibility BoolToVisibility(bool value) =>
        value ? Visibility.Visible : Visibility.Collapsed;

    public Visibility InvertBoolToVisibility(bool value) =>
        value ? Visibility.Collapsed : Visibility.Visible;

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
        _isActive = true;

        var player = App.Services.CinemaPlayer;
        if (!_eventsSubscribed)
        {
            player.FrameAvailable += Player_FrameAvailable;
            player.StateChanged += Player_StateChanged;
            player.TracksChanged += Player_TracksChanged;
            player.FileLoaded += Player_FileLoaded;
            player.EndOfFileReached += Player_EndOfFileReached;
            player.PlaybackError += Player_PlaybackError;
            _eventsSubscribed = true;
        }

        App.Services.CinemaNextHandler = () => _dispatcher.TryEnqueue(() => ViewModel.PlayNext());
        App.Services.CinemaPreviousHandler = () => _dispatcher.TryEnqueue(() => ViewModel.PlayPrevious());
        App.Services.CinemaCanNext = () => ViewModel.CanPlayNext;
        App.Services.CinemaCanPrevious = () => ViewModel.CanPlayPrevious;

        ViewModel.SyncFromPreferences();
        SyncSpeedSelector(ViewModel.PlaybackSpeed);
        SyncVideoSurfaceMode();
        UpdateRenderViewportSize();

        if (!player.IsAvailable)
        {
            ViewModel.ShowStatus(
                player.UnavailableReason
                ?? "libmpv-2.dll is unavailable. Stage libmpv-2.dll next to Scena.Windows.exe, pass -LibmpvDir to build-windows.ps1, or set SCENA_LIBMPV_DLL.",
                "Error");
            return;
        }

        // On Back navigation, reattach to the already-active player session rather than reloading stale NavArgs.
        if (e.NavigationMode == NavigationMode.Back)
        {
            ViewModel.ApplyPlayerState(player.State);
            ViewModel.RefreshTracks();
            return;
        }

        if (e.Parameter is CinemaNavArgs navArgs && !string.IsNullOrWhiteSpace(navArgs.MediaPath))
        {
            ViewModel.LoadMedia(
                navArgs.MediaPath!,
                navArgs.Playlist,
                navArgs.PrimarySubtitlePath,
                navArgs.SecondarySubtitlePath,
                navArgs.ResumePositionSeconds);
            SyncSubtitleSelectors();
        }
        else if (e.Parameter is string path && !string.IsNullOrWhiteSpace(path))
        {
            ViewModel.LoadMedia(path);
            SyncSubtitleSelectors();
        }
        else
        {
            ViewModel.ApplyPlayerState(player.State);
            ViewModel.RefreshTracks();
        }
    }

    internal void PrepareForWindowClose() => UnsubscribeAndDetach();

    private void UnsubscribeAndDetach()
    {
        _isActive = false;
        _sleepTimer?.Stop();
        _sleepTimer = null;

        if (_eventsSubscribed && App.Services is not null)
        {
            var player = App.Services.CinemaPlayer;
            player.FrameAvailable -= Player_FrameAvailable;
            player.StateChanged -= Player_StateChanged;
            player.TracksChanged -= Player_TracksChanged;
            player.FileLoaded -= Player_FileLoaded;
            player.EndOfFileReached -= Player_EndOfFileReached;
            player.PlaybackError -= Player_PlaybackError;
            _eventsSubscribed = false;
        }

        DetachGpuSurface();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        UnsubscribeAndDetach();

        if (ViewModel.IsFullscreen)
        {
            SetFullscreen(false);
        }
        if (ViewModel.IsMiniPlayer)
        {
            SetMiniPlayer(false);
        }
    }

    private void Player_FrameAvailable(object? sender, EventArgs e)
    {
        if (!_isActive || App.Services.CinemaPlayer.IsGpuRenderActive || Interlocked.Exchange(ref _frameDispatchPending, 1) == 1)
        {
            return;
        }

        _dispatcher.TryEnqueue(() =>
        {
            try
            {
                if (!_isActive)
                {
                    return;
                }
                if (App.Services.CinemaPlayer.TryCopyLatestFrame(ref _uiFrameBuffer, out int w, out int h, out _))
                {
                    if (_videoBitmap is null || _videoBitmap.PixelWidth != w || _videoBitmap.PixelHeight != h)
                    {
                        _videoBitmap = new WriteableBitmap(w, h);
                        VideoImage.Source = _videoBitmap;
                    }
                    using var stream = _videoBitmap.PixelBuffer.AsStream();
                    stream.Seek(0, SeekOrigin.Begin);
                    stream.Write(_uiFrameBuffer, 0, _uiFrameBuffer.Length);
                    _videoBitmap.Invalidate();
                }
            }
            catch
            {
                // Ignore transient WriteableBitmap resize race.
            }
            finally
            {
                Interlocked.Exchange(ref _frameDispatchPending, 0);
            }
        });
    }

    private void Player_StateChanged(object? sender, MpvStateSnapshot snapshot)
    {
        if (!_isActive)
        {
            return;
        }
        _dispatcher.TryEnqueue(() =>
        {
            if (!_isActive)
            {
                return;
            }
            _suppressSeekChange = true;
            ViewModel.ApplyPlayerState(snapshot);
            _suppressSeekChange = false;
        });
    }

    private void Player_TracksChanged(object? sender, EventArgs e)
    {
        if (!_isActive)
        {
            return;
        }
        _dispatcher.TryEnqueue(() =>
        {
            if (!_isActive)
            {
                return;
            }
            ViewModel.RefreshTracks();
            var selectedAudio = ViewModel.AudioTracks.FirstOrDefault(t => t.IsSelected);
            if (selectedAudio is not null)
            {
                AudioTrackComboBox.SelectedItem = selectedAudio;
            }
        });
    }

    private void Player_FileLoaded(object? sender, string source)
    {
        if (!_isActive)
        {
            return;
        }
        _dispatcher.TryEnqueue(() =>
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
        _dispatcher.TryEnqueue(() =>
        {
            if (_isActive)
            {
                ViewModel.OnEndOfFile(source);
            }
        });
    }

    private void Player_PlaybackError(object? sender, string message)
    {
        if (!_isActive)
        {
            return;
        }
        _dispatcher.TryEnqueue(() => ViewModel.ShowStatus(message, "Error"));
    }

    private void SyncSpeedSelector(double speed)
    {
        _suppressSpeedChange = true;
        int matchIdx = 2; // 1.0× default
        double bestDelta = double.MaxValue;
        for (int i = 0; i < SpeedComboBox.Items.Count; i++)
        {
            if (SpeedComboBox.Items[i] is ComboBoxItem item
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
        SpeedComboBox.SelectedIndex = matchIdx;
        _suppressSpeedChange = false;
    }

    private void SyncSubtitleSelectors()
    {
        var pri = ViewModel.SubtitleOptions.FirstOrDefault(o => o.Id.StartsWith("pri:", StringComparison.Ordinal));
        var sec = ViewModel.SubtitleOptions.FirstOrDefault(o => o.Id.StartsWith("sec:", StringComparison.Ordinal));
        PrimarySubComboBox.SelectedItem = pri ?? ViewModel.SubtitleOptions.FirstOrDefault();
        SecondarySubComboBox.SelectedItem = sec ?? ViewModel.SubtitleOptions.FirstOrDefault();
    }

    private void SetFullscreen(bool fullscreen)
    {
        if (WindowHelper.MainWindow is { } win)
        {
            win.AppWindow.SetPresenter(fullscreen
                ? AppWindowPresenterKind.FullScreen
                : AppWindowPresenterKind.Overlapped);
            ViewModel.IsFullscreen = fullscreen;
        }
    }

    public bool TryToggleSpacePlayPause()
    {
        if (!ViewModel.HasMediaLoaded)
        {
            return false;
        }
        ViewModel.TogglePlayPause();
        return true;
    }

    private void SetMiniPlayer(bool enabled)
    {
        if (WindowHelper.MainWindow is { } win)
        {
            win.AppWindow.SetPresenter(enabled
                ? AppWindowPresenterKind.CompactOverlay
                : AppWindowPresenterKind.Overlapped);
            ViewModel.IsMiniPlayer = enabled;
            if (enabled) ViewModel.IsFullscreen = false;
        }
    }

    private void MiniPlayerButton_Click(object sender, RoutedEventArgs e) => SetMiniPlayer(!ViewModel.IsMiniPlayer);

    private void ProControlsFlyout_Opening(object sender, object e)
    {
        AudioDeviceSubMenu.Items.Clear();
        var devices = App.Services.CinemaPlayer.GetAudioDevices();
        if (devices.Count == 0)
        {
            AudioDeviceSubMenu.Items.Add(new MenuFlyoutItem { Text = "System Default", IsEnabled = false });
            return;
        }
        foreach (var (name, desc) in devices)
        {
            var item = new MenuFlyoutItem { Text = desc, Tag = name };
            item.Click += (_, _) => App.Services.CinemaPlayer.SetAudioDevice(name);
            AudioDeviceSubMenu.Items.Add(item);
        }
    }

    private void EqPresetMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && item.Tag is string tag)
        {
            bool enabled = !string.Equals(tag, "off", StringComparison.OrdinalIgnoreCase);
            string preset = enabled ? tag : "flat";
            App.Services.Preferences.Update(p =>
            {
                p.AudioEQEnabled = enabled;
                p.AudioEQPreset = preset;
            });
            App.Services.CinemaPlayer.SetAudioFilterChain(AudioDspPresets.BuildFilterString(preset, enabled));
            ViewModel.ShowStatus(enabled ? $"Audio EQ: {item.Text}" : "Audio EQ disabled.", "Informational");
        }
    }

    private void Sub1OffsetItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && double.TryParse(item.Tag as string, NumberStyles.Float, CultureInfo.InvariantCulture, out double delta))
        {
            ViewModel.PrimarySubOffsetSeconds = delta == 0 ? 0 : ViewModel.PrimarySubOffsetSeconds + delta;
            ViewModel.ShowStatus($"Sub 1 offset: {ViewModel.PrimarySubOffsetLabel}", "Informational");
        }
    }

    private void Sub2OffsetItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is MenuFlyoutItem item && double.TryParse(item.Tag as string, NumberStyles.Float, CultureInfo.InvariantCulture, out double delta))
        {
            ViewModel.SecondarySubOffsetSeconds = delta == 0 ? 0 : ViewModel.SecondarySubOffsetSeconds + delta;
            ViewModel.ShowStatus($"Sub 2 offset: {ViewModel.SecondarySubOffsetLabel}", "Informational");
        }
    }

    private void AbLoopA_Click(object sender, RoutedEventArgs e) => ViewModel.SetAbLoopA();
    private void AbLoopB_Click(object sender, RoutedEventArgs e) => ViewModel.SetAbLoopB();
    private void AbLoopClear_Click(object sender, RoutedEventArgs e) => ViewModel.ClearAbLoop();

    private void SleepTimerItem_Click(object sender, RoutedEventArgs e)
    {
        _sleepTimer?.Stop();
        _sleepTimer = null;
        ViewModel.SleepAtEndOfItem = false;

        if (sender is not MenuFlyoutItem item || item.Tag is not string tag) return;
        if (tag == "eof")
        {
            ViewModel.SleepAtEndOfItem = true;
            ViewModel.SleepTimerLabel = "EOF";
            ViewModel.ShowStatus(LocalizedStrings.Get("sleepTimer_endOfItem", "Sleep timer set for end of item."), "Informational");
            return;
        }
        if (!int.TryParse(tag, out int minutes) || minutes <= 0)
        {
            ViewModel.SleepTimerLabel = "Off";
            ViewModel.ShowStatus(LocalizedStrings.Get("sleepTimer_cancelled", "Sleep timer off."), "Informational");
            return;
        }
        ViewModel.SleepTimerLabel = $"{minutes}m";
        _sleepTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(minutes) };
        _sleepTimer.Tick += (_, _) =>
        {
            _sleepTimer?.Stop();
            _sleepTimer = null;
            ViewModel.SleepTimerLabel = "Off";
            App.Services.CinemaPlayer.Pause();
            ViewModel.ShowStatus(LocalizedStrings.Get("sleepTimer_cancelled", "Sleep timer paused playback."), "Informational");
        };
        _sleepTimer.Start();
        ViewModel.ShowStatus($"Sleep timer: {minutes} min", "Informational");
    }

    private void CinemaPage_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        var focused = FocusManager.GetFocusedElement(XamlRoot);
        if (focused is TextBox or AutoSuggestBox or ComboBox)
        {
            return;
        }
        bool shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift)
            .HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
        switch (e.Key)
        {
            case VirtualKey.Space:
                if (TryToggleSpacePlayPause()) e.Handled = true;
                break;
            case VirtualKey.Left:
                App.Services.CinemaPlayer.SeekRelative(shift ? -30 : -10);
                e.Handled = true;
                break;
            case VirtualKey.Right:
                App.Services.CinemaPlayer.SeekRelative(shift ? 30 : 10);
                e.Handled = true;
                break;
            case VirtualKey.Up:
                ViewModel.VolumePercent = Math.Min(150, ViewModel.VolumePercent + 5);
                e.Handled = true;
                break;
            case VirtualKey.Down:
                ViewModel.VolumePercent = Math.Max(0, ViewModel.VolumePercent - 5);
                e.Handled = true;
                break;
            case VirtualKey.M:
                ViewModel.ToggleMute();
                e.Handled = true;
                break;
            case (VirtualKey)219: // [
                ViewModel.PlaybackSpeed = Math.Max(0.5, ViewModel.PlaybackSpeed - 0.25);
                SyncSpeedSelector(ViewModel.PlaybackSpeed);
                e.Handled = true;
                break;
            case (VirtualKey)221: // ]
                ViewModel.PlaybackSpeed = Math.Min(3.0, ViewModel.PlaybackSpeed + 0.25);
                SyncSpeedSelector(ViewModel.PlaybackSpeed);
                e.Handled = true;
                break;
            case VirtualKey.A:
                ViewModel.SetAbLoopA();
                e.Handled = true;
                break;
            case VirtualKey.B:
                ViewModel.SetAbLoopB();
                e.Handled = true;
                break;
            case VirtualKey.X:
                ViewModel.ClearAbLoop();
                e.Handled = true;
                break;
            case VirtualKey.F:
            case VirtualKey.F11:
                SetFullscreen(!ViewModel.IsFullscreen);
                e.Handled = true;
                break;
            case VirtualKey.P:
                SetMiniPlayer(!ViewModel.IsMiniPlayer);
                e.Handled = true;
                break;
        }
    }

    private void CinemaVideoSurface_Loaded(object sender, RoutedEventArgs e)
    {
        SyncVideoSurfaceMode();
        UpdateRenderViewportSize();
    }

    private void CinemaVideoSurface_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateRenderViewportSize(e.NewSize.Width, e.NewSize.Height);

    private void SyncVideoSurfaceMode()
    {
        bool useGpu = App.Services.CinemaPlayer.IsGpuRenderActive;
        VideoSwapChainPanel.Visibility = useGpu ? Visibility.Visible : Visibility.Collapsed;
        VideoImage.Visibility = useGpu ? Visibility.Collapsed : Visibility.Visible;
    }

    private IntPtr GetSwapChainPanelNativePtr()
    {
        if (VideoSwapChainPanel is WinRT.IWinRTObject winRtObj && winRtObj.NativeObject is { } nativeObj)
        {
            return nativeObj.ThisPtr;
        }
        return IntPtr.Zero;
    }

    private void AttachOrResizeGpuSurface(double width, double height, double scale)
    {
        var player = App.Services.CinemaPlayer;
        if (!player.IsGpuRenderActive)
        {
            return;
        }
        if (!_gpuSurfaceAttached)
        {
            IntPtr panelPtr = GetSwapChainPanelNativePtr();
            if (panelPtr != IntPtr.Zero && player.AttachSwapChainPanel(panelPtr, width, height, scale))
            {
                _gpuSurfaceAttached = true;
            }
            return;
        }
        player.SetSwapChainSize(width, height, scale);
    }

    private void DetachGpuSurface()
    {
        if (!_gpuSurfaceAttached)
        {
            return;
        }
        _gpuSurfaceAttached = false;
        IntPtr panelPtr = IntPtr.Zero;
        try
        {
            panelPtr = GetSwapChainPanelNativePtr();
        }
        catch
        {
            panelPtr = IntPtr.Zero;
        }
        App.Services.CinemaPlayer.DetachSwapChainPanel(panelPtr);
    }

    private void UpdateRenderViewportSize(double width = 0, double height = 0)
    {
        double w = width > 0 ? width : CinemaVideoSurface.ActualWidth;
        double h = height > 0 ? height : CinemaVideoSurface.ActualHeight;
        if (w <= 0 || h <= 0)
        {
            return;
        }
        double scale = XamlRoot?.RasterizationScale ?? 1.0;
        if (!double.IsFinite(scale) || scale <= 0)
        {
            scale = 1.0;
        }
        var player = App.Services.CinemaPlayer;
        if (player.IsGpuRenderActive)
        {
            AttachOrResizeGpuSurface(w, h, scale);
        }
        else
        {
            player.SetRenderSize(
                (int)Math.Round(w * scale),
                (int)Math.Round(h * scale));
        }
    }

    private void VideoSurface_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        SetFullscreen(!ViewModel.IsFullscreen);
    }

    private void BackToLibraryButton_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel.IsFullscreen)
        {
            SetFullscreen(false);
        }
        WindowHelper.MainWindow?.OpenLocalLibrary();
    }

    private async void OpenMediaButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker
            {
                SuggestedStartLocation = PickerLocationId.VideosLibrary,
            };
            foreach (string ext in LocalLibraryService.AllSupportedMediaExtensions)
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
                ViewModel.LoadMedia(file.Path);
                SyncSubtitleSelectors();
            }
        }
        catch (Exception ex)
        {
            ViewModel.ShowStatus($"Failed to open media picker: {ex.Message}", "Error");
        }
    }

    private async void LoadPrimarySubButton_Click(object sender, RoutedEventArgs e) =>
        await PickSubtitleAsync(isSecondary: false);

    private async void LoadSecondarySubButton_Click(object sender, RoutedEventArgs e) =>
        await PickSubtitleAsync(isSecondary: true);

    private async Task PickSubtitleAsync(bool isSecondary)
    {
        try
        {
            var picker = new FileOpenPicker();
            foreach (string ext in new[] { ".srt", ".vtt", ".ass", ".ssa" })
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
                if (ViewModel.LoadSubtitleFile(file.Path, isSecondary))
                {
                    var opt = ViewModel.SubtitleOptions.FirstOrDefault(
                        o => o.Id.EndsWith(Path.GetFullPath(file.Path), StringComparison.OrdinalIgnoreCase));
                    if (isSecondary)
                    {
                        SecondarySubComboBox.SelectedItem = opt;
                    }
                    else
                    {
                        PrimarySubComboBox.SelectedItem = opt;
                    }
                }
            }
        }
        catch (Exception ex)
        {
            ViewModel.ShowStatus($"Failed to open subtitle picker: {ex.Message}", "Error");
        }
    }

    private void ScreenshotButton_Click(object sender, RoutedEventArgs e) => ViewModel.CaptureScreenshot();
    private void PlayPauseButton_Click(object sender, RoutedEventArgs e) => ViewModel.TogglePlayPause();
    private void PreviousButton_Click(object sender, RoutedEventArgs e) => ViewModel.PlayPrevious();
    private void NextButton_Click(object sender, RoutedEventArgs e) => ViewModel.PlayNext();
    private void MuteButton_Click(object sender, RoutedEventArgs e) => ViewModel.ToggleMute();
    private void FullscreenButton_Click(object sender, RoutedEventArgs e) => SetFullscreen(!ViewModel.IsFullscreen);

    private void SpeedComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSpeedChange)
        {
            return;
        }
        if (SpeedComboBox.SelectedItem is ComboBoxItem item
            && double.TryParse(item.Tag as string, NumberStyles.Float, CultureInfo.InvariantCulture, out double val))
        {
            ViewModel.PlaybackSpeed = val;
        }
    }

    private void AudioTrackComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (AudioTrackComboBox.SelectedItem is MediaTrackInfo track)
        {
            App.Services.CinemaPlayer.SetAudioTrack(track.Id);
        }
    }

    private void PrimarySubComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (PrimarySubComboBox.SelectedItem is SubtitleTrackOption opt)
        {
            ViewModel.SelectPrimarySubtitle(opt);
        }
    }

    private void SecondarySubComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (SecondarySubComboBox.SelectedItem is SubtitleTrackOption opt)
        {
            ViewModel.SelectSecondarySubtitle(opt);
        }
    }

    private void SeekSlider_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        ViewModel.IsScrubbing = true;
    }

    private void SeekSlider_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (ViewModel.IsScrubbing)
        {
            ViewModel.IsScrubbing = false;
            if (ViewModel.HasMediaLoaded)
            {
                App.Services.CinemaPlayer.Seek(SeekSlider.Value);
            }
        }
    }

    private void SeekSlider_ManipulationStarted(object sender, ManipulationStartedRoutedEventArgs e)
    {
        ViewModel.IsScrubbing = true;
    }

    private void SeekSlider_ManipulationCompleted(object sender, ManipulationCompletedRoutedEventArgs e)
    {
        ViewModel.IsScrubbing = false;
        if (ViewModel.HasMediaLoaded)
        {
            App.Services.CinemaPlayer.Seek(SeekSlider.Value);
        }
    }

    private void SeekSlider_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        if (ViewModel.IsScrubbing)
        {
            ViewModel.IsScrubbing = false;
            if (ViewModel.HasMediaLoaded)
            {
                App.Services.CinemaPlayer.Seek(SeekSlider.Value);
            }
        }
    }

    private void SeekSlider_ValueChanged(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (_suppressSeekChange || !ViewModel.HasMediaLoaded)
        {
            return;
        }
        // During active thumb drag, preview timestamp smoothly and commit seek strictly on release.
        if (ViewModel.IsScrubbing)
        {
            ViewModel.PositionSeconds = e.NewValue;
            return;
        }
        if (Math.Abs(e.NewValue - e.OldValue) >= 0.05)
        {
            App.Services.CinemaPlayer.Seek(e.NewValue);
        }
    }

    public void FocusSearch() { }
    public void RefreshContent() => ViewModel.RefreshTracks();
    public bool TryNavigateBack() => false;
    public bool TryNavigateForward() => false;

    public void HandleEscape()
    {
        if (ViewModel.IsFullscreen)
        {
            SetFullscreen(false);
        }
        else if (ViewModel.IsStatusOpen)
        {
            ViewModel.IsStatusOpen = false;
        }
    }
}
