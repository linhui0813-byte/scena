using System.Collections.Concurrent;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Microsoft.Web.WebView2.Core;
using Scena.Windows.Models;
using Scena.Windows.Services;

namespace Scena.Windows.Views;

public sealed record WebChannelNavArgs(ChannelInfo Channel, string? InitialUrl);

public sealed partial class WebChannelStagePage : Page, IStagePageActions
{
    private static readonly ConcurrentDictionary<string, Task<CoreWebView2Environment>> EnvCache = new(StringComparer.OrdinalIgnoreCase);

    private ChannelInfo? _channel;
    private CoreWebView2Environment? _activeEnv;
    private string? _activeProfileDir;
    private WebChannelProfileMode _activeProfileMode = WebChannelProfileMode.SharedDefault;
    private string? _activeRegionId;
    private string? _lastRequestedUrl;
    private string? _pendingBlockedUrl;
    private string? _pendingBlockedHost;
    private bool _suppressRegionSelection;
    private bool _initialized;
    private bool _isActive;
    private bool _tornDown;
    private bool _needsReinitOnRetry;
    private long _navigationSequence;
    private string _lastObservedSource = string.Empty;
    private readonly string _pageInstanceId = Guid.NewGuid().ToString("N")[..8];
    private readonly List<AuthPopupWindow> _authPopups = [];
    private WebView2 _channelWebView;

    public ChannelInfo? ActiveChannel => _channel;
    public bool CanGoBack => _initialized && !_tornDown && _channelWebView.CoreWebView2?.CanGoBack == true;

    public WebChannelStagePage()
    {
        InitializeComponent();
        _channelWebView = ChannelWebView;
        LegacyProfileInfoBar.Title = LocalizedStrings.Get("webChannel_profileSharedDefault", "Shared SSO Profile");
        RuntimeInfoBar.Title = LocalizedStrings.Get("webChannel_webview2Required", "WebView2 Runtime Required");
        RecoveryInfoBar.Title = LocalizedStrings.Get("webChannel_pageFailedTitle", "Page Failed to Load");
        BlockedHostInfoBar.Title = LocalizedStrings.Get("webChannel_navHeldTitle", "Navigation Held by Channel Allowlist");
        AllowHostButton.Content = LocalizedStrings.Get("webChannel_allowHost", "Allow Host");
        OpenBlockedExternalButton.Content = LocalizedStrings.Get("webChannel_openInBrowser", "Open in Browser");
        RetryButton.Content = LocalizedStrings.Get("wall_tile_retry", "Retry");
        ToolTipService.SetToolTip(BackButton, LocalizedStrings.Get("tray_backShortcut", "Back (Alt+Left)"));
        ToolTipService.SetToolTip(ForwardButton, LocalizedStrings.Get("tray_forwardShortcut", "Forward (Alt+Right)"));
        ToolTipService.SetToolTip(ReloadButton, LocalizedStrings.Get("tray_reloadShortcut", "Reload (F5)"));
        ToolTipService.SetToolTip(HomeButton, LocalizedStrings.Get("webChannel_home", "Home"));
        ToolTipService.SetToolTip(SignOutButton, LocalizedStrings.Get("webChannel_signOut", "Sign Out / Clear Session"));
        ToolTipService.SetToolTip(OpenExternalButton, LocalizedStrings.Get("webChannel_openInBrowser", "Open in System Browser"));
        ToolTipService.SetToolTip(MoreOptionsButton, LocalizedStrings.Get("webChannel_more", "Channel Actions"));
    }

    private WebView2 RecreateChannelWebView()
    {
        try
        {
            if (_channelWebView.CoreWebView2 is { } oldCore)
            {
                DetachHandlers(oldCore);
            }
        }
        catch { }
        try
        {
            _channelWebView.Close();
        }
        catch { }
        WebViewHost.Children.Remove(_channelWebView);

        var fresh = new WebView2
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(fresh, "ChannelWebView2");
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(fresh, "Web channel stage");
        WebViewHost.Children.Add(fresh);
        _channelWebView = fresh;
        return fresh;
    }

    public static async Task<(bool Ok, string Message)> ResetSharedProfileAsync(AppPreferencesStore prefs)
    {
        string defaultDir = Path.Combine(prefs.WebChannelsRootPath, WebChannelPolicyService.SharedDefaultProfileFolder);
        string normalized = NormalizePathKey(defaultDir);

        // If an environment is live in this process, clear browsing data directly via a transient WebView2.
        if (EnvCache.TryGetValue(normalized, out var envTask))
        {
            try
            {
                var env = await envTask;
                var probe = new WebView2();
                await probe.EnsureCoreWebView2Async(env);
                try
                {
                    await probe.CoreWebView2.Profile.ClearBrowsingDataAsync(
                        CoreWebView2BrowsingDataKinds.AllDomStorage
                        | CoreWebView2BrowsingDataKinds.Cookies
                        | CoreWebView2BrowsingDataKinds.CacheStorage
                        | CoreWebView2BrowsingDataKinds.DiskCache
                        | CoreWebView2BrowsingDataKinds.IndexedDb
                        | CoreWebView2BrowsingDataKinds.LocalStorage
                        | CoreWebView2BrowsingDataKinds.ServiceWorkers);
                    return (true, LocalizedStrings.Get(
                        "settings_resetSharedProfileDone",
                        "Shared profile reset. Default channels will ask to sign in again."));
                }
                finally
                {
                    probe.Close();
                }
            }
            catch (Exception ex)
            {
                return (false, $"Failed to clear live shared profile: {ex.Message}");
            }
        }

        // Otherwise delete the idle Default profile directory cleanly on disk.
        try
        {
            if (Directory.Exists(defaultDir))
            {
                Directory.Delete(defaultDir, recursive: true);
            }
            return (true, LocalizedStrings.Get(
                "settings_resetSharedProfileDone",
                "Shared profile reset. Default channels will ask to sign in again."));
        }
        catch (Exception ex)
        {
            return (false, $"Could not reset shared profile folder: {ex.Message}. Close active web channels and retry.");
        }
    }

    private static string NormalizePathKey(string path) =>
        Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).ToLowerInvariant();

    private static Task<CoreWebView2Environment> GetOrCreateEnvironmentAsync(string userDataDir)
    {
        Directory.CreateDirectory(userDataDir);
        string key = NormalizePathKey(userDataDir);
        return EnvCache.GetOrAdd(key, _ =>
            CoreWebView2Environment.CreateWithOptionsAsync(
                browserExecutableFolder: null,
                userDataFolder: userDataDir,
                options: new CoreWebView2EnvironmentOptions()).AsTask());
    }

    private static void InvalidateCachedEnvironment(string? userDataDir)
    {
        if (string.IsNullOrWhiteSpace(userDataDir))
        {
            return;
        }
        EnvCache.TryRemove(NormalizePathKey(userDataDir), out _);
    }

    private static CoreWebView2PreferredColorScheme MapPreferredColorScheme(string? theme) =>
        theme?.Trim().ToLowerInvariant() switch
        {
            "light" => CoreWebView2PreferredColorScheme.Light,
            "system" => CoreWebView2PreferredColorScheme.Auto,
            _ => CoreWebView2PreferredColorScheme.Dark,
        };

    public void ApplyTheme(string theme)
    {
        var scheme = MapPreferredColorScheme(theme);
        if (_initialized && !_tornDown && _channelWebView.CoreWebView2?.Profile is { } profile)
        {
            try
            {
                profile.PreferredColorScheme = scheme;
            }
            catch
            {
                // Ignore if profile is closing.
            }
        }
        foreach (var popup in _authPopups.ToList())
        {
            popup.ApplyColorScheme(scheme);
        }
    }

    protected override async void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        _isActive = true;
        _tornDown = false;
        if (e.Parameter is not WebChannelNavArgs navArgs)
        {
            return;
        }

        _channel = navArgs.Channel;
        if (!App.Services.ChannelsState.IsChannelEnabled(_channel.PluginId))
        {
            ShowRuntimeMissing($"Channel '{_channel.Name}' is disabled. Enable it in Settings → Channels to open it.");
            RegionComboBox.Visibility = Visibility.Collapsed;
            SignOutButton.IsEnabled = false;
            return;
        }

        _activeRegionId = App.Services.Preferences.GetSelectedRegion(
            _channel.PluginId,
            _channel.Descriptor.DefaultRegionID);

        bool isSecret = App.Services.ChannelsState.IsChannelSecret(_channel.PluginId);
        bool isIsolated = App.Services.Preferences.IsChannelIsolated(_channel.PluginId);
        _activeProfileMode = WebChannelPolicyService.ResolveProfileMode(isSecret, isIsolated);
        IsolationBadgeTextBlock.Text = WebChannelPolicyService.FormatProfileBadge(_channel, isSecret, isIsolated);

        MaybeShowLegacyProfileNotice();
        ConfigureRegionPicker(_channel);

        string targetUrl = !string.IsNullOrWhiteSpace(navArgs.InitialUrl)
            ? navArgs.InitialUrl!
            : GetEffectiveHomeUrl(_channel, _activeRegionId);
        _lastRequestedUrl = targetUrl;
        AddressTextBlock.Text = targetUrl;

        await InitializeWebViewAsync(_channel, targetUrl);
    }

    private void MaybeShowLegacyProfileNotice()
    {
        if (App.Services.Preferences.Current.LegacyProfileNoticeDismissed)
        {
            LegacyProfileInfoBar.IsOpen = false;
            return;
        }
        var isolatedSet = new HashSet<string>(
            App.Services.Preferences.Current.IsolatedProfilePluginIds,
            StringComparer.OrdinalIgnoreCase);
        bool hasLegacy = WebChannelPolicyService.DetectLegacyPerChannelProfiles(
            App.Services.Preferences.WebChannelsRootPath,
            App.Services.Channels.Channels,
            isolatedSet);
        if (hasLegacy)
        {
            LegacyProfileInfoBar.Message = LocalizedStrings.Get(
                "settings_legacyProfilesNotice",
                "Legacy per-channel profiles were detected. Default channels now share one SSO profile, so a one-time sign-in may be needed.");
            LegacyProfileInfoBar.IsOpen = true;
        }
    }

    private void LegacyProfileInfoBar_Closed(InfoBar sender, InfoBarClosedEventArgs args)
    {
        if (args.Reason == InfoBarCloseReason.CloseButton)
        {
            if (!App.Services.Preferences.Update(p => p.LegacyProfileNoticeDismissed = true))
            {
                LegacyProfileInfoBar.IsOpen = true;
                WindowHelper.MainWindow?.ShowNotice("Could not save migration notice dismissal. Preferences may be locked or corrupt.");
            }
        }
    }

    protected override void OnNavigatingFrom(NavigatingCancelEventArgs e)
    {
        base.OnNavigatingFrom(e);
        TeardownWebView();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        TeardownWebView();
    }

    private void TeardownWebView()
    {
        if (_tornDown)
        {
            return;
        }
        _tornDown = true;
        _isActive = false;

        App.Services.Playback.UnregisterSource(PlaybackSourceKind.WebChannel);
        CloseAllAuthPopups();

        try
        {
            if (_initialized && _channelWebView.CoreWebView2 is { } core)
            {
                DetachHandlers(core);
                // Best-effort pause any playing media elements before terminating the controller/process.
                try
                {
                    _ = core.ExecuteScriptAsync("document.querySelectorAll('video,audio').forEach(el => { try { el.pause(); el.muted = true; } catch (_) {} });");
                }
                catch
                {
                    // Ignore script race during close.
                }
                try
                {
                    core.Stop();
                }
                catch
                {
                    // Ignore stop race during close.
                }
            }
        }
        catch
        {
            // Ignore errors querying CoreWebView2 during teardown.
        }

        _initialized = false;
        _activeEnv = null;

        try
        {
            // WinUI 3 WebView2.Close() tears down the controller and releases the page renderer process & audio.
            _channelWebView.Close();
        }
        catch
        {
            // Ignore if WebView2 was never initialized or already closed.
        }
    }

    private void CloseAllAuthPopups()
    {
        foreach (var popup in _authPopups.ToList())
        {
            popup.SafeClose();
        }
        _authPopups.Clear();
    }

    private void RegisterPlaybackSource()
    {
        App.Services.Playback.RegisterSource(new PlaybackSourceRegistration(
            PlaybackSourceKind.WebChannel,
            pauseOrStop: () => DispatcherQueue.TryEnqueue(() =>
            {
                if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { } core)
                {
                    _ = core.ExecuteScriptAsync("document.querySelectorAll('video,audio').forEach(el => { try { el.pause(); } catch (_) {} });");
                }
            }),
            play: () => DispatcherQueue.TryEnqueue(() =>
            {
                if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { } core)
                {
                    _ = core.ExecuteScriptAsync("(() => { const els = Array.from(document.querySelectorAll('video,audio')); const target = els.find(el => el.readyState > 0) || els[0]; if (target) target.play().catch(()=>{}); })();");
                }
            }),
            togglePlayPause: () => DispatcherQueue.TryEnqueue(() =>
            {
                if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { } core)
                {
                    _ = core.ExecuteScriptAsync("(() => { const els = Array.from(document.querySelectorAll('video,audio')); const playing = els.filter(el => !el.paused && !el.ended); if (playing.length) { playing.forEach(el => { try { el.pause(); } catch (_) {} }); } else { const t = els.find(el => el.readyState > 0) || els[0]; if (t) t.play().catch(()=>{}); } })();");
                }
            })));
    }

    private void ConfigureRegionPicker(ChannelInfo channel)
    {
        _suppressRegionSelection = true;
        RegionComboBox.Items.Clear();
        if (channel.Descriptor.RegionPresets.Count > 0)
        {
            RegionComboBox.Visibility = Visibility.Visible;
            int selectedIdx = 0;
            for (int i = 0; i < channel.Descriptor.RegionPresets.Count; i++)
            {
                var preset = channel.Descriptor.RegionPresets[i];
                RegionComboBox.Items.Add(new ComboBoxItem { Content = preset.Label, Tag = preset.Id });
                if (string.Equals(preset.Id, _activeRegionId, StringComparison.OrdinalIgnoreCase))
                {
                    selectedIdx = i;
                }
            }
            RegionComboBox.SelectedIndex = selectedIdx;
        }
        else
        {
            RegionComboBox.Visibility = Visibility.Collapsed;
        }
        _suppressRegionSelection = false;
    }

    private async Task InitializeWebViewAsync(ChannelInfo channel, string initialUrl)
    {
        if (!App.Services.Kernel.IsAvailable)
        {
            ShowRuntimeMissing(
                App.Services.Kernel.UnavailableReason
                ?? "Native Rust core DLL (spina_kernel.dll) is unavailable. Channel navigation is disabled (fail-closed) until the kernel loads.");
            return;
        }

        try
        {
            string browserVersion = CoreWebView2Environment.GetAvailableBrowserVersionString();
            if (string.IsNullOrWhiteSpace(browserVersion))
            {
                ShowRuntimeMissing("Microsoft Edge WebView2 Runtime is not installed on this machine.");
                return;
            }
        }
        catch (Exception ex)
        {
            ShowRuntimeMissing($"Microsoft Edge WebView2 Runtime is unavailable: {ex.Message}");
            return;
        }

        bool isExplicitInitialUrl = !string.Equals(initialUrl, GetEffectiveHomeUrl(channel, _activeRegionId), StringComparison.OrdinalIgnoreCase);

        try
        {
            RuntimeInfoBar.IsOpen = false;
            RecoveryInfoBar.IsOpen = false;
            _needsReinitOnRetry = false;
            _channelWebView.Visibility = Visibility.Visible;
            LoadingRing.IsActive = true;
            RegionComboBox.IsEnabled = false;
            SignOutButton.IsEnabled = false;

            bool isSecret = App.Services.ChannelsState.IsChannelSecret(channel.PluginId);
            bool isIsolated = App.Services.Preferences.IsChannelIsolated(channel.PluginId);
            _activeProfileMode = WebChannelPolicyService.ResolveProfileMode(isSecret, isIsolated);
            string storeFolder = WebChannelPolicyService.ResolveProfileFolder(channel, isSecret, isIsolated);
            string userDataDir = Path.Combine(App.Services.Preferences.WebChannelsRootPath, storeFolder);
            _activeProfileDir = userDataDir;

            CoreWebView2Environment env;
            try
            {
                env = await GetOrCreateEnvironmentAsync(userDataDir);
            }
            catch
            {
                InvalidateCachedEnvironment(userDataDir);
                throw;
            }
            if (!_isActive || _tornDown)
            {
                return;
            }
            _activeEnv = env;

            var webView = _channelWebView;
            await webView.EnsureCoreWebView2Async(env);
            if (!_isActive || _tornDown)
            {
                try { webView.Close(); } catch { }
                return;
            }
            var core = webView.CoreWebView2;

            DetachHandlers(core);
            core.NavigationStarting += Core_NavigationStarting;
            core.NavigationCompleted += Core_NavigationCompleted;
            core.NewWindowRequested += Core_NewWindowRequested;
            core.WebMessageReceived += Core_WebMessageReceived;
            core.SourceChanged += Core_SourceChanged;
            core.HistoryChanged += Core_HistoryChanged;
            core.ProcessFailed += Core_ProcessFailed;

            // Sync WebView2 dark/light/system preference live with effective window theme (including deep-link override).
            if (core.Profile is { } profile)
            {
                string effectiveTheme = WindowHelper.MainWindow?.ActiveTheme ?? App.Services.Preferences.Current.Theme;
                profile.PreferredColorScheme = MapPreferredColorScheme(effectiveTheme);
            }

            if (!string.IsNullOrWhiteSpace(channel.Descriptor.UserAgent))
            {
                core.Settings.UserAgent = channel.Descriptor.UserAgent;
            }

            await core.AddScriptToExecuteOnDocumentCreatedAsync(BuildMediaBridgeScript(channel));
            await InjectChannelCustomAssetsAsync(core, channel);
            if (!_isActive || _tornDown)
            {
                DetachHandlers(core);
                try { webView.Close(); } catch { }
                return;
            }
            _initialized = true;
            RegisterPlaybackSource();

            string effectiveUrl = isExplicitInitialUrl
                ? initialUrl
                : GetEffectiveHomeUrl(channel, _activeRegionId);
            _lastRequestedUrl = effectiveUrl;
            AddressTextBlock.Text = effectiveUrl;

            if (Uri.TryCreate(effectiveUrl, UriKind.Absolute, out var uri))
            {
                core.Navigate(uri.ToString());
            }
        }
        catch (Exception ex)
        {
            ShowRuntimeMissing($"Failed to initialize WebView2 session: {ex.Message}");
        }
        finally
        {
            RegionComboBox.IsEnabled = _initialized;
            SignOutButton.IsEnabled = _initialized;
            LoadingRing.IsActive = false;
        }
    }

    private void ShowRuntimeMissing(string message)
    {
        RuntimeInfoBar.Message = message;
        RuntimeInfoBar.IsOpen = true;
        _channelWebView.Visibility = Visibility.Collapsed;
    }

    private void ShowRecoveryBanner(string title, string message, bool requiresReinit)
    {
        _needsReinitOnRetry = requiresReinit;
        RecoveryInfoBar.Title = title;
        RecoveryInfoBar.Message = message;
        RecoveryInfoBar.IsOpen = true;
        LoadingRing.IsActive = false;
    }

    private void DetachHandlers(CoreWebView2 core)
    {
        core.NavigationStarting -= Core_NavigationStarting;
        core.NavigationCompleted -= Core_NavigationCompleted;
        core.NewWindowRequested -= Core_NewWindowRequested;
        core.WebMessageReceived -= Core_WebMessageReceived;
        core.SourceChanged -= Core_SourceChanged;
        core.HistoryChanged -= Core_HistoryChanged;
        core.ProcessFailed -= Core_ProcessFailed;
    }

    private void Core_ProcessFailed(CoreWebView2 sender, CoreWebView2ProcessFailedEventArgs args)
    {
        if (!_isActive || _tornDown)
        {
            return;
        }
        bool browserDied = args.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited;
        if (browserDied)
        {
            InvalidateCachedEnvironment(_activeProfileDir);
        }
        string detail = args.ProcessFailedKind switch
        {
            CoreWebView2ProcessFailedKind.BrowserProcessExited => "The WebView2 browser process exited unexpectedly.",
            CoreWebView2ProcessFailedKind.RenderProcessExited => "This channel tab stopped unexpectedly.",
            CoreWebView2ProcessFailedKind.RenderProcessUnresponsive => "This channel tab stopped responding.",
            _ => $"WebView2 process issue ({args.ProcessFailedKind}).",
        };
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_isActive || _tornDown)
            {
                return;
            }
            ShowRecoveryBanner("Channel Process Interrupted", detail, requiresReinit: browserDied);
        });
    }

    private bool TryRouteCrossPlugin(string url)
    {
        if (_channel is null)
        {
            return false;
        }
        var target = WebChannelPolicyService.FindCrossPluginTarget(
            url,
            _channel.PluginId,
            App.Services.Channels.Channels,
            App.Services.ChannelsState.IsChannelEnabled,
            App.Services.ChannelsState.IsChannelSecret);
        if (target is null)
        {
            return false;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            WindowHelper.MainWindow?.OpenChannelByPluginIdOrUrl(target.PluginId, url);
            WindowHelper.MainWindow?.ShowNotice(
                LocalizedStrings.Format("webChannel_openedInFormat", "Opened in {0}", target.Name));
        });
        return true;
    }

    private void Core_NavigationStarting(CoreWebView2 sender, CoreWebView2NavigationStartingEventArgs args)
    {
        if (!_isActive || _tornDown || _channel is null)
        {
            args.Cancel = true;
            return;
        }

        if (!App.Services.Kernel.IsAvailable)
        {
            args.Cancel = true;
            ShowBlockedNavigation(
                args.Uri,
                new NavigationDecisionResult
                {
                    Decision = "block",
                    Reason = "Blocked navigation (fail-closed): native Rust core DLL is unavailable.",
                });
            return;
        }

        var extraHosts = App.Services.ChannelsState.GetExtraAllowedHosts(_channel.PluginId);
        var decision = App.Services.Kernel.DecideNavigation(
            args.Uri,
            _channel.Descriptor,
            _activeRegionId,
            isMainFrame: true,
            allowCommonAuthHosts: true,
            extraAllowedHosts: extraHosts);

        if (!decision.IsAllowed)
        {
            // Cross-plugin link routing (e.g., Mini4K -> IMDb) before blocking banner.
            if (TryRouteCrossPlugin(args.Uri))
            {
                args.Cancel = true;
                return;
            }
            args.Cancel = true;
            ShowBlockedNavigation(args.Uri, decision);
            return;
        }

        Interlocked.Increment(ref _navigationSequence);
        _lastRequestedUrl = args.Uri;
        BlockedHostInfoBar.IsOpen = false;
        RecoveryInfoBar.IsOpen = false;
        LoadingRing.IsActive = true;
        AddressTextBlock.Text = args.Uri;
    }

    private async void Core_NewWindowRequested(CoreWebView2 sender, CoreWebView2NewWindowRequestedEventArgs args)
    {
        if (_channel is null || !_isActive || _tornDown)
        {
            args.Handled = true;
            return;
        }

        if (!App.Services.Kernel.IsAvailable)
        {
            args.Handled = true;
            ShowBlockedNavigation(
                args.Uri,
                new NavigationDecisionResult
                {
                    Decision = "block",
                    Reason = "Blocked popup navigation (fail-closed): native Rust core DLL is unavailable.",
                });
            return;
        }

        var extraHosts = App.Services.ChannelsState.GetExtraAllowedHosts(_channel.PluginId);
        var decision = string.Equals(args.Uri, "about:blank", StringComparison.OrdinalIgnoreCase)
            ? new NavigationDecisionResult { Decision = "allow" }
            : App.Services.Kernel.DecideNavigation(
                args.Uri,
                _channel.Descriptor,
                _activeRegionId,
                isMainFrame: true,
                allowCommonAuthHosts: true,
                extraAllowedHosts: extraHosts);

        // Strictly admit about:blank bootstrap, kernel-allowed hosts, or exact approved identity providers.
        // Never allow prefix heuristics (like open.*) to override a rejected kernel decision.
        if (!WebChannelPolicyService.CanOpenPopup(args.Uri, decision.IsAllowed))
        {
            args.Handled = true;
            if (TryRouteCrossPlugin(args.Uri))
            {
                return;
            }
            ShowBlockedNavigation(args.Uri, decision);
            return;
        }

        if (_activeEnv is null)
        {
            args.Handled = true;
            ShowRecoveryBanner("Popup Unavailable", "WebView2 environment is not ready to open the sign-in window.", requiresReinit: true);
            return;
        }

        // Open a real child WebView2 window using the same environment/profile so window.opener and postMessage work.
        using var deferral = args.GetDeferral();
        try
        {
            string effectiveTheme = WindowHelper.MainWindow?.ActiveTheme ?? App.Services.Preferences.Current.Theme;
            var popup = new AuthPopupWindow(
                _channel,
                _activeEnv,
                _activeRegionId,
                MapPreferredColorScheme(effectiveTheme),
                sender.Settings.UserAgent,
                onBlocked: (blockedUrl, blockedDecision) => DispatcherQueue.TryEnqueue(() =>
                {
                    if (_isActive && !_tornDown)
                    {
                        ShowBlockedNavigation(blockedUrl, blockedDecision);
                    }
                }),
                onCrossPluginRoute: TryRouteCrossPlugin,
                onClosed: closedPopup => _authPopups.Remove(closedPopup));

            _authPopups.Add(popup);
            var popupCore = await popup.InitializeAsync();
            if (!_isActive || _tornDown || popupCore is null)
            {
                _authPopups.Remove(popup);
                popup.SafeClose();
                args.Handled = true;
                return;
            }
            popup.Activate();
            args.NewWindow = popupCore;
            args.Handled = true;
        }
        catch (Exception ex)
        {
            args.Handled = true;
            ShowRecoveryBanner("Sign-In Window Failed", $"Could not open popup window: {ex.Message}", requiresReinit: false);
        }
    }

    private static bool IsHttpsUrl(string? url) =>
        !string.IsNullOrWhiteSpace(url)
        && Uri.TryCreate(url, UriKind.Absolute, out var uri)
        && string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase);

    private void ShowBlockedNavigation(string url, NavigationDecisionResult decision)
    {
        _pendingBlockedUrl = url;
        bool isHttpsExternal = decision.ShouldOpenExternally && IsHttpsUrl(url);
        _pendingBlockedHost = isHttpsExternal && Uri.TryCreate(url, UriKind.Absolute, out var uri)
            ? uri.Host
            : null;

        AllowHostButton.Visibility = isHttpsExternal && !string.IsNullOrEmpty(_pendingBlockedHost)
            ? Visibility.Visible
            : Visibility.Collapsed;
        OpenBlockedExternalButton.Visibility = isHttpsExternal
            ? Visibility.Visible
            : Visibility.Collapsed;
        OpenBlockedExternalButton.IsEnabled = isHttpsExternal;

        BlockedHostInfoBar.Message = isHttpsExternal
            ? (LocalizedStrings.IsChinese
                ? $"域名“{_pendingBlockedHost ?? url}”不在 {_channel?.Name} 的允许列表中。"
                : $"Host '{_pendingBlockedHost ?? url}' is outside {_channel?.Name}'s allowlist.")
            : (decision.Reason ?? LocalizedStrings.Format("webChannel_blockedPopupFormat", "Blocked navigation to {0}", url));
        BlockedHostInfoBar.IsOpen = true;
    }

    private void Core_NavigationCompleted(CoreWebView2 sender, CoreWebView2NavigationCompletedEventArgs args)
    {
        if (!_isActive || _tornDown)
        {
            return;
        }
        LoadingRing.IsActive = false;
        _lastObservedSource = sender.Source ?? string.Empty;
        AddressTextBlock.Text = _lastObservedSource;
        UpdateNavButtons();

        if (args.IsSuccess)
        {
            RecoveryInfoBar.IsOpen = false;
            UpdateImdbOverlayBadge(_lastObservedSource);
            _ = sender.ExecuteScriptAsync("window.__scenaMedia && window.__scenaMedia.report();");
            return;
        }

        // Skip strictly OperationCanceled from redirects or explicit Stop(). Surface ConnectionAborted with Retry.
        if (args.WebErrorStatus == CoreWebView2WebErrorStatus.OperationCanceled)
        {
            return;
        }

        ShowRecoveryBanner(
            LocalizedStrings.Get("webChannel_pageFailedTitle", "Page Failed to Load"),
            LocalizedStrings.IsChinese
                ? $"无法加载 {_channel?.Name ?? "频道"}（{args.WebErrorStatus}）。"
                : $"Could not load {_channel?.Name ?? "channel"} ({args.WebErrorStatus}).",
            requiresReinit: false);
    }

    private void Core_SourceChanged(CoreWebView2 sender, CoreWebView2SourceChangedEventArgs args)
    {
        if (!_isActive || _tornDown)
        {
            return;
        }
        string current = sender.Source ?? string.Empty;
        if (!string.Equals(current, _lastObservedSource, StringComparison.Ordinal))
        {
            _lastObservedSource = current;
            AddressTextBlock.Text = current;
            Interlocked.Increment(ref _navigationSequence);
            _ = sender.ExecuteScriptAsync("window.__scenaMedia && window.__scenaMedia.report();");
        }
        UpdateNavButtons();
    }

    private void Core_HistoryChanged(CoreWebView2 sender, object args)
    {
        if (!_isActive || _tornDown)
        {
            return;
        }
        UpdateNavButtons();
        string current = sender.Source ?? string.Empty;
        if (!string.Equals(current, _lastObservedSource, StringComparison.Ordinal))
        {
            _lastObservedSource = current;
            AddressTextBlock.Text = current;
            Interlocked.Increment(ref _navigationSequence);
            _ = sender.ExecuteScriptAsync("window.__scenaMedia && window.__scenaMedia.report();");
        }
    }

    private static bool OriginsMatch(Uri a, Uri b) =>
        string.Equals(a.Scheme, b.Scheme, StringComparison.OrdinalIgnoreCase)
        && string.Equals(a.Host, b.Host, StringComparison.OrdinalIgnoreCase)
        && a.Port == b.Port;

    private void Core_WebMessageReceived(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (!_isActive || _tornDown || _channel is null || !App.Services.Kernel.IsAvailable)
        {
            return;
        }

        try
        {
            if (!Uri.TryCreate(args.Source, UriKind.Absolute, out var sourceUri)
                || !string.Equals(sourceUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            var extraHosts = App.Services.ChannelsState.GetExtraAllowedHosts(_channel.PluginId);
            var sourceDecision = App.Services.Kernel.DecideNavigation(
                sourceUri.ToString(),
                _channel.Descriptor,
                _activeRegionId,
                isMainFrame: true,
                allowCommonAuthHosts: true,
                extraAllowedHosts: extraHosts);
            if (!sourceDecision.IsAllowed)
            {
                return;
            }

            string raw = args.TryGetWebMessageAsString();
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            string reportedUrl = root.TryGetProperty("url", out var u) ? u.GetString() ?? string.Empty : string.Empty;
            string pageTitle = root.TryGetProperty("pageTitle", out var t) ? t.GetString() ?? string.Empty : string.Empty;
            string? subtitle = root.TryGetProperty("subtitle", out var s) ? s.GetString() : null;
            string? ogImage = root.TryGetProperty("ogImageURL", out var og) ? og.GetString() : null;
            string? strategy = root.TryGetProperty("artworkStrategy", out var st) ? st.GetString() : null;

            if (!Uri.TryCreate(reportedUrl, UriKind.Absolute, out var reportedUri) || !OriginsMatch(sourceUri, reportedUri))
            {
                return;
            }

            string url = reportedUri.ToString();
            var parsed = App.Services.Kernel.ParseWatchURL(url, pageTitle, ogImage, _channel.Descriptor, subtitle, strategy);

            bool hasIsPlaying = root.TryGetProperty("isPlaying", out var ip);
            bool isPlayingTrue = hasIsPlaying && ip.ValueKind == JsonValueKind.True;
            bool isPlayingFalse = hasIsPlaying && ip.ValueKind == JsonValueKind.False;

            ResolvedCoverResult? cover = (parsed is not null || isPlayingTrue)
                ? App.Services.Kernel.ResolveCover(
                    _channel.Descriptor,
                    url,
                    _channel.Descriptor.RecentlyEnjoyed?.RefererPolicy ?? "none",
                    _activeRegionId)
                : null;

            string? chosenArtwork = cover?.TemplateCoverURL
                ?? parsed?.ArtworkURL
                ?? (parsed is null && IsHttpsUrl(ogImage) ? ogImage : null);

            if (isPlayingTrue)
            {
                string mediaTitle = parsed?.Title ?? (string.IsNullOrWhiteSpace(pageTitle) ? _channel.Name : pageTitle);
                App.Services.Playback.ActivateSource(
                    PlaybackSourceKind.WebChannel,
                    mediaTitle,
                    _channel.Name,
                    chosenArtwork,
                    isPlaying: true);
            }
            else if (isPlayingFalse)
            {
                App.Services.Playback.ReportPaused(PlaybackSourceKind.WebChannel);
            }

            if (parsed is null || cover is null)
            {
                return;
            }

            string? chosenProv = cover.TemplateCoverURL is not null
                ? "url_template"
                : strategy;

            if (_channel.DrmProtected || !cover.AllowsWebViewSnapshot)
            {
                // Suppress disallowed/snapshot artwork on DRM-protected channels unless backed by
                // an approved HTTPS metadata source (URL template, JSON-LD, MediaSession, or og:image).
                bool isSafeMetadataSource = chosenProv is "url_template" or "json_ld" or "og_image" or "media_session" or "official_poster";
                if (!isSafeMetadataSource || !IsHttpsUrl(chosenArtwork))
                {
                    chosenArtwork = null;
                    chosenProv = null;
                }
            }

            string navKey = root.TryGetProperty("navKey", out var nk) && nk.GetString() is { Length: > 0 } jsNav
                ? $"{_pageInstanceId}:nav-{Interlocked.Read(ref _navigationSequence)}-{jsNav}"
                : $"{_pageInstanceId}:nav-{Interlocked.Read(ref _navigationSequence)}";

            App.Services.WatchHistory.RecordWebChannelVisit(_channel, parsed, chosenArtwork, chosenProv, navKey);
        }
        catch
        {
            // Ignore malformed page bridge messages.
        }
    }

    private void ChannelMenuFlyout_Opening(object sender, object e)
    {
        if (_channel is null) return;
        bool pinned = App.Services.ChannelsState.IsChannelPinned(_channel.PluginId);
        bool secret = App.Services.ChannelsState.IsChannelSecret(_channel.PluginId);
        MenuPinItem.Text = pinned
            ? LocalizedStrings.Get("webChannel_unpin", "Unpin from Sidebar")
            : LocalizedStrings.Get("webChannel_pin", "Pin to Sidebar");
        MenuSecretItem.Text = secret
            ? LocalizedStrings.Get("settings_secretHide", "Remove Secret Mark")
            : LocalizedStrings.Get("settings_secretChannel", "Mark as Secret");
        MenuClearSessionItem.Text = LocalizedStrings.Get("webChannel_signOutConfirmAction", "Clear Session Data…");
        MenuOpenExternalItem.Text = LocalizedStrings.Get("webChannel_openInBrowser", "Open in Browser");
    }

    private void MenuPinItem_Click(object sender, RoutedEventArgs e)
    {
        if (_channel is null) return;
        bool next = !App.Services.ChannelsState.IsChannelPinned(_channel.PluginId);
        App.Services.ChannelsState.SetChannelPinned(_channel.PluginId, next);
        WindowHelper.MainWindow?.OnCatalogChanged();
    }

    private void MenuSecretItem_Click(object sender, RoutedEventArgs e)
    {
        if (_channel is null) return;
        bool next = !App.Services.ChannelsState.IsChannelSecret(_channel.PluginId);
        App.Services.ChannelsState.SetChannelSecret(_channel.PluginId, next);
        IsolationBadgeTextBlock.Text = WebChannelPolicyService.FormatProfileBadge(
            _channel,
            next,
            App.Services.Preferences.IsChannelIsolated(_channel.PluginId));
        WindowHelper.MainWindow?.OnCatalogChanged();
    }

    private void UpdateImdbOverlayBadge(string url)
    {
        if (string.IsNullOrWhiteSpace(url))
        {
            ImdbOverlayBadge.Visibility = Visibility.Collapsed;
            return;
        }
        var match = System.Text.RegularExpressions.Regex.Match(url, @"\b(tt\d{6,10})\b", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        if (!match.Success)
        {
            ImdbOverlayBadge.Visibility = Visibility.Collapsed;
            return;
        }
        string tconst = match.Groups[1].Value.ToLowerInvariant();
        var lookup = App.Services.Ratings.LookupIMDb(tconst);
        if (lookup.Found && lookup.Record is not null)
        {
            ImdbOverlayText.Text = $"IMDb {lookup.Record.Rating:0.0}";
            ImdbOverlayBadge.Visibility = Visibility.Visible;
            return;
        }
        ImdbOverlayBadge.Visibility = Visibility.Collapsed;
    }

    private static async Task InjectChannelCustomAssetsAsync(CoreWebView2 core, ChannelInfo channel)
    {
        if (string.IsNullOrWhiteSpace(channel.ManifestPath))
        {
            return;
        }
        string? manifestDir = Path.GetDirectoryName(channel.ManifestPath);
        if (string.IsNullOrEmpty(manifestDir))
        {
            return;
        }
        string fullRoot = Path.GetFullPath(manifestDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;

        static string? ResolveContained(string rootWithSep, string? relativePath)
        {
            if (string.IsNullOrWhiteSpace(relativePath) || Path.IsPathRooted(relativePath))
            {
                return null;
            }
            try
            {
                string candidate = Path.GetFullPath(Path.Combine(rootWithSep, relativePath));
                if (!candidate.StartsWith(rootWithSep, StringComparison.OrdinalIgnoreCase) || !File.Exists(candidate))
                {
                    return null;
                }
                // Reject symlinks/reparse points on the target file and any ancestor within the plugin directory.
                var info = new FileInfo(candidate);
                if ((info.Attributes & FileAttributes.ReparsePoint) != 0 || info.LinkTarget is not null)
                {
                    return null;
                }
                string rootTrimmed = rootWithSep.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                for (DirectoryInfo? dir = info.Directory; dir is not null; dir = dir.Parent)
                {
                    if ((dir.Attributes & FileAttributes.ReparsePoint) != 0 || dir.LinkTarget is not null)
                    {
                        return null;
                    }
                    if (string.Equals(dir.FullName.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar), rootTrimmed, StringComparison.OrdinalIgnoreCase))
                    {
                        break;
                    }
                }
                return candidate;
            }
            catch
            {
                return null;
            }
        }

        string? cssFile = ResolveContained(fullRoot, channel.Descriptor.CustomCSSPath);
        if (cssFile is not null)
        {
            try
            {
                string css = await File.ReadAllTextAsync(cssFile);
                string encodedCss = JsonSerializer.Serialize(css);
                await core.AddScriptToExecuteOnDocumentCreatedAsync(
                    $"(() => {{ const s = document.createElement('style'); s.textContent = {encodedCss}; (document.head || document.documentElement).appendChild(s); }})();");
            }
            catch { }
        }

        string? jsFile = ResolveContained(fullRoot, channel.Descriptor.UserScriptPath);
        if (jsFile is not null)
        {
            try
            {
                string script = await File.ReadAllTextAsync(jsFile);
                await core.AddScriptToExecuteOnDocumentCreatedAsync(script);
            }
            catch { }
        }
    }

    private static string BuildMediaBridgeScript(ChannelInfo channel)
    {
        var selectors = channel.Descriptor.RecentlyEnjoyed?.DomSelectors ?? new WebChannelDOMSelectors();
        string titleSelectors = JsonSerializer.Serialize(selectors.Title);
        string subtitleSelectors = JsonSerializer.Serialize(selectors.Subtitle);
        string coverSelectors = JsonSerializer.Serialize(selectors.CoverImage);

        return $$"""
            (() => {
              if (window.__scenaMedia) return;
              const titleSel = {{titleSelectors}};
              const subSel = {{subtitleSelectors}};
              const imgSel = {{coverSelectors}};
              function firstText(list) {
                for (const s of list) {
                  try { const el = document.querySelector(s); if (el && el.textContent && el.textContent.trim()) return el.textContent.trim(); } catch (_) {}
                }
                return null;
              }
              function firstImg(list) {
                for (const s of list) {
                  try { const el = document.querySelector(s); if (el && el.src && el.src.startsWith('https://')) return el.src; } catch (_) {}
                }
                return null;
              }
              function jsonLdImage() {
                const scripts = document.querySelectorAll('script[type="application/ld+json"]');
                for (const sc of scripts) {
                  try {
                    const data = JSON.parse(sc.textContent || '{}');
                    const img = data.image || (data['@graph'] && data['@graph'][0] && data['@graph'][0].image);
                    if (typeof img === 'string' && img.startsWith('https://')) return img;
                    if (img && typeof img.url === 'string' && img.url.startsWith('https://')) return img.url;
                  } catch (_) {}
                }
                return null;
              }
              function isElementAudible(el) {
                try { return !el.paused && !el.ended && !el.muted && (typeof el.volume !== 'number' || el.volume > 0); } catch (_) { return false; }
              }
              let spaSeq = 0;
              window.__scenaMedia = {
                report() {
                  try {
                    const ms = navigator.mediaSession && navigator.mediaSession.metadata;
                    const msArt = ms && ms.artwork && ms.artwork.length ? ms.artwork[ms.artwork.length - 1].src : null;
                    const og = document.querySelector('meta[property="og:image"]');
                    const ogUrl = og && og.content && og.content.startsWith('https://') ? og.content : null;
                    const ldUrl = jsonLdImage();
                    const domImg = firstImg(imgSel);
                    const art = (msArt && msArt.startsWith('https://') ? msArt : null) || ldUrl || ogUrl || domImg;
                    const strat = (msArt && msArt.startsWith('https://')) ? 'media_session' : (ldUrl ? 'json_ld' : (ogUrl ? 'og_image' : (domImg ? 'dom_selector' : null)));
                    const mediaEls = Array.from(document.querySelectorAll('video,audio'));
                    const audiblePlaying = mediaEls.some(isElementAudible);
                    const payload = {
                      url: location.href,
                      navKey: 's' + spaSeq,
                      pageTitle: firstText(titleSel) || (ms && ms.title) || document.title || '',
                      subtitle: firstText(subSel) || (ms && ms.artist) || null,
                      ogImageURL: art,
                      artworkStrategy: strat,
                      isPlaying: audiblePlaying
                    };
                    if (window.chrome && window.chrome.webview) {
                      window.chrome.webview.postMessage(JSON.stringify(payload));
                    }
                  } catch (_) {}
                }
              };
              window.addEventListener('load', () => window.__scenaMedia.report());
              window.addEventListener('play', () => window.__scenaMedia.report(), true);
              window.addEventListener('pause', () => window.__scenaMedia.report(), true);
              window.addEventListener('ended', () => window.__scenaMedia.report(), true);
              window.addEventListener('volumechange', () => window.__scenaMedia.report(), true);
              window.addEventListener('popstate', () => { spaSeq++; setTimeout(() => window.__scenaMedia.report(), 300); });
            })();
            """;
    }

    private static string GetEffectiveHomeUrl(ChannelInfo channel, string? regionId)
    {
        if (!string.IsNullOrEmpty(regionId))
        {
            var match = channel.Descriptor.RegionPresets.FirstOrDefault(
                r => string.Equals(r.Id, regionId, StringComparison.OrdinalIgnoreCase));
            if (match is not null)
            {
                return match.HomeURL;
            }
        }
        return channel.Descriptor.HomeURL;
    }

    private void UpdateNavButtons()
    {
        BackButton.IsEnabled = _initialized && !_tornDown && _channelWebView.CoreWebView2?.CanGoBack == true;
        ForwardButton.IsEnabled = _initialized && !_tornDown && _channelWebView.CoreWebView2?.CanGoForward == true;
        WindowHelper.MainWindow?.RefreshBackButtonState();
    }

    private void BackButton_Click(object sender, RoutedEventArgs e) => TryNavigateBack();
    private void ForwardButton_Click(object sender, RoutedEventArgs e) => TryNavigateForward();
    private void ReloadButton_Click(object sender, RoutedEventArgs e) => RefreshContent();

    private void HomeButton_Click(object sender, RoutedEventArgs e)
    {
        if (_initialized && !_tornDown && _channel is not null && _channelWebView.CoreWebView2 is { } core)
        {
            core.Navigate(GetEffectiveHomeUrl(_channel, _activeRegionId));
        }
    }

    private async void RetryButton_Click(object sender, RoutedEventArgs e)
    {
        if (_channel is null)
        {
            return;
        }
        RecoveryInfoBar.IsOpen = false;
        string retryUrl = !string.IsNullOrWhiteSpace(_lastRequestedUrl)
            ? _lastRequestedUrl!
            : GetEffectiveHomeUrl(_channel, _activeRegionId);

        if (_needsReinitOnRetry || !_initialized || _channelWebView.CoreWebView2 is null)
        {
            _initialized = false;
            _activeEnv = null;
            RecreateChannelWebView();
            await InitializeWebViewAsync(_channel, retryUrl);
            return;
        }

        if (Uri.TryCreate(retryUrl, UriKind.Absolute, out var uri))
        {
            _channelWebView.CoreWebView2.Navigate(uri.ToString());
        }
        else
        {
            _channelWebView.CoreWebView2.Reload();
        }
    }

    private async void SignOutButton_Click(object sender, RoutedEventArgs e)
    {
        if (_channel is null || !_initialized || _channelWebView.CoreWebView2 is not { } core)
        {
            return;
        }

        try
        {
            bool isShared = _activeProfileMode != WebChannelProfileMode.Isolated;
            string message = isShared
                ? LocalizedStrings.Format(
                    "webChannel_signOutMessageFormat",
                    "This removes cookies, logins, and cached site data only for {0}. Other channels are unaffected.",
                    _channel.Name)
                : $"This clears all cookies and site data inside {_channel.Name}'s isolated profile.";

            var dialog = new ContentDialog
            {
                Title = LocalizedStrings.Get("webChannel_signOutConfirmTitle", "Clear Session Data?"),
                Content = message,
                PrimaryButtonText = LocalizedStrings.Get("webChannel_signOutConfirmAction", "Clear Session"),
                CloseButtonText = LocalizedStrings.Get("panel_cancel", "Cancel"),
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = XamlRoot,
            };

            var result = await dialog.ShowAsync();
            if (result != ContentDialogResult.Primary || _tornDown)
            {
                return;
            }

            CloseAllAuthPopups();

            string notice;
            if (!isShared)
            {
                await core.Profile.ClearBrowsingDataAsync(
                    CoreWebView2BrowsingDataKinds.AllDomStorage
                    | CoreWebView2BrowsingDataKinds.Cookies
                    | CoreWebView2BrowsingDataKinds.CacheStorage
                    | CoreWebView2BrowsingDataKinds.DiskCache
                    | CoreWebView2BrowsingDataKinds.IndexedDb
                    | CoreWebView2BrowsingDataKinds.LocalStorage
                    | CoreWebView2BrowsingDataKinds.ServiceWorkers);
                notice = LocalizedStrings.Format("webChannel_clearedSessionFormat", "Cleared session data for {0}.", _channel.Name);
            }
            else
            {
                // Host-scoped clear inside shared Default / Secret profile: never wipe unrelated SSO logins.
                var cookies = await core.CookieManager.GetCookiesAsync(null);
                int removedCookies = 0;
                foreach (var cookie in cookies)
                {
                    if (WebChannelPolicyService.BelongsToChannelDomains(cookie.Domain, _channel))
                    {
                        core.CookieManager.DeleteCookie(cookie);
                        removedCookies++;
                    }
                }

                var originsToClear = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                void TryAddOwnedOrigin(string? rawUrl)
                {
                    if (Uri.TryCreate(rawUrl, UriKind.Absolute, out var candidateUri)
                        && string.Equals(candidateUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                        && WebChannelPolicyService.BelongsToChannelDomains(candidateUri.Host, _channel))
                    {
                        originsToClear.Add(candidateUri.GetLeftPart(UriPartial.Authority));
                    }
                }

                // Clear all configured channel region origins (not only the currently selected region).
                TryAddOwnedOrigin(_channel.Descriptor.HomeURL);
                foreach (var preset in _channel.Descriptor.RegionPresets)
                {
                    TryAddOwnedOrigin(preset.HomeURL);
                }
                TryAddOwnedOrigin(GetEffectiveHomeUrl(_channel, _activeRegionId));

                if (Uri.TryCreate(core.Source, UriKind.Absolute, out var currentUri)
                    && string.Equals(currentUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
                    && WebChannelPolicyService.BelongsToChannelDomains(currentUri.Host, _channel))
                {
                    originsToClear.Add(currentUri.GetLeftPart(UriPartial.Authority));
                    try
                    {
                        await core.ExecuteScriptAsync("(() => { try { localStorage.clear(); sessionStorage.clear(); } catch (_) {} })();");
                    }
                    catch { }
                }

                int clearedOrigins = 0;
                foreach (string origin in originsToClear)
                {
                    try
                    {
                        string cdpArgs = JsonSerializer.Serialize(new
                        {
                            origin,
                            storageTypes = "local_storage,indexeddb,cache_storage,service_workers,websql",
                        });
                        await core.CallDevToolsProtocolMethodAsync("Storage.clearDataForOrigin", cdpArgs);
                        clearedOrigins++;
                    }
                    catch
                    {
                        // Leave clearedOrigins accurate when CDP storage clear is unavailable.
                    }
                }

                notice = clearedOrigins > 0
                    ? $"Cleared {removedCookies} cookie(s) and site storage for {clearedOrigins} {_channel.Name} origin(s); other channels were unaffected."
                    : $"Cleared {removedCookies} {_channel.Name} cookie(s); site storage could not be cleared via DevTools Protocol.";
            }

            WindowHelper.MainWindow?.ShowNotice(notice);
            core.Navigate(GetEffectiveHomeUrl(_channel, _activeRegionId));
        }
        catch (Exception ex)
        {
            ShowRecoveryBanner("Clear Session Failed", $"Could not clear session data: {ex.Message}", requiresReinit: false);
        }
    }

    private void RegionComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressRegionSelection || _channel is null)
        {
            return;
        }
        if (RegionComboBox.SelectedItem is ComboBoxItem item && item.Tag is string regionId)
        {
            if (!App.Services.Preferences.SetSelectedRegion(_channel.PluginId, regionId))
            {
                WindowHelper.MainWindow?.ShowNotice($"Failed to save region preference for {_channel.Name}.");
                _suppressRegionSelection = true;
                for (int i = 0; i < RegionComboBox.Items.Count; i++)
                {
                    if (RegionComboBox.Items[i] is ComboBoxItem cbi && string.Equals(cbi.Tag as string, _activeRegionId, StringComparison.OrdinalIgnoreCase))
                    {
                        RegionComboBox.SelectedIndex = i;
                        break;
                    }
                }
                _suppressRegionSelection = false;
                return;
            }
            _activeRegionId = regionId;
            if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { } core)
            {
                core.Navigate(GetEffectiveHomeUrl(_channel, regionId));
            }
        }
    }

    private void OpenExternalButton_Click(object sender, RoutedEventArgs e)
    {
        string target = _channelWebView.CoreWebView2?.Source ?? AddressTextBlock.Text;
        if (Uri.TryCreate(target, UriKind.Absolute, out var uri))
        {
            _ = global::Windows.System.Launcher.LaunchUriAsync(uri);
        }
    }

    private void AllowHostButton_Click(object sender, RoutedEventArgs e)
    {
        if (_channel is null || string.IsNullOrEmpty(_pendingBlockedHost))
        {
            return;
        }
        if (!App.Services.ChannelsState.AddExtraAllowedHost(_channel.PluginId, _pendingBlockedHost))
        {
            WindowHelper.MainWindow?.ShowNotice($"Failed to persist allowed host '{_pendingBlockedHost}' for {_channel.Name}.");
            return;
        }
        BlockedHostInfoBar.IsOpen = false;
        if (_initialized && !_tornDown && !string.IsNullOrEmpty(_pendingBlockedUrl) && _channelWebView.CoreWebView2 is { } core)
        {
            core.Navigate(_pendingBlockedUrl);
        }
    }

    private void OpenBlockedExternalButton_Click(object sender, RoutedEventArgs e)
    {
        if (IsHttpsUrl(_pendingBlockedUrl) && Uri.TryCreate(_pendingBlockedUrl, UriKind.Absolute, out var uri))
        {
            _ = global::Windows.System.Launcher.LaunchUriAsync(uri);
        }
        BlockedHostInfoBar.IsOpen = false;
    }

    public void FocusSearch() { }

    public void RefreshContent()
    {
        if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { } core)
        {
            RecoveryInfoBar.IsOpen = false;
            core.Reload();
        }
    }

    public bool TryNavigateBack()
    {
        if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { CanGoBack: true } core)
        {
            core.GoBack();
            return true;
        }
        return false;
    }

    public bool TryNavigateForward()
    {
        if (_initialized && !_tornDown && _channelWebView.CoreWebView2 is { CanGoForward: true } core)
        {
            core.GoForward();
            return true;
        }
        return false;
    }

    public void HandleEscape()
    {
        if (BlockedHostInfoBar.IsOpen)
        {
            BlockedHostInfoBar.IsOpen = false;
        }
        else if (RecoveryInfoBar.IsOpen)
        {
            RecoveryInfoBar.IsOpen = false;
        }
    }

    /// <summary>
    /// Real child WinUI 3 popup window sharing the parent WebView2 environment/profile so OAuth/SSO
    /// flows preserve <c>window.opener</c>, <c>postMessage</c>, and close cleanly on <c>WindowCloseRequested</c>.
    /// </summary>
    private sealed class AuthPopupWindow : Window
    {
        private readonly ChannelInfo _channel;
        private readonly CoreWebView2Environment _env;
        private readonly string? _regionId;
        private readonly CoreWebView2PreferredColorScheme _initialScheme;
        private readonly string? _userAgent;
        private readonly Action<string, NavigationDecisionResult> _onBlocked;
        private readonly Func<string, bool> _onCrossPluginRoute;
        private readonly Action<AuthPopupWindow> _onClosed;
        private readonly WebView2 _webView;
        private bool _closing;

        public AuthPopupWindow(
            ChannelInfo channel,
            CoreWebView2Environment env,
            string? regionId,
            CoreWebView2PreferredColorScheme initialScheme,
            string? userAgent,
            Action<string, NavigationDecisionResult> onBlocked,
            Func<string, bool> onCrossPluginRoute,
            Action<AuthPopupWindow> onClosed)
        {
            _channel = channel;
            _env = env;
            _regionId = regionId;
            _initialScheme = initialScheme;
            _userAgent = userAgent;
            _onBlocked = onBlocked;
            _onCrossPluginRoute = onCrossPluginRoute;
            _onClosed = onClosed;

            Title = LocalizedStrings.Format("webChannel_signInTitleFormat", "Sign In — {0}", channel.Name);
            _webView = new WebView2
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Stretch,
            };
            Content = _webView;
            IntPtr hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            double scale = GetDpiForWindow(hwnd) / 96.0;
            if (scale <= 0)
            {
                scale = 1.0;
            }
            AppWindow.Resize(new global::Windows.Graphics.SizeInt32(
                (int)Math.Round(540 * scale),
                (int)Math.Round(720 * scale)));
            Closed += OnWindowClosed;
        }

        [System.Runtime.InteropServices.DllImport("User32.dll")]
        private static extern uint GetDpiForWindow(IntPtr hwnd);

        public async Task<CoreWebView2?> InitializeAsync()
        {
            await _webView.EnsureCoreWebView2Async(_env);
            if (_closing)
            {
                try { _webView.Close(); } catch { }
                return null;
            }
            var core = _webView.CoreWebView2;
            if (core.Profile is { } profile)
            {
                profile.PreferredColorScheme = _initialScheme;
            }
            if (!string.IsNullOrWhiteSpace(_userAgent))
            {
                core.Settings.UserAgent = _userAgent;
            }
            core.WindowCloseRequested += Core_WindowCloseRequested;
            core.NavigationStarting += Core_NavigationStarting;
            core.ProcessFailed += Core_ProcessFailed;
            return core;
        }

        public void ApplyColorScheme(CoreWebView2PreferredColorScheme scheme)
        {
            if (!_closing && _webView.CoreWebView2?.Profile is { } profile)
            {
                try { profile.PreferredColorScheme = scheme; } catch { }
            }
        }

        public void SafeClose()
        {
            if (_closing)
            {
                return;
            }
            _closing = true;
            try
            {
                if (_webView.CoreWebView2 is { } core)
                {
                    core.WindowCloseRequested -= Core_WindowCloseRequested;
                    core.NavigationStarting -= Core_NavigationStarting;
                    core.ProcessFailed -= Core_ProcessFailed;
                }
                _webView.Close();
            }
            catch
            {
                // Ignore WebView2 close errors.
            }
            try
            {
                Close();
            }
            catch
            {
                // Ignore if window already closed.
            }
        }

        private void OnWindowClosed(object sender, WindowEventArgs args)
        {
            if (!_closing)
            {
                _closing = true;
                try
                {
                    if (_webView.CoreWebView2 is { } core)
                    {
                        core.WindowCloseRequested -= Core_WindowCloseRequested;
                        core.NavigationStarting -= Core_NavigationStarting;
                        core.ProcessFailed -= Core_ProcessFailed;
                    }
                    _webView.Close();
                }
                catch { }
            }
            _onClosed(this);
        }

        private void Core_WindowCloseRequested(CoreWebView2 sender, object args)
        {
            DispatcherQueue.TryEnqueue(SafeClose);
        }

        private void Core_ProcessFailed(CoreWebView2 sender, CoreWebView2ProcessFailedEventArgs args)
        {
            DispatcherQueue.TryEnqueue(SafeClose);
        }

        private void Core_NavigationStarting(CoreWebView2 sender, CoreWebView2NavigationStartingEventArgs args)
        {
            if (string.Equals(args.Uri, "about:blank", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }
            if (!App.Services.Kernel.IsAvailable)
            {
                args.Cancel = true;
                return;
            }
            var extraHosts = App.Services.ChannelsState.GetExtraAllowedHosts(_channel.PluginId);
            var decision = App.Services.Kernel.DecideNavigation(
                args.Uri,
                _channel.Descriptor,
                _regionId,
                isMainFrame: true,
                allowCommonAuthHosts: true,
                extraAllowedHosts: extraHosts);
            if (!WebChannelPolicyService.CanOpenPopup(args.Uri, decision.IsAllowed))
            {
                args.Cancel = true;
                if (!_onCrossPluginRoute(args.Uri))
                {
                    _onBlocked(args.Uri, decision);
                }
            }
        }
    }
}
