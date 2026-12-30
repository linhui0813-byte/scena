using System.IO.Compression;
using System.Text;
using Scena.Windows.Services;
using Xunit;

namespace Scena.Windows.Tests;

public sealed class DeepLinkRouterTests
{
    [Theory]
    [InlineData("main-shell", "recently-enjoyed", null, null)]
    [InlineData("recently-enjoyed", "recently-enjoyed", null, null)]
    [InlineData("library", "library", null, null)]
    [InlineData("video-wall", "video-wall", null, null)]
    [InlineData("podcasts", "podcasts", null, null)]
    [InlineData("settings-tab-1", "settings-tab-1", null, 0)]
    [InlineData("settings-tab-2", "settings-tab-2", null, 1)]
    [InlineData("settings-tab-3", "settings-tab-3", null, 2)]
    [InlineData("settings-tab-4", "settings-tab-4", null, 3)]
    [InlineData("channel/youtube", "channel/youtube", "youtube", null)]
    [InlineData("channel/primevideo", "channel/primevideo", "primevideo", null)]
    public void Parse_RouteFlag_ResolvesExpectedRoute(
        string routeInput,
        string expectedRoute,
        string? expectedSlug,
        int? expectedSettingsTab)
    {
        var opts = DeepLinkRouter.Parse(["--route", routeInput]);
        Assert.Equal(expectedRoute, opts.Route);
        Assert.Equal(expectedSlug, opts.ChannelSlug);
        Assert.Equal(expectedSettingsTab, opts.SettingsTabIndex);
    }

    [Fact]
    public void Parse_UriAndThemeAndSupportDir_ExtractsAllOptions()
    {
        var opts = DeepLinkRouter.Parse([
            "scena://route/channel/kindle?theme=light",
            "--support-dir",
            @"C:\Temp\ScenaTestSupport",
        ]);

        Assert.Equal("channel/kindle", opts.Route);
        Assert.Equal("kindle", opts.ChannelSlug);
        Assert.Equal("light", opts.Theme);
        Assert.Equal(@"C:\Temp\ScenaTestSupport", opts.SupportDir);
    }

    [Fact]
    public void Parse_UnsafeChannelSlug_FallsBackToDefault()
    {
        var opts = DeepLinkRouter.Parse(["--route", "channel/../../etc/passwd"]);
        Assert.Equal(DeepLinkRouter.DefaultRoute, opts.Route);
        Assert.Null(opts.ChannelSlug);
    }

    [Fact]
    public void Parse_ThemeFlag_SupportsDarkAndLightOnly()
    {
        Assert.Equal("dark", DeepLinkRouter.Parse(["--theme", "dark"]).Theme);
        Assert.Equal("light", DeepLinkRouter.Parse(["--theme=LIGHT"]).Theme);
        Assert.Null(DeepLinkRouter.Parse(["--theme", "neon"]).Theme);
    }
}

public sealed class CoreKernelParityTests : IDisposable
{
    private readonly CoreKernelService _kernel = new();
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"scena-win-tests-{Guid.NewGuid():N}");

    public CoreKernelParityTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    private void RequireKernel()
    {
        Assert.True(_kernel.IsAvailable, _kernel.UnavailableReason ?? "Native Rust core DLL must be available for P/Invoke tests.");
    }

    [Fact]
    public void AbiVersion_MatchesExpectedOne()
    {
        RequireKernel();
        Assert.Equal(1u, _kernel.AbiVersion);
    }

    [Fact]
    public void AllBundled29ChannelManifests_ValidateThroughRustCore()
    {
        RequireKernel();
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();

        Assert.Empty(catalog.LoadErrors);
        Assert.Equal(31, catalog.Channels.Count); // 2 built-ins (Netflix, Prime Video) + 29 plugins
        Assert.Contains(catalog.Channels, c => c.PluginId == ChannelCatalogService.NetflixId && c.DrmProtected);
        Assert.Contains(catalog.Channels, c => c.PluginId == ChannelCatalogService.PrimeVideoId && c.DrmProtected);
        Assert.Contains(catalog.Channels, c => c.Slug == "youtube");
        Assert.Contains(catalog.Channels, c => c.Slug == "kindle");
        Assert.Contains(catalog.Channels, c => c.Slug == "weread");
        Assert.All(catalog.Channels, c => Assert.False(string.IsNullOrWhiteSpace(c.DataStoreUuid)));
        Assert.Equal(
            catalog.Channels.Count,
            catalog.Channels.Select(c => c.DataStoreUuid).Distinct(StringComparer.OrdinalIgnoreCase).Count());
    }

    [Fact]
    public void DeterministicUuid_IsStableAndMatchesRfcFormat()
    {
        RequireKernel();
        string first = _kernel.DeterministicUUID("com.scenaplayer.plugin.netflix");
        string second = _kernel.DeterministicUUID("COM.SCENAPLAYER.PLUGIN.NETFLIX ");
        Assert.Equal(first, second);
        Assert.Equal(36, first.Length);
        Assert.True(Guid.TryParse(first, out _));
        Assert.NotEqual(first, _kernel.DeterministicUUID("com.scenaplayer.plugin.primevideo"));
    }

    [Fact]
    public void DecideNavigation_AllowsChannelHost_OpensExternal_BlocksNonHttps()
    {
        RequireKernel();
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var youtube = catalog.FindBySlug("youtube")!;

        Assert.True(_kernel.DecideNavigation("https://www.youtube.com/watch?v=dQw4w9WgXcQ", youtube.Descriptor).IsAllowed);
        Assert.True(_kernel.DecideNavigation("https://accounts.google.com/signin", youtube.Descriptor).IsAllowed);

        var ext = _kernel.DecideNavigation("https://example.org/info", youtube.Descriptor);
        Assert.False(ext.IsAllowed);
        Assert.True(ext.ShouldOpenExternally);

        var extra = _kernel.DecideNavigation(
            "https://example.org/info",
            youtube.Descriptor,
            extraAllowedHosts: ["example.org"]);
        Assert.True(extra.IsAllowed);

        var blocked = _kernel.DecideNavigation("javascript:alert(1)", youtube.Descriptor);
        Assert.False(blocked.IsAllowed);
        Assert.False(blocked.ShouldOpenExternally);
    }

    [Fact]
    public void ParseWatchUrl_YoutubeKindleNetflixAndPrimeVideo()
    {
        RequireKernel();
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();

        var yt = catalog.FindBySlug("youtube")!;
        var ytItem = _kernel.ParseWatchURL(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42",
            "Sample Video - YouTube",
            null,
            yt.Descriptor);
        Assert.NotNull(ytItem);
        Assert.Equal("watch_dQw4w9WgXcQ", ytItem!.ContentID);
        Assert.Equal("https://www.youtube.com/watch?v=dQw4w9WgXcQ", ytItem.CanonicalURL);
        Assert.Equal("Sample Video", ytItem.Title);

        var ytCover = _kernel.ResolveCover(yt.Descriptor, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
        Assert.Equal("https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg", ytCover.TemplateCoverURL);
        Assert.True(ytCover.AllowsWebViewSnapshot);

        var kindle = catalog.FindBySlug("kindle")!;
        var kindleItem = _kernel.ParseWatchURL(
            "https://read.amazon.com/reader?asin=B08XYZ1234",
            "Great Book",
            null,
            kindle.Descriptor);
        Assert.NotNull(kindleItem);
        Assert.Contains("B08XYZ1234", kindleItem!.ContentID);
        Assert.Contains("asin=B08XYZ1234", kindleItem.CanonicalURL);

        var netflix = catalog.FindBySlug("netflix")!;
        var nfItem = _kernel.ParseWatchURL(
            "https://www.netflix.com/watch/81234567?trackId=99",
            "Example Film - Netflix",
            "https://occ-0-1.nflxso.net/cover.jpg",
            netflix.Descriptor);
        Assert.NotNull(nfItem);
        Assert.Equal("81234567", nfItem!.ContentID);
        var nfCover = _kernel.ResolveCover(netflix.Descriptor, "https://www.netflix.com/watch/81234567");
        Assert.True(nfCover.IsKnownDRMHost);
        Assert.False(nfCover.AllowsWebViewSnapshot);

        var prime = catalog.FindBySlug("primevideo")!;
        var primeGlobal = _kernel.ParseWatchURL(
            "https://www.primevideo.com/detail/B09PRIME123/ref=atv_hm",
            "Global Show - Prime Video",
            null,
            prime.Descriptor);
        Assert.NotNull(primeGlobal);
        Assert.Equal("B09PRIME123", primeGlobal!.ContentID);
        Assert.Equal("https://www.primevideo.com/detail/B09PRIME123", primeGlobal.CanonicalURL);

        var primeUs = _kernel.ParseWatchURL(
            "https://www.amazon.com/gp/video/detail/B09USPRIME1?autoplay=1",
            "US Movie - Amazon Prime Video",
            null,
            prime.Descriptor);
        Assert.NotNull(primeUs);
        Assert.Equal("B09USPRIME1", primeUs!.ContentID);
        Assert.Equal("https://www.amazon.com/gp/video/detail/B09USPRIME1", primeUs.CanonicalURL);

        var primeCover = _kernel.ResolveCover(prime.Descriptor, "https://www.primevideo.com/detail/B09PRIME123");
        Assert.True(primeCover.IsKnownDRMHost);
        Assert.False(primeCover.AllowsWebViewSnapshot);
    }

    [Fact]
    public void WatchHistory_LoadSaveAtomic_ProvenanceRanking_AndCorruptBackup()
    {
        RequireKernel();
        string historyFile = Path.Combine(_tempDir, "watch-history.json");

        var missing = _kernel.LoadWatchHistory(historyFile);
        Assert.False(missing.Exists);
        Assert.False(missing.Corrupt);

        var doc = missing.Document;
        doc.Entries.Add(new Models.WatchHistoryEntry
        {
            Id = _kernel.CanonicalEntryId("channel", pluginId: "com.scenaplayer.plugin.youtube", contentId: "watch_abc").EntryId,
            SourcePluginID = "com.scenaplayer.plugin.youtube",
            SourceKind = "webChannel",
            Title = "Test Clip",
            ResumeTarget = "https://www.youtube.com/watch?v=abc",
            ArtworkPathOrURL = "https://i.ytimg.com/vi/abc/hqdefault.jpg",
            CoverAspect = "landscape",
            CoverProvenance = "url_template",
            LastWatchedAt = "2026-12-29T10:00:00Z",
        });
        Assert.True(_kernel.SaveWatchHistory(historyFile, doc));

        var loaded = _kernel.LoadWatchHistory(historyFile);
        Assert.True(loaded.Exists);
        Assert.False(loaded.Corrupt);
        Assert.Single(loaded.Document.Entries);
        Assert.Equal("Test Clip", loaded.Document.Entries[0].Title);

        Assert.True(_kernel.ProvenanceRank("official_poster") > _kernel.ProvenanceRank("url_template"));
        Assert.True(_kernel.ProvenanceRank("url_template") > _kernel.ProvenanceRank("og_image"));
        Assert.True(_kernel.ProvenanceRank("og_image") > _kernel.ProvenanceRank("snapshot"));

        string corruptFile = Path.Combine(_tempDir, "corrupt-history.json");
        File.WriteAllText(corruptFile, "{not-valid-json");
        var corrupt = _kernel.LoadWatchHistory(corruptFile);
        Assert.True(corrupt.Corrupt);
        Assert.True(corrupt.Document.IsHistoryPaused);
        Assert.True(corrupt.BackupSucceeded);
    }

    [Fact]
    public void MediaFilenameAndNfo_ParseThroughRustCore()
    {
        RequireKernel();
        var ep = _kernel.ParseMediaFilename("Andor.S01E03.Reckoning.2160p.WEB-DL.mkv", 2026);
        Assert.Equal("episode", ep.Kind);
        Assert.Equal(1, ep.Season);
        Assert.Equal(3, ep.Episode);

        var nfo = _kernel.ParseNFO("""
            <movie>
              <title>Inception</title>
              <year>2010</year>
              <uniqueid type="imdb">tt1375666</uniqueid>
              <genre>Sci-Fi</genre>
            </movie>
            """);
        Assert.Equal("movie", nfo.RootKind);
        Assert.Equal("Inception", nfo.Title);
        Assert.Equal(2010, nfo.Year);
        Assert.Equal("tt1375666", nfo.ImdbID);
    }

    [Fact]
    public void ImdbSqliteImportLookupStatus_AndRatingsCachePins_RoundTrip()
    {
        RequireKernel();
        string gzPath = Path.Combine(_tempDir, "title.ratings.tsv.gz");
        string imdbDb = Path.Combine(_tempDir, "imdb_ratings.sqlite");
        using (var fs = File.Create(gzPath))
        using (var gz = new GZipStream(fs, CompressionLevel.Fastest))
        {
            byte[] tsv = Encoding.UTF8.GetBytes(
                "tconst\taverageRating\tnumVotes\n" +
                "tt1375666\t8.8\t2600000\n" +
                "tt0118694\t8.1\t175000\n");
            gz.Write(tsv, 0, tsv.Length);
        }

        long rows = _kernel.ImportIMDbGzip(gzPath, imdbDb, runDate: "2026-12-29", etag: "\"w1\"", minRows: 2);
        Assert.Equal(2, rows);

        var status = _kernel.GetIMDbStatus(imdbDb);
        Assert.True(status.Exists);
        Assert.Equal(2, status.RowCount);

        var hit = _kernel.LookupIMDbRating(imdbDb, "https://www.imdb.com/title/tt1375666/");
        Assert.True(hit.Found);
        Assert.Equal(8.8, hit.Record!.Rating, 1);

        var miss = _kernel.LookupIMDbRating(imdbDb, "tt9999999");
        Assert.False(miss.Found);

        string cacheDb = Path.Combine(_tempDir, "ratings_cache.sqlite");
        var opened = _kernel.OpenRatingsCache(cacheDb);
        Assert.NotNull(opened.HandleId);
        try
        {
            Assert.True(_kernel.PutPin(opened.HandleId!, new Models.UserPinRecord
            {
                SubjectKey = "movie:inception",
                ImdbId = "tt1375666",
                LockedAtEpoch = 1_700_000_000,
            }));
            var pin = _kernel.GetPin(opened.HandleId!, "movie:inception");
            Assert.NotNull(pin);
            Assert.Equal("tt1375666", pin!.ImdbId);
        }
        finally
        {
            _kernel.CloseRatingsCache(opened.HandleId!);
        }
    }

    [Fact]
    public void IsPathHidden_WindowsBackslashAndDriveCase_MatchesCorrectly()
    {
        RequireKernel();
        Assert.True(_kernel.IsPathHidden(@"C:\Media\Private\movie.mp4", [@"C:\Media\Private"]).Hidden);
        Assert.True(_kernel.IsPathHidden(@"C:\Media\Private\Sub\clip.mkv", ["c:/Media/Private/"]).Hidden);
        Assert.False(_kernel.IsPathHidden(@"C:\Media\Private2\movie.mp4", [@"C:\Media\Private"]).Hidden);
        Assert.True(_kernel.IsPathHidden(@"D:\Archive\film.mp4", [@"d:\"]).Hidden);
        Assert.True(_kernel.IsPathHidden(@"D:\Media\Private\movie.mp4", [@"d:\media\private"]).Hidden);
        Assert.True(_kernel.IsPathHidden(@"\\NAS\Media\Private\show.mkv", [@"\\nas\media\private"]).Hidden);
    }

    [Fact]
    public void WatchHistoryService_DeduplicatesPlayCountAndMergesConcurrentInstances()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "concurrent-support");
        var prefsA = new AppPreferencesStore(supportDir);
        prefsA.Load();
        var prefsB = new AppPreferencesStore(supportDir);
        prefsB.Load();

        var svcA = new WatchHistoryService(_kernel, prefsA);
        var svcB = new WatchHistoryService(_kernel, prefsB);
        svcA.Load();
        svcB.Load();

        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var yt = catalog.FindBySlug("youtube")!;
        var item1 = _kernel.ParseWatchURL(
            "https://www.youtube.com/watch?v=abc12345678",
            "Clip One - YouTube",
            null,
            yt.Descriptor)!;
        var item2 = _kernel.ParseWatchURL(
            "https://www.youtube.com/watch?v=xyz87654321",
            "Clip Two - YouTube",
            null,
            yt.Descriptor)!;

        // Same navigation key reported twice (load + NavigationCompleted) must count as 1 play.
        Assert.True(svcA.RecordWebChannelVisit(yt, item1, null, null, "pageA:nav-1-s0"));
        Assert.True(svcA.RecordWebChannelVisit(yt, item1, "https://i.ytimg.com/vi/abc12345678/hqdefault.jpg", "url_template", "pageA:nav-1-s0"));

        // Reopening the same item in a new page instance bumps PlayCount cleanly.
        Assert.True(svcA.RecordWebChannelVisit(yt, item1, null, null, "pageB:nav-1-s0"));

        // Second instance records a different video without clobbering instance A's entry.
        Assert.True(svcB.RecordWebChannelVisit(yt, item2, null, null, "pageC:nav-1-s0"));

        var verify = new WatchHistoryService(_kernel, prefsA);
        verify.Load();
        Assert.Equal(2, verify.Document.Entries.Count);
        var entry1 = verify.Document.Entries.Single(e => e.ResumeTarget.Contains("abc12345678"));
        Assert.Equal(2, entry1.PlayCount);
        Assert.Equal("https://i.ytimg.com/vi/abc12345678/hqdefault.jpg", entry1.ArtworkPathOrURL);
    }

    [Fact]
    public async Task WatchHistoryService_MutexTimeout_FailsClosedWithoutWriting()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "mutex-timeout-support");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        var svc = new WatchHistoryService(_kernel, prefs, mutexTimeout: TimeSpan.FromMilliseconds(100));
        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var yt = catalog.FindBySlug("youtube")!;
        var item = _kernel.ParseWatchURL(
            "https://www.youtube.com/watch?v=locktest123",
            "Lock Test - YouTube",
            null,
            yt.Descriptor)!;

        using var held = new ManualResetEventSlim(false);
        using var release = new ManualResetEventSlim(false);
        var holder = Task.Run(() =>
        {
            using var mutex = new Mutex(false, svc.MutexName);
            Assert.True(mutex.WaitOne(TimeSpan.FromSeconds(5)));
            try
            {
                held.Set();
                release.Wait(TimeSpan.FromSeconds(5));
            }
            finally
            {
                mutex.ReleaseMutex();
            }
        });

        Assert.True(held.Wait(TimeSpan.FromSeconds(5)));
        try
        {
            bool wrote = svc.RecordWebChannelVisit(yt, item, null, null, "p1:nav-1-s0");
            Assert.False(wrote);
            Assert.False(File.Exists(prefs.WatchHistoryPath));
            Assert.False(string.IsNullOrWhiteSpace(svc.StatusMessage));
        }
        finally
        {
            release.Set();
            await holder;
        }
    }

    [Fact]
    public void WatchHistoryService_PausedCorruptHistory_DoesNotCreateExtraBackups()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "corrupt-nobackup-spam");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        File.WriteAllText(prefs.WatchHistoryPath, "{broken-json");

        var svc = new WatchHistoryService(_kernel, prefs);
        svc.Load();
        Assert.True(svc.IsCorruptRecovery);
        Assert.True(svc.Document.IsHistoryPaused);

        var catalog = new ChannelCatalogService(_kernel);
        catalog.LoadCatalog();
        var yt = catalog.FindBySlug("youtube")!;
        var item = _kernel.ParseWatchURL(
            "https://www.youtube.com/watch?v=corrupt1234",
            "Clip - YouTube",
            null,
            yt.Descriptor)!;

        Assert.False(svc.RecordWebChannelVisit(yt, item, null, null, "p1:nav-1-s0"));
        Assert.False(svc.RecordWebChannelVisit(yt, item, null, null, "p1:nav-2-s0"));
        Assert.False(svc.RecordWebChannelVisit(yt, item, null, null, "p1:nav-3-s0"));
        svc.Load();
        svc.Load();

        var backups = Directory.GetFiles(supportDir, "watch-history.corrupt.*.json");
        Assert.Single(backups);
    }

    [Fact]
    public async Task PreferencesStore_UpdateMergesAcrossInstances_AndFailsClosedOnTimeout()
    {
        string supportDir = Path.Combine(_tempDir, "prefs-concurrent");
        var prefsA = new AppPreferencesStore(supportDir);
        var prefsB = new AppPreferencesStore(supportDir);
        prefsA.Load();
        prefsB.Load();

        Assert.True(prefsA.Update(p => p.LibraryFolders.Add(@"C:\Videos")));
        Assert.True(prefsB.Update(p => p.Theme = "light"));

        var verify = new AppPreferencesStore(supportDir);
        verify.Load();
        Assert.Equal("light", verify.Current.Theme);
        Assert.Contains(@"C:\Videos", verify.Current.LibraryFolders);

        var timed = new AppPreferencesStore(supportDir, mutexTimeout: TimeSpan.FromMilliseconds(100));
        timed.Load();
        using var held = new ManualResetEventSlim(false);
        using var release = new ManualResetEventSlim(false);
        var holder = Task.Run(() =>
        {
            using var mutex = new Mutex(false, timed.MutexName);
            Assert.True(mutex.WaitOne(TimeSpan.FromSeconds(5)));
            try
            {
                held.Set();
                release.Wait(TimeSpan.FromSeconds(5));
            }
            finally
            {
                mutex.ReleaseMutex();
            }
        });

        Assert.True(held.Wait(TimeSpan.FromSeconds(5)));
        try
        {
            Assert.False(timed.Update(p => p.Theme = "dark"));
        }
        finally
        {
            release.Set();
            await holder;
        }

        verify.Load();
        Assert.Equal("light", verify.Current.Theme);
        Assert.Contains(@"C:\Videos", verify.Current.LibraryFolders);
        Assert.Empty(Directory.GetFiles(supportDir, "preferences.json.*.tmp"));
    }

    [Fact]
    public void PreferencesStore_CorruptJson_FailsClosedAndPreservesFileBytes_WhileMissingStartsDefault()
    {
        string freshDir = Path.Combine(_tempDir, "prefs-fresh-default");
        var fresh = new AppPreferencesStore(freshDir);
        fresh.Load();
        Assert.True(fresh.Update(p => p.Theme = "light"));
        var freshVerify = new AppPreferencesStore(freshDir);
        freshVerify.Load();
        Assert.Equal("light", freshVerify.Current.Theme);

        string corruptDir = Path.Combine(_tempDir, "prefs-corrupt-preserve");
        var corrupt = new AppPreferencesStore(corruptDir);
        byte[] originalBytes = Encoding.UTF8.GetBytes("{corrupt-json");
        File.WriteAllBytes(corrupt.PreferencesPath, originalBytes);

        corrupt.Load();
        bool mutated = false;
        Assert.False(corrupt.Update(p =>
        {
            mutated = true;
            p.Theme = "light";
        }));
        Assert.False(mutated);
        Assert.Equal(originalBytes, File.ReadAllBytes(corrupt.PreferencesPath));

        byte[] nullBytes = Encoding.UTF8.GetBytes("null");
        File.WriteAllBytes(corrupt.PreferencesPath, nullBytes);
        Assert.False(corrupt.Update(p =>
        {
            mutated = true;
            p.Theme = "light";
        }));
        Assert.False(mutated);
        Assert.Equal(nullBytes, File.ReadAllBytes(corrupt.PreferencesPath));
        Assert.Empty(Directory.GetFiles(corruptDir, "preferences.json.*.tmp"));
    }

    [Fact]
    public void LocalLibraryService_DeduplicatesOverlappingFolders()
    {
        RequireKernel();
        string root = Path.Combine(_tempDir, "lib-root");
        string sub = Path.Combine(root, "Movies");
        Directory.CreateDirectory(sub);
        string movie = Path.Combine(sub, "Inception.2010.mkv");
        File.WriteAllBytes(movie, [0, 1, 2, 3]);

        var prefs = new AppPreferencesStore(Path.Combine(_tempDir, "lib-support"));
        prefs.Load();
        prefs.Current.LibraryFolders.Add(root);
        prefs.Current.LibraryFolders.Add(sub); // Overlapping subfolder

        var lib = new LocalLibraryService(_kernel, prefs);
        var items = lib.ScanFolders();
        Assert.Single(items);
        Assert.Equal("Inception", items[0].DisplayTitle);
    }

    [Fact]
    public void LocalizedStrings_ReturnsFallbackWhenReswMissing()
    {
        Assert.Equal("Library", LocalizedStrings.Get("nav_librarySection", "Library"));
        Assert.Equal("CustomFallback", LocalizedStrings.Get("nonexistent_key_xyz", "CustomFallback"));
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
