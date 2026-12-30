using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;
using Scena.Windows.Models;
using Scena.Windows.Services;
using Xunit;

namespace Scena.Windows.Tests;

public sealed class RemR4WindowsTests : IDisposable
{
    private readonly string _tempDir;
    private readonly CoreKernelService _kernel;

    public RemR4WindowsTests()
    {
        _tempDir = Path.Combine(Path.GetTempPath(), $"scena-r4-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(_tempDir);
        _kernel = new CoreKernelService();
    }

    public void Dispose()
    {
        _kernel.Dispose();
        try { Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    private static string FindRepoRoot()
    {
        DirectoryInfo? dir = new(AppContext.BaseDirectory);
        for (int i = 0; i < 10 && dir is not null; i++)
        {
            if (File.Exists(Path.Combine(dir.FullName, "spina.toml"))
                && Directory.Exists(Path.Combine(dir.FullName, "apps", "windows")))
            {
                return dir.FullName;
            }
            dir = dir.Parent;
        }
        dir = new DirectoryInfo(Directory.GetCurrentDirectory());
        for (int i = 0; i < 10 && dir is not null; i++)
        {
            if (File.Exists(Path.Combine(dir.FullName, "spina.toml"))
                && Directory.Exists(Path.Combine(dir.FullName, "apps", "windows")))
            {
                return dir.FullName;
            }
            dir = dir.Parent;
        }
        throw new InvalidOperationException("Could not locate Scena repository root.");
    }

    // X-07: build-windows.ps1 defaults -Publish to self-contained with -FrameworkDependent opt-out.
    [Fact]
    public void BuildScript_DefaultsPublishToSelfContainedWithOptOut()
    {
        string scriptPath = Path.Combine(FindRepoRoot(), "apps", "windows", "scripts", "build-windows.ps1");
        string script = File.ReadAllText(scriptPath);
        Assert.Contains("[switch]$FrameworkDependent", script);
        Assert.Contains("elseif ($SelfContained -or $Publish)", script);
        Assert.Contains("-p:WindowsAppSDKSelfContained=true", script);
        Assert.Contains("-p:WindowsAppSDKSelfContained=false", script);
    }

    // D-G2d / D-G3: StreamUrlResolver validation, yt-dlp JSON extraction, and graceful fallback.
    [Fact]
    public async Task StreamUrlResolver_ValidatesAndResolvesWithYtDlpAndFallback()
    {
        Assert.False(StreamUrlResolver.ValidateStreamUrl("file:///etc/passwd", out _, out _));
        Assert.False(StreamUrlResolver.ValidateStreamUrl("https://user:pass@example.com/a.m3u8", out _, out _));
        Assert.False(StreamUrlResolver.ValidateStreamUrl("javascript:alert(1)", out _, out _));
        Assert.True(StreamUrlResolver.ValidateStreamUrl("https://example.com/live.m3u8", out _, out _));

        // Direct url extraction from yt-dlp JSON.
        var direct = await StreamUrlResolver.ResolveAsync(
            "https://example.com/watch?v=1",
            preferYtDlp: true,
            probeOverride: _ => Task.FromResult(new YtDlpProbeResult(true, "yt-dlp", "2026.01.01", null)),
            fetchOverride: (_, _, _) => Task.FromResult<(bool, JsonDocument?, string?)>(
                (true, JsonDocument.Parse("""{"url":"https://cdn.example.com/video.mp4","title":"Sample","duration":42.5,"thumbnail":"https://cdn.example.com/thumb.jpg"}"""), null)));
        Assert.True(direct.Ok);
        Assert.True(direct.UsedYtDlp);
        Assert.Equal("https://cdn.example.com/video.mp4", direct.StreamUrl);
        Assert.Equal("Sample", direct.Title);
        Assert.Equal(42.5, direct.DurationSeconds);

        // Fallback when yt-dlp is unavailable.
        var fallback = await StreamUrlResolver.ResolveAsync(
            "https://example.com/direct.m3u8",
            preferYtDlp: true,
            probeOverride: _ => Task.FromResult(new YtDlpProbeResult(false, null, null, "not found")));
        Assert.True(fallback.Ok);
        Assert.False(fallback.UsedYtDlp);
        Assert.Equal("https://example.com/direct.m3u8", fallback.StreamUrl);

        // Fallback for requested_formats array when top-level url is absent.
        using var fmtDoc = JsonDocument.Parse("""{"requested_formats":[{"url":"https://cdn.example.com/v1080.mp4"}],"title":"Fmt"}""");
        var fmtRes = StreamUrlResolver.ExtractFromMetadataJson("https://example.com/page", fmtDoc.RootElement);
        Assert.True(fmtRes.UsedYtDlp);
        Assert.Equal("https://cdn.example.com/v1080.mp4", fmtRes.StreamUrl);

        // Rejects invalid scheme cleanly.
        var bad = await StreamUrlResolver.ResolveAsync("ftp://example.com/movie.mp4");
        Assert.False(bad.Ok);
    }

    // D-G2e: ScrubThumbnailService LRU cache, bucket quantization, and remote fallback.
    [Fact]
    public async Task ScrubThumbnailService_CachesBoundedLruAndSkipsRemote()
    {
        string mediaFile = Path.Combine(_tempDir, "clip.mp4");
        File.WriteAllBytes(mediaFile, [0, 1, 2, 3]);
        int calls = 0;
        using var svc = new ScrubThumbnailService(
            maxEntries: 4,
            throttleMs: 0,
            extractorOverride: (_, sec, _) =>
            {
                calls++;
                return Task.FromResult<byte[]?>([(byte)((int)sec & 0xFF), 1, 2]);
            });

        // Remote URL returns null without invoking extractor.
        Assert.Null(await svc.RequestThumbnailAsync("https://example.com/stream.m3u8", 10, 100));
        Assert.Equal(0, calls);

        var first = await svc.RequestThumbnailAsync(mediaFile, 2.1, 120);
        Assert.NotNull(first);
        Assert.Equal(1, calls);

        // Same bucket hits cache.
        var hit = await svc.RequestThumbnailAsync(mediaFile, 2.9, 120);
        Assert.Equal(first, hit);
        Assert.Equal(1, calls);

        // Exceed LRU bound (4 entries).
        for (int i = 1; i <= 5; i++)
        {
            await svc.RequestThumbnailAsync(mediaFile, i * 10, 120);
        }
        Assert.Equal(4, svc.CachedCount);
        Assert.False(svc.TryGetCached(mediaFile, 2, out _));
    }

    // D-G2f: AudioDeviceMonitorService debounces events and formats OSD copy cleanly.
    [Fact]
    public async Task AudioDeviceMonitorService_DebouncesAndFormatsOsd()
    {
        using var monitor = new AudioDeviceMonitorService(debounceMs: 60);
        var received = new List<AudioDeviceChangeEvent>();
        monitor.DeviceChanged += (_, ev) => received.Add(ev);

        monitor.ReportChange(AudioDeviceChangeKind.Added, "dev-1");
        monitor.ReportChange(AudioDeviceChangeKind.DefaultChanged, "dev-2");
        await Task.Delay(200);

        Assert.Single(received);
        Assert.Equal(AudioDeviceChangeKind.DefaultChanged, received[0].Kind);
        Assert.Equal("dev-2", received[0].DeviceId);
        Assert.False(string.IsNullOrWhiteSpace(AudioDeviceMonitorService.FormatOsdMessage(received[0])));

        if (!OperatingSystem.IsWindows())
        {
            Assert.False(monitor.Start());
        }
    }

    // D-G4: FeedConfigStore, TasteProfileStore, and FavoritesStore (with legacy WallTube\Favorites migration).
    [Fact]
    public void VideoWallStores_PersistFeedsTasteAndMigrateLegacyFavorites()
    {
        var prefs = new AppPreferencesStore(_tempDir);
        prefs.Load();
        var wall = new VideoWallService(prefs);
        Assert.NotNull(wall.AddTile("Local Tile", Path.Combine(_tempDir, "a.mp4"), "local"));

        // FeedConfigStore persists alongside tiles inside video-wall.json.
        var feeds = new FeedConfigStore(wall);
        var addedFeed = feeds.AddOrUpdateFeed("Tech Talks", "https://example.com/feed", ["tech", "talks"], dailyCount: 16, maxHeight: 720, deliveryMode: "streamLive");
        Assert.NotNull(addedFeed);
        Assert.Single(feeds.Feeds);
        var reloadedWall = new VideoWallService(prefs);
        Assert.True(reloadedWall.Load());
        Assert.Single(reloadedWall.Document.Tiles);
        Assert.Single(reloadedWall.Document.Feeds);
        Assert.Equal(16, reloadedWall.Document.Feeds[0].DailyCount);
        Assert.Equal(720, reloadedWall.Document.Feeds[0].MaxHeight);
        Assert.True(feeds.SetFeedEnabled(addedFeed!.Id, false));
        Assert.False(feeds.Feeds[0].Enabled);
        Assert.True(feeds.RemoveFeed(addedFeed.Id));
        Assert.Empty(feeds.Feeds);

        // TasteProfileStore weights: +2 fav, +1 bookmark, -1 trash.
        var taste = new TasteProfileStore(prefs);
        Assert.True(taste.RecordFavorite(["sci-fi"], "ChannelA"));
        Assert.True(taste.RecordBookmark(["sci-fi", "doc"], "ChannelA"));
        Assert.True(taste.RecordTrash(["doc"], "ChannelB"));
        Assert.Equal(6.0, taste.ScoreCandidate(["sci-fi"], "ChannelA"));
        Assert.Equal(-1.0, taste.ScoreCandidate(["doc"], "ChannelB"));
        var tasteReload = new TasteProfileStore(prefs);
        Assert.True(tasteReload.Load());
        Assert.Equal(6.0, tasteReload.ScoreCandidate(["sci-fi"], "ChannelA"));
        Assert.True(tasteReload.Reset());
        Assert.Equal(0, tasteReload.SignalCount);

        // FavoritesStore fallback scan + non-destructive migration from legacy WallTube\Favorites.
        string primaryFav = Path.Combine(_tempDir, "Movies", "Scena", "Favorites");
        string legacyFav = Path.Combine(_tempDir, "Movies", "WallTube", "Favorites");
        Directory.CreateDirectory(legacyFav);
        string legacyVideo = Path.Combine(legacyFav, "clip.mp4");
        string legacyMeta = Path.Combine(legacyFav, "clip.info.json");
        File.WriteAllText(legacyVideo, "video");
        File.WriteAllText(legacyMeta, """{"title":"Clip"}""");

        var favStore = new FavoritesStore(primaryFav, [legacyFav]);
        var beforeMigrate = favStore.ScanFavorites();
        Assert.Single(beforeMigrate);
        Assert.True(beforeMigrate[0].FromLegacyFolder);

        int migrated = favStore.MigrateLegacyFavoritesIfNeeded();
        Assert.Equal(1, migrated);
        Assert.True(File.Exists(Path.Combine(primaryFav, "clip.mp4")));
        Assert.True(File.Exists(Path.Combine(primaryFav, "clip.info.json")));
        // Legacy source preserved (non-destructive).
        Assert.True(File.Exists(legacyVideo));

        var afterMigrate = favStore.ScanFavorites();
        Assert.Single(afterMigrate);
        Assert.False(afterMigrate[0].FromLegacyFolder);
    }

    // D-G5: LocalMediaMetadataExtractor cache path stability & non-destructive sidecar precedence.
    [Fact]
    public void LocalMediaMetadataExtractor_AppliesMetadataWithoutOverridingSidecarPoster()
    {
        string cacheDir = Path.Combine(_tempDir, "ThumbCache");
        Directory.CreateDirectory(cacheDir);
        string cachedThumb = Path.Combine(cacheDir, "thumb.jpg");
        File.WriteAllBytes(cachedThumb, [0xFF, 0xD8, 0xFF]);

        string key1 = LocalMediaMetadataExtractor.GetThumbnailCachePath(cacheDir, "/media/movie.mp4", 1000, 12345);
        string key2 = LocalMediaMetadataExtractor.GetThumbnailCachePath(cacheDir, "/media/movie.mp4", 1000, 12345);
        string key3 = LocalMediaMetadataExtractor.GetThumbnailCachePath(cacheDir, "/media/movie.mp4", 2000, 12345);
        Assert.Equal(key1, key2);
        Assert.NotEqual(key1, key3);

        var withoutSidecar = new LocalMediaItem { FilePath = "/media/a.mp4", DisplayTitle = "A" };
        LocalMediaMetadataExtractor.ApplyExtractedMetadata(
            withoutSidecar,
            new ExtractedMediaMetadata(125.0, 1920, 1080, "Embedded A", "Artist", "Album", 2024, cachedThumb));
        Assert.Equal(125.0, withoutSidecar.DurationSeconds);
        Assert.Equal(1920u, withoutSidecar.VideoWidth);
        Assert.Equal("Artist", withoutSidecar.EmbeddedArtist);
        Assert.Equal(cachedThumb, withoutSidecar.EffectiveArtworkPath);

        var withSidecar = new LocalMediaItem { FilePath = "/media/b.mp4", DisplayTitle = "B", PosterPath = "/media/poster.jpg" };
        LocalMediaMetadataExtractor.ApplyExtractedMetadata(
            withSidecar,
            new ExtractedMediaMetadata(90.0, 1280, 720, CachedThumbnailPath: cachedThumb));
        Assert.Equal("/media/poster.jpg", withSidecar.EffectiveArtworkPath);
        Assert.Null(withSidecar.ThumbnailCachePath);
    }

    // X-14f: All 32 monochrome channel SVGs exist in Assets/ChannelSymbols and parse cleanly.
    [Fact]
    public void ChannelSymbols_All32MonochromeSvgsExistAndParse()
    {
        string repoRoot = FindRepoRoot();
        string winDir = Path.Combine(repoRoot, "apps", "windows", "Assets", "ChannelSymbols");
        string linuxDir = Path.Combine(repoRoot, "apps", "linux", "assets", "channel-symbols");

        var winFiles = Directory.GetFiles(winDir, "*.svg").Select(p => Path.GetFileName(p)!).OrderBy(n => n).ToList();
        var linuxFiles = Directory.GetFiles(linuxDir, "*.svg").Select(p => Path.GetFileName(p)!).OrderBy(n => n).ToList();

        Assert.Equal(32, winFiles.Count);
        Assert.Equal(linuxFiles, winFiles);

        foreach (string file in winFiles)
        {
            string xml = File.ReadAllText(Path.Combine(winDir, file));
            var parsed = ChannelIconService.ParseSvg(xml);
            Assert.NotNull(parsed);
            Assert.NotEmpty(parsed!.Shapes);
        }
    }

    // X-14d2: Windows CLI parity for --ratings, --library-scan, --podcasts-list, --add-channel.
    [Fact]
    public void CliRunner_SupportsParityCommandsWithJson()
    {
        Assert.True(CliRunner.IsHeadlessCliInvocation(["--ratings", "Inception"]));
        Assert.True(CliRunner.IsHeadlessCliInvocation(["--library-scan", _tempDir]));
        Assert.True(CliRunner.IsHeadlessCliInvocation(["--podcasts-list"]));
        Assert.True(CliRunner.IsHeadlessCliInvocation(["--add-channel", "Demo", "https://example.com"]));

        // --podcasts-list succeeds even without native core.
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            int rc = CliRunner.Execute(["--podcasts-list", "--json"], sw, ew, _tempDir);
            Assert.Equal(0, rc);
            using var doc = JsonDocument.Parse(sw.ToString());
            Assert.True(doc.RootElement.GetProperty("ok").GetBoolean());
            Assert.Equal(0, doc.RootElement.GetProperty("count").GetInt32());
        }

        // Validation errors return exit code 2.
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            Assert.Equal(2, CliRunner.Execute(["--ratings", "--json"], sw, ew, _tempDir));
        }
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            Assert.Equal(2, CliRunner.Execute(["--library-scan", "--json"], sw, ew, _tempDir));
        }
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            Assert.Equal(2, CliRunner.Execute(["--add-channel", "Bad", "http://insecure.example.com", "--json"], sw, ew, _tempDir));
        }

        // Missing directory returns exit code 1.
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            Assert.Equal(1, CliRunner.Execute(["--library-scan", Path.Combine(_tempDir, "missing"), "--json"], sw, ew, _tempDir));
        }

        if (!_kernel.IsAvailable)
        {
            return;
        }

        // --library-scan with a real file.
        string mediaDir = Path.Combine(_tempDir, "Media");
        Directory.CreateDirectory(mediaDir);
        File.WriteAllText(Path.Combine(mediaDir, "Inception.2010.mkv"), "stub");
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            int rc = CliRunner.Execute(["--library-scan", mediaDir, "--json"], sw, ew, _tempDir);
            Assert.Equal(0, rc);
            using var doc = JsonDocument.Parse(sw.ToString());
            Assert.True(doc.RootElement.GetProperty("ok").GetBoolean());
            Assert.Equal(1, doc.RootElement.GetProperty("count").GetInt32());
        }

        // --ratings returns structured JSON payload.
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            int rc = CliRunner.Execute(["--ratings", "Inception", "--year", "2010", "--json"], sw, ew, _tempDir);
            Assert.Equal(0, rc);
            using var doc = JsonDocument.Parse(sw.ToString());
            Assert.True(doc.RootElement.GetProperty("ok").GetBoolean());
            Assert.Equal("Inception", doc.RootElement.GetProperty("query").GetString());
        }

        // --add-channel persists custom HTTPS channel into channels-state.json.
        using (var sw = new StringWriter())
        using (var ew = new StringWriter())
        {
            int rc = CliRunner.Execute(["--add-channel", "Demo Channel", "https://example.org", "--json"], sw, ew, _tempDir);
            Assert.Equal(0, rc);
            using var doc = JsonDocument.Parse(sw.ToString());
            Assert.True(doc.RootElement.GetProperty("ok").GetBoolean());
            Assert.Equal("com.scenaplayer.plugin.custom.demo-channel", doc.RootElement.GetProperty("id").GetString());
        }
    }

    // X-14e2: Conditional If-None-Match (ETag) caching + background minInterval gating.
    [Fact]
    public async Task UpdateCheckerService_UsesConditionalETagAndRespectsInterval()
    {
        int calls = 0;
        string? seenIfNoneMatch = null;
        using var client = new HttpClient(new StubHandler(req =>
        {
            calls++;
            seenIfNoneMatch = req.Headers.TryGetValues("If-None-Match", out var vals) ? string.Join(",", vals) : null;
            if (seenIfNoneMatch == "\"v0.2.0-etag\"")
            {
                return new HttpResponseMessage(HttpStatusCode.NotModified);
            }
            var resp = new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""{"tag_name":"v0.2.0","html_url":"https://github.com/xiaolai/scena/releases/tag/v0.2.0"}"""),
            };
            resp.Headers.ETag = new System.Net.Http.Headers.EntityTagHeaderValue("\"v0.2.0-etag\"");
            return resp;
        }));

        var t0 = new DateTimeOffset(2026, 12, 30, 12, 0, 0, TimeSpan.Zero);
        var first = await UpdateCheckerService.CheckInBackgroundIfDueAsync(
            _tempDir,
            minInterval: TimeSpan.FromHours(24),
            currentVersion: "0.1.4",
            apiUrl: "https://api.example.test/latest",
            httpClient: client,
            nowUtcOverride: t0);
        Assert.NotNull(first);
        Assert.True(first!.Succeeded);
        Assert.True(first.HasUpdate);
        Assert.False(first.NotModified);
        Assert.Equal("\"v0.2.0-etag\"", first.ETag);
        Assert.Equal(1, calls);

        // Within interval -> skipped without network call.
        var skipped = await UpdateCheckerService.CheckInBackgroundIfDueAsync(
            _tempDir,
            minInterval: TimeSpan.FromHours(24),
            currentVersion: "0.1.4",
            apiUrl: "https://api.example.test/latest",
            httpClient: client,
            nowUtcOverride: t0.AddHours(1));
        Assert.Null(skipped);
        Assert.Equal(1, calls);

        // After interval -> sends If-None-Match and handles 304 Not Modified cleanly.
        var revalidated = await UpdateCheckerService.CheckInBackgroundIfDueAsync(
            _tempDir,
            minInterval: TimeSpan.FromHours(24),
            currentVersion: "0.1.4",
            apiUrl: "https://api.example.test/latest",
            httpClient: client,
            nowUtcOverride: t0.AddHours(25));
        Assert.NotNull(revalidated);
        Assert.True(revalidated!.Succeeded);
        Assert.True(revalidated.NotModified);
        Assert.True(revalidated.HasUpdate);
        Assert.Equal("v0.2.0", revalidated.TagName);
        Assert.Equal("\"v0.2.0-etag\"", seenIfNoneMatch);
        Assert.Equal(2, calls);
    }

    // X-14h: Tray animation suspension policy gates on lock, sleep, fullscreen, reduced motion, and battery saver.
    [Fact]
    public void TrayAnimationSuspensionState_RespectsAllSuspensionGates()
    {
        var active = new TrayAnimationSuspensionState(true, true, false, false, false, false, false);
        Assert.True(active.ShouldAnimate);
        Assert.False((active with { IsPlaying = false }).ShouldAnimate);
        Assert.False((active with { UserEnabled = false }).ShouldAnimate);
        Assert.False((active with { IsFullscreen = true }).ShouldAnimate);
        Assert.False((active with { IsSessionLocked = true }).ShouldAnimate);
        Assert.False((active with { IsSystemSuspended = true }).ShouldAnimate);
        Assert.False((active with { ReducedMotion = true }).ShouldAnimate);
        Assert.False((active with { IsBatterySaver = true }).ShouldAnimate);
    }

    // X-13b: Production C# files must contain ZERO inline IsChinese ? / zh ? ternaries.
    [Fact]
    public void LocalizationLint_NoInlineChineseTernariesInProductionSource()
    {
        string winDir = Path.Combine(FindRepoRoot(), "apps", "windows");
        var regex = new Regex(@"\b(?:Services\.)?(?:LocalizedStrings\.)?(?:IsChinese|zh)\s*\?", RegexOptions.CultureInvariant);
        var violations = new List<string>();

        foreach (string file in Directory.EnumerateFiles(winDir, "*.cs", SearchOption.AllDirectories))
        {
            string rel = Path.GetRelativePath(winDir, file).Replace('\\', '/');
            if (rel.StartsWith("Scena.Windows.Tests/", StringComparison.OrdinalIgnoreCase)
                || rel.StartsWith("Generated/", StringComparison.OrdinalIgnoreCase)
                || rel.StartsWith("bin/", StringComparison.OrdinalIgnoreCase)
                || rel.StartsWith("obj/", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            string[] lines = File.ReadAllLines(file);
            for (int i = 0; i < lines.Length; i++)
            {
                if (regex.IsMatch(lines[i]))
                {
                    violations.Add($"{rel}:{i + 1}: {lines[i].Trim()}");
                }
            }
        }

        Assert.True(
            violations.Count == 0,
            "Found inline IsChinese?/zh? ternaries in production C# files:\n" + string.Join("\n", violations));
    }

    private sealed class StubHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(respond(request));
    }
}
