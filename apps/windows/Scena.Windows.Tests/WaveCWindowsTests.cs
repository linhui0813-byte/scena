using Scena.Windows.Models;
using Scena.Windows.Services;
using Xunit;

namespace Scena.Windows.Tests;

public sealed class WaveCWindowsTests : IDisposable
{
    private readonly CoreKernelService _kernel = new();
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"scena-wavec-tests-{Guid.NewGuid():N}");

    public WaveCWindowsTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    private void RequireKernel()
    {
        Assert.True(_kernel.IsAvailable, _kernel.UnavailableReason ?? "Native Rust core DLL must be available.");
    }

    [Fact]
    public void WatchHistoryService_RemoveEntry_PersistsWhenPaused()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "hist-remove-paused");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        var svc = new WatchHistoryService(_kernel, prefs);
        svc.Load();

        string mediaFile = Path.Combine(_tempDir, "demo.mp4");
        File.WriteAllBytes(mediaFile, [0, 1, 2, 3]);
        Assert.True(svc.RecordLocalMediaVisit(mediaFile, "Demo Film", "Local Video", null, 12, 120, "nav-1"));
        Assert.Single(svc.Document.Entries);
        string entryId = svc.Document.Entries[0].Id;

        Assert.True(svc.SetPaused(true));
        Assert.True(svc.Document.IsHistoryPaused);

        // Recording new visits while paused must fail closed.
        string otherFile = Path.Combine(_tempDir, "other.mp4");
        File.WriteAllBytes(otherFile, [4, 5, 6, 7]);
        Assert.False(svc.RecordLocalMediaVisit(otherFile, "Other Film", "Local Video", null, 0, 60, "nav-2"));

        // Explicit removal MUST succeed and persist even while paused!
        Assert.True(svc.RemoveEntry(entryId));

        var reloaded = new WatchHistoryService(_kernel, prefs);
        reloaded.Load();
        Assert.Empty(reloaded.Document.Entries);
        Assert.True(reloaded.Document.IsHistoryPaused);
    }

    [Fact]
    public void WatchHistoryService_LocalCinemaAndPodcast_UseCanonicalIds_DedupePlayCount_AndRespectHiddenFolders()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "hist-local-pod");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        var svc = new WatchHistoryService(_kernel, prefs);
        svc.Load();

        string hiddenDir = Path.Combine(_tempDir, "private");
        Directory.CreateDirectory(hiddenDir);
        string hiddenFile = Path.Combine(hiddenDir, "secret.mp4");
        File.WriteAllBytes(hiddenFile, [1, 2]);
        Assert.True(svc.AddHiddenFolder(hiddenDir));
        Assert.False(svc.RecordLocalMediaVisit(hiddenFile, "Hidden", "Local", null, 5, 60, "h1"));

        string movieFile = Path.Combine(_tempDir, "Arrival.2016.mkv");
        File.WriteAllBytes(movieFile, [1, 2, 3]);
        Assert.True(svc.RecordLocalMediaVisit(movieFile, "Arrival", "1080p", null, 10, 100, "cinema-1"));
        Assert.True(svc.RecordLocalMediaVisit(movieFile, "Arrival", "1080p", null, 45, 100, "cinema-1"));
        Assert.True(svc.RecordLocalMediaVisit(movieFile, "Arrival", "1080p", null, 5, 100, "cinema-2"));

        var ep = new PodcastEpisode
        {
            Id = "ep-42",
            ShowId = "show-1",
            Guid = "guid-42",
            Title = "Episode 42",
            AudioUrl = "https://example.org/ep42.mp3",
            ArtworkUrl = "https://example.org/art.jpg",
            Duration = 300,
        };
        Assert.True(svc.RecordPodcastVisit(ep, "Signal Cast", 30, 300, "pod-1"));
        Assert.True(svc.RecordPodcastVisit(ep, "Signal Cast", 90, 300, "pod-1"));

        var verify = new WatchHistoryService(_kernel, prefs);
        verify.Load();
        Assert.Equal(2, verify.Document.Entries.Count);

        var localEntry = verify.Document.Entries.Single(e => e.SourceKind == "localFile");
        Assert.StartsWith("file:", localEntry.Id);
        Assert.Equal(2, localEntry.PlayCount);
        Assert.Equal(5, localEntry.PositionSeconds);

        var podEntry = verify.Document.Entries.Single(e => e.SourceKind == "podcast");
        Assert.Equal("channel:com.scenaplayer.plugin.podcasts:ep-42", podEntry.Id);
        Assert.Equal(1, podEntry.PlayCount);
        Assert.Equal(90, podEntry.PositionSeconds);

        Assert.True(svc.ClearHistory());
        verify.Load();
        Assert.Empty(verify.Document.Entries);
        Assert.Contains(Path.GetFullPath(hiddenDir), verify.Document.HiddenFolderPaths);
    }

    [Fact]
    public void VideoWallService_ValidateSource_RejectsInvalidAndAcceptsHttpsOrExistingLocal()
    {
        Assert.False(VideoWallService.ValidateSource("", out _, out _, out _, out string? emptyErr));
        Assert.False(string.IsNullOrWhiteSpace(emptyErr));

        Assert.False(VideoWallService.ValidateSource("   ", out _, out _, out _, out _));
        Assert.False(VideoWallService.ValidateSource("javascript:alert(1)", out _, out _, out _, out _));
        Assert.False(VideoWallService.ValidateSource("ftp://example.org/video.mp4", out _, out _, out _, out _));
        Assert.False(VideoWallService.ValidateSource("not-a-valid-url-or-file", out _, out _, out _, out _));

        Assert.True(VideoWallService.ValidateSource("https://example.org/live.m3u8", out string httpsUri, out string httpsKind, out string httpsTitle, out string? httpsErr));
        Assert.Null(httpsErr);
        Assert.Equal("stream", httpsKind);
        Assert.Equal("example.org", httpsTitle);
        Assert.Equal("https://example.org/live.m3u8", httpsUri);

        string localFile = Path.Combine(_tempDir, "wall-tile.mp4");
        File.WriteAllBytes(localFile, [0, 1]);
        Assert.True(VideoWallService.ValidateSource(localFile, out string normLocal, out string localKind, out string localTitle, out _));
        Assert.Equal("local", localKind);
        Assert.Equal("wall-tile", localTitle);
        Assert.Equal(Path.GetFullPath(localFile), normLocal);

        var prefs = new AppPreferencesStore(Path.Combine(_tempDir, "wall-val-prefs"));
        var wall = new VideoWallService(prefs);
        Assert.True(wall.Load());
        Assert.Null(wall.AddTile("", "javascript:alert(1)", "stream"));
        Assert.False(string.IsNullOrWhiteSpace(wall.StatusMessage));
    }

    [Fact]
    public void LocalLibraryService_EnumerateMediaFilesCycleSafe_TraversesBeyondDepth5AndSkipsSymlinkLoop()
    {
        string root = Path.Combine(_tempDir, "deep-lib");
        string deep = root;
        for (int i = 1; i <= 8; i++)
        {
            deep = Path.Combine(deep, $"L{i}");
        }
        Directory.CreateDirectory(deep);
        string deepVideo = Path.Combine(deep, "DeepMovie.2024.mkv");
        File.WriteAllBytes(deepVideo, [0, 1, 2]);
        string ignoredTxt = Path.Combine(deep, "notes.txt");
        File.WriteAllText(ignoredTxt, "skip");

        // Attempt to create a directory symlink loop back to root (best-effort across OS permissions).
        string loopLink = Path.Combine(root, "L1", "loop-back");
        try
        {
            Directory.CreateSymbolicLink(loopLink, root);
        }
        catch
        {
            // Some restricted Windows accounts require Developer Mode for symlinks; traversal still validates depth & extension logic.
        }

        var found = LocalLibraryService.EnumerateMediaFilesCycleSafe(root).ToList();
        Assert.Single(found);
        Assert.Equal(Path.GetFullPath(deepVideo), Path.GetFullPath(found[0]));
        Assert.Contains(".mkv", LocalLibraryService.SupportedVideoExtensions);
        Assert.Contains(".opus", LocalLibraryService.SupportedAudioExtensions);
        Assert.Equal(
            LocalLibraryService.SupportedVideoExtensions.Length + LocalLibraryService.SupportedAudioExtensions.Length,
            LocalLibraryService.AllSupportedMediaExtensions.Length);
    }

    [Fact]
    public void WebChannelPolicyService_UnifiedProfileRouting_AndLegacyDetection()
    {
        RequireKernel();
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var youtube = catalog.FindBySlug("youtube")!;
        var imdb = catalog.FindBySlug("imdb")!;

        Assert.Equal("Default", WebChannelPolicyService.ResolveProfileFolder(youtube, isSecret: false, useIsolatedProfile: false));
        Assert.Equal("Default", WebChannelPolicyService.ResolveProfileFolder(imdb, isSecret: false, useIsolatedProfile: false));
        Assert.Equal("Secret", WebChannelPolicyService.ResolveProfileFolder(youtube, isSecret: true, useIsolatedProfile: false));
        Assert.Equal(youtube.DataStoreUuid, WebChannelPolicyService.ResolveProfileFolder(youtube, isSecret: false, useIsolatedProfile: true));
        Assert.Equal(youtube.DataStoreUuid, WebChannelPolicyService.ResolveProfileFolder(youtube, isSecret: true, useIsolatedProfile: true));

        string root = Path.Combine(_tempDir, "profiles-root");
        Directory.CreateDirectory(Path.Combine(root, "Default"));
        Assert.False(WebChannelPolicyService.DetectLegacyPerChannelProfiles(root, catalog.Channels));

        Directory.CreateDirectory(Path.Combine(root, youtube.DataStoreUuid));
        Assert.True(WebChannelPolicyService.DetectLegacyPerChannelProfiles(root, catalog.Channels));
        var isolated = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { youtube.PluginId };
        Assert.False(WebChannelPolicyService.DetectLegacyPerChannelProfiles(root, catalog.Channels, isolated));
    }

    [Fact]
    public void LocalLibraryService_ScanFolders_EnforcesWatchHistoryHiddenFolders_AndCoverFallback()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "lib-hidden-prefs");
        string mediaRoot = Path.Combine(_tempDir, "media-root");
        string visibleDir = Path.Combine(mediaRoot, "VisibleMovie");
        string hiddenDir = Path.Combine(mediaRoot, "SecretMovie");
        Directory.CreateDirectory(visibleDir);
        Directory.CreateDirectory(hiddenDir);

        string visibleFile = Path.Combine(visibleDir, "Visible.2025.mp4");
        string visibleCover = Path.Combine(visibleDir, "cover.png");
        string hiddenFile = Path.Combine(hiddenDir, "Hidden.2025.mp4");
        File.WriteAllBytes(visibleFile, [0, 1]);
        File.WriteAllBytes(visibleCover, [0x89, 0x50, 0x4E, 0x47]);
        File.WriteAllBytes(hiddenFile, [0, 1]);

        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        prefs.Update(p => p.LibraryFolders.Add(mediaRoot));

        var lib = new LocalLibraryService(_kernel, prefs);
        var items = lib.ScanFolders(extraHiddenFolders: [hiddenDir]);
        Assert.Single(items);
        Assert.Equal(Path.GetFullPath(visibleFile), items[0].FilePath);
        Assert.Equal(Path.GetFullPath(visibleCover), LocalLibraryService.FindSidecarPosterForMedia(visibleFile));
    }

    [Fact]
    public void VideoWallService_WebTile_PreservedAndRejectedForNonHttp()
    {
        var prefs = new AppPreferencesStore(Path.Combine(_tempDir, "wall-web-prefs"));
        var wall = new VideoWallService(prefs);
        Assert.True(wall.Load());

        Assert.Null(wall.AddTile("Bad Web", "file:///tmp/page.html", "web"));
        var tile = wall.AddTile("Example Stream", "https://example.org/watch/123", "web");
        Assert.NotNull(tile);
        Assert.Equal("web", tile!.Kind);
        Assert.True(VideoWallService.IsWebTile(tile));
    }

    [Fact]
    public void WebChannelPolicyService_AuthPopups_CrossPluginRouting_AndHostScopedSignOut()
    {
        RequireKernel();
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var mini4k = catalog.FindBySlug("mini4k")!;
        var imdb = catalog.FindBySlug("imdb")!;
        var youtube = catalog.FindBySlug("youtube")!;
        var ytMusic = catalog.FindBySlug("youtube-music")!;
        var kindle = catalog.FindBySlug("kindle")!;
        var qqmusic = catalog.FindBySlug("qq-music")!;
        var spotify = catalog.FindBySlug("spotify")!;

        // OAuth / WeChat / QQ / SSO popup classification: bare open.* MUST NOT match consumer sites like open.spotify.com.
        Assert.False(WebChannelPolicyService.IsAuthPopupUri("https://open.spotify.com/track/123", youtube.Descriptor));
        Assert.False(WebChannelPolicyService.IsApprovedIdentityProvider("https://open.spotify.com/track/123"));
        Assert.False(WebChannelPolicyService.CanOpenPopup("https://open.spotify.com/track/123", kernelAllowed: false));
        Assert.True(WebChannelPolicyService.CanOpenPopup("https://open.spotify.com/track/123", kernelAllowed: true));
        Assert.True(WebChannelPolicyService.CanOpenPopup("about:blank", kernelAllowed: false));
        Assert.True(WebChannelPolicyService.IsAuthPopupUri("https://accounts.google.com/o/oauth2/auth", imdb.Descriptor));
        Assert.True(WebChannelPolicyService.IsApprovedIdentityProvider("https://accounts.google.com/o/oauth2/auth"));
        Assert.True(WebChannelPolicyService.IsAuthPopupUri("https://open.weixin.qq.com/connect/qrconnect?appid=123", mini4k.Descriptor));
        Assert.True(WebChannelPolicyService.IsApprovedIdentityProvider("https://open.weixin.qq.com/connect/qrconnect?appid=123"));
        Assert.True(WebChannelPolicyService.IsApprovedIdentityProvider("https://open.douyin.com/platform/oauth/connect"));
        Assert.True(WebChannelPolicyService.IsAuthPopupUri("https://xui.ptlogin2.qq.com/cgi-bin/xlogin", mini4k.Descriptor));
        Assert.False(WebChannelPolicyService.IsAuthPopupUri("https://example.org/promo", youtube.Descriptor));
        Assert.False(WebChannelPolicyService.CanOpenPopup("https://evil.example.org/login", kernelAllowed: false));

        // Cross-plugin link routing: Mini4K -> IMDb routes directly; open.spotify.com routes to Spotify;
        // resource CDNs like m.media-amazon.com and cloudfront.net MUST return null.
        var imdbMatch = WebChannelPolicyService.FindCrossPluginTarget(
            "https://www.imdb.com/title/tt1375666/",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true);
        Assert.NotNull(imdbMatch);
        Assert.Equal(imdb.PluginId, imdbMatch!.PluginId);

        var spotifyMatch = WebChannelPolicyService.FindCrossPluginTarget(
            "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true);
        Assert.NotNull(spotifyMatch);
        Assert.Equal(spotify.PluginId, spotifyMatch!.PluginId);

        var ytmMatch = WebChannelPolicyService.FindCrossPluginTarget(
            "https://music.youtube.com/watch?v=abc",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true);
        Assert.NotNull(ytmMatch);
        Assert.Equal(ytMusic.PluginId, ytmMatch!.PluginId);

        Assert.Null(WebChannelPolicyService.FindCrossPluginTarget(
            "https://m.media-amazon.com/images/I/sample.jpg",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true));

        var skippedDisabled = WebChannelPolicyService.FindCrossPluginTarget(
            "https://www.imdb.com/title/tt1375666/",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: id => !string.Equals(id, imdb.PluginId, StringComparison.OrdinalIgnoreCase));
        Assert.Null(skippedDisabled);

        var skippedSecret = WebChannelPolicyService.FindCrossPluginTarget(
            "https://www.imdb.com/title/tt1375666/",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true,
            isChannelSecret: id => string.Equals(id, imdb.PluginId, StringComparison.OrdinalIgnoreCase));
        Assert.Null(skippedSecret);

        Assert.Null(WebChannelPolicyService.FindCrossPluginTarget(
            "https://d123.cloudfront.net/asset.png",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true));

        // Sibling cookie isolation: NEVER delete broad parent apex cookies during per-channel sign-out.
        Assert.True(WebChannelPolicyService.BelongsToChannelDomains(".imdb.com", imdb));
        Assert.True(WebChannelPolicyService.BelongsToChannelDomains("www.imdb.com", imdb));
        Assert.True(WebChannelPolicyService.BelongsToChannelDomains("read.amazon.com", kindle));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".amazon.com", kindle));
        Assert.True(WebChannelPolicyService.BelongsToChannelDomains("y.qq.com", qqmusic));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".qq.com", qqmusic));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".accounts.google.com", imdb));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".google.com", youtube));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".youtube.com", ytMusic));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".youtube.com", youtube));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains("music.youtube.com", youtube));
        Assert.True(WebChannelPolicyService.BelongsToChannelDomains("www.youtube.com", youtube));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".netflix.com", imdb));
        Assert.False(WebChannelPolicyService.BelongsToChannelDomains(".cloudfront.net", imdb));

        // YouTube exact www.youtube.com retained for cross-plugin routing without swallowing music.youtube.com.
        var ytRoute = WebChannelPolicyService.FindCrossPluginTarget(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            mini4k.PluginId,
            catalog.Channels,
            isChannelEnabled: _ => true);
        Assert.NotNull(ytRoute);
        Assert.Equal(youtube.PluginId, ytRoute!.PluginId);
    }

    [Fact]
    public void WatchHistoryService_ResolveResumePosition_ResetsCompletedItemsToZero()
    {
        Assert.Equal(42.5, WatchHistoryService.ResolveResumePosition(42.5, isCompleted: false));
        Assert.Equal(0, WatchHistoryService.ResolveResumePosition(120.0, isCompleted: true));
        Assert.Null(WatchHistoryService.ResolveResumePosition(null, isCompleted: false));
    }

    [Fact]
    public void WatchHistoryService_StreamUrlFromVideoWall_UsesCanonicalUrlId_AndCompletionOverride()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "hist-stream-url");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        var svc = new WatchHistoryService(_kernel, prefs);
        svc.Load();

        // HTTP(S) URLs passed from Video Wall "Open in Cinema" must never call Path.GetFullPath.
        Assert.True(svc.RecordLocalMediaVisit(
            "https://example.org/live/stream.m3u8",
            "Live Stream",
            "1080p",
            positionSeconds: 120,
            durationSeconds: 120,
            navigationKey: "s1",
            isCompletedOverride: true));

        var verify = new WatchHistoryService(_kernel, prefs);
        verify.Load();
        Assert.Single(verify.Document.Entries);
        var entry = verify.Document.Entries[0];
        Assert.StartsWith("url:", entry.Id);
        Assert.Equal("stream", entry.SourceKind);
        Assert.True(entry.IsCompleted);
        Assert.Equal(120, entry.PositionSeconds);
    }

    [Fact]
    public void DeepLinkRouter_SupportsSystemTheme()
    {
        Assert.Equal("system", DeepLinkRouter.Parse(["--theme", "system"]).Theme);
        Assert.Equal("system", DeepLinkRouter.Parse(["scena://route/settings-tab-1?theme=SYSTEM"]).Theme);
    }

    [Fact]
    public void ChannelCatalogService_LoadsUserPluginsDirectoryFallback()
    {
        RequireKernel();
        string userPlugins = Path.Combine(_tempDir, "user-plugins");
        string customDir = Path.Combine(userPlugins, "custom-demo");
        Directory.CreateDirectory(customDir);
        File.WriteAllText(Path.Combine(customDir, "plugin.json"), """
            {
              "id": "com.scenaplayer.plugin.custom-demo",
              "name": "Custom Demo",
              "homeURL": "https://demo.example.org/",
              "allowedHosts": ["demo.example.org"],
              "authHosts": [],
              "historyPatterns": ["/watch/"],
              "category": "international"
            }
            """);

        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog(explicitPluginsDir: Path.Combine(_tempDir, "missing-bundled"), explicitUserPluginsDir: userPlugins);
        Assert.Empty(catalog.LoadErrors);
        Assert.NotNull(catalog.FindByPluginId("com.scenaplayer.plugin.custom-demo"));
        Assert.Equal(3, catalog.Channels.Count); // Netflix + Prime Video + Custom Demo
    }

    public void Dispose()
    {
        _kernel.Dispose();
        try
        {
            Directory.Delete(_tempDir, recursive: true);
        }
        catch
        {
            // Ignore temp cleanup failure.
        }
    }
}
