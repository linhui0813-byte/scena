using System.Xml.Linq;
using Scena.Windows.Models;
using Scena.Windows.Services;
using Xunit;

namespace Scena.Windows.Tests;

public sealed class CraftC1WindowsTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"scena-craftc1-tests-{Guid.NewGuid():N}");

    public CraftC1WindowsTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    private static string LocateWindowsAppRoot()
    {
        DirectoryInfo? current = new(AppContext.BaseDirectory);
        for (int depth = 0; depth < 10 && current is not null; depth++)
        {
            string candidate = Path.Combine(current.FullName, "apps", "windows", "Assets", "ChannelSymbols");
            if (Directory.Exists(candidate))
            {
                return Path.Combine(current.FullName, "apps", "windows");
            }
            string direct = Path.Combine(current.FullName, "Assets", "ChannelSymbols");
            if (Directory.Exists(direct))
            {
                return current.FullName;
            }
            current = current.Parent;
        }
        throw new DirectoryNotFoundException("Could not locate apps/windows/Assets/ChannelSymbols.");
    }

    [Fact]
    public void ChannelIconService_ParsesAllBuiltInAndPluginSvgs_IncludingEllipseRotateAndEvenOdd()
    {
        string appRoot = LocateWindowsAppRoot();
        string symbolsDir = Path.Combine(appRoot, "Assets", "ChannelSymbols");
        foreach (string required in new[] { "netflix", "primevideo", "douban", "imdb" })
        {
            string path = Path.Combine(symbolsDir, $"{required}.svg");
            Assert.True(File.Exists(path), $"Missing required SVG: {path}");
            var parsed = ChannelIconService.GetParsedIcon(required, appRoot);
            Assert.NotNull(parsed);
            Assert.NotEmpty(parsed!.Shapes);
        }

        // Netflix uses filled paths; IMDb uses evenodd fill rule; Douban uses stroked path + rect.
        var netflix = ChannelIconService.GetParsedIcon("com.scenaplayer.plugin.netflix", appRoot)!;
        Assert.Equal(3, netflix.Shapes.Count);
        Assert.All(netflix.Shapes, s => Assert.True(s.UsesFill));

        var imdb = ChannelIconService.GetParsedIcon("imdb", appRoot)!;
        Assert.Contains(imdb.Shapes, s => s.FillEvenOdd);

        var douban = ChannelIconService.GetParsedIcon("douban", appRoot)!;
        Assert.Contains(douban.Shapes, s => s.Kind == ChannelSvgShapeKind.Rect && s.UsesStroke);

        // Verify all 29 bundled plugin icons parse cleanly (including apple-music rotated ellipses).
        string pluginsRoot = Path.GetFullPath(Path.Combine(appRoot, "..", "..", "plugins", "streaming", "channels"));
        Assert.True(Directory.Exists(pluginsRoot));
        var pluginDirs = Directory.GetDirectories(pluginsRoot)
            .Where(d => File.Exists(Path.Combine(d, "icon.svg")))
            .ToList();
        Assert.Equal(29, pluginDirs.Count);

        foreach (string dir in pluginDirs)
        {
            string slug = Path.GetFileName(dir);
            var parsed = ChannelIconService.GetParsedIcon(slug, appRoot);
            Assert.NotNull(parsed);
            Assert.NotEmpty(parsed!.Shapes);
        }

        var appleMusic = ChannelIconService.GetParsedIcon("apple-music", appRoot)!;
        Assert.Contains(appleMusic.Shapes, s => s.Kind == ChannelSvgShapeKind.Ellipse && s.Rotate is { Angle: -18 });
    }

    [Fact]
    public void ChannelIconService_SupportsPolygon_HandlesInvalidXmlAndUnsafeTintHex()
    {
        var polyDoc = ChannelIconService.ParseSvg("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
              <polygon points="12,2 22,20 2,20" fill="currentColor" />
            </svg>
            """);
        Assert.NotNull(polyDoc);
        Assert.Single(polyDoc!.Shapes);
        Assert.Equal(ChannelSvgShapeKind.Polygon, polyDoc.Shapes[0].Kind);
        Assert.True(polyDoc.Shapes[0].UsesFill);

        Assert.Null(ChannelIconService.ParseSvg(""));
        Assert.Null(ChannelIconService.ParseSvg("<not-svg><path d='M0 0'/></not-svg>"));
        Assert.Null(ChannelIconService.ParseSvg("<svg><broken"));
        Assert.Null(ChannelIconService.ResolveSvgPath("../secret", LocateWindowsAppRoot()));

        Assert.Equal("primevideo", ChannelIconService.NormalizeSlug("com.scenaplayer.plugin.prime-video"));
        Assert.Equal("qq-music", ChannelIconService.NormalizeSlug("com.scenaplayer.plugin.qqmusic"));
        Assert.Equal("<path fill=\"#12AB34\"/>", ChannelIconService.TintSvgXml("<path fill=\"currentColor\"/>", "#12AB34"));
        Assert.Equal("<path fill=\"#FFFFFF\"/>", ChannelIconService.TintSvgXml("<path fill=\"currentColor\"/>", "javascript:bad"));
    }

    [Fact]
    public void SubtitleOverlayHelper_SleepTimerAndAbLoopBadgeStates_AndStyleSpec()
    {
        Assert.False(SubtitleOverlayHelper.ComputeHasSleepTimer(false, null));
        Assert.False(SubtitleOverlayHelper.ComputeHasSleepTimer(false, "Off"));
        Assert.False(SubtitleOverlayHelper.ComputeHasSleepTimer(false, "关闭"));
        Assert.True(SubtitleOverlayHelper.ComputeHasSleepTimer(false, "15m"));
        Assert.True(SubtitleOverlayHelper.ComputeHasSleepTimer(true, "Off"));

        Assert.False(SubtitleOverlayHelper.ComputeHasAbLoop(null, null));
        Assert.True(SubtitleOverlayHelper.ComputeHasAbLoop(12, null));
        Assert.True(SubtitleOverlayHelper.ComputeHasAbLoop(12, 48));
        Assert.Equal("A 00:12", SubtitleOverlayHelper.FormatAbLoopBadge(12, null));
        Assert.Equal("00:12–00:48", SubtitleOverlayHelper.FormatAbLoopBadge(12, 48));

        var prefs = new AppPreferences
        {
            SubtitleFontFamily = "Microsoft YaHei UI",
            SubtitleFontSize = 32,
            SubtitleFontWeight = "bold",
            SubtitleTextColor = "yellow",
            SubtitleBackdropStyle = "highContrastBox",
            SubtitleVerticalPosition = "top",
            SubtitleVerticalMarginPercent = 14,
            SecondarySubtitleTopAnchored = true,
        };
        var spec = SubtitleOverlayHelper.ResolveStyleSpec(prefs);
        Assert.Equal("Microsoft YaHei UI", spec.FontFamily);
        Assert.Equal(32, spec.FontSize);
        Assert.Equal(25, spec.SecondaryFontSize);
        Assert.Equal("bold", spec.FontWeight);
        Assert.Equal("#FFE066", spec.TextColorHex);
        Assert.Equal("highContrastBox", spec.BackdropStyle);
        Assert.Equal("top", spec.VerticalPosition);
        Assert.Equal(14, spec.VerticalMarginPercent);
        Assert.True(spec.SecondaryTopAnchored);

        // Extreme clamping check.
        prefs.SubtitleFontSize = 200;
        prefs.SubtitleVerticalMarginPercent = 99;
        var clamped = SubtitleOverlayHelper.ResolveStyleSpec(prefs);
        Assert.Equal(72, clamped.FontSize);
        Assert.Equal(30, clamped.VerticalMarginPercent);
    }

    [Fact]
    public void LibraryGroupingHelper_GroupsTvShowsWithUnwatchedCount_AndDrillsInBySeason()
    {
        var items = new List<LocalMediaItem>
        {
            new() { FilePath = @"C:\media\show\S01E01.mkv", FileName = "S01E01.mkv", DisplayTitle = "Signal Horizon", Kind = "episode", Season = 1, Episode = 1, EpisodeTitle = "Pilot", ImdbRating = 8.4 },
            new() { FilePath = @"C:\media\show\S01E02.mkv", FileName = "S01E02.mkv", DisplayTitle = "Signal Horizon", Kind = "episode", Season = 1, Episode = 2, EpisodeTitle = "Drift", ImdbRating = 8.8 },
            new() { FilePath = @"C:\media\show\S02E01.mkv", FileName = "S02E01.mkv", DisplayTitle = "Signal Horizon", Kind = "episode", Season = 2, Episode = 1, EpisodeTitle = "Echo", ImdbRating = 9.0 },
            new() { FilePath = @"C:\media\movie.mkv", FileName = "movie.mkv", DisplayTitle = "Glass Harbor", Kind = "movie", Year = 2025, ImdbRating = 7.9 },
        };

        var history = LibraryGroupingHelper.BuildLocalHistoryLookup(
        [
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = @"C:\media\show\S01E01.mkv", IsCompleted = true, PositionSeconds = 2400, DurationSeconds = 2400 },
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = @"C:\media\movie.mkv", IsCompleted = false, PositionSeconds = 1800, DurationSeconds = 7200 },
        ]);
        var pins = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { LibraryGroupingHelper.NormalizeMediaKey(@"C:\media\movie.mkv") };

        var allCards = LibraryGroupingHelper.BuildLibraryCards(items, history, pins, "all", "", null, null, isChineseOverride: false);
        Assert.Equal(2, allCards.Count);
        var showCard = allCards.Single(c => c.IsShowGroup);
        Assert.Equal("Signal Horizon", showCard.DisplayTitle);
        Assert.Equal(3, showCard.EpisodeCount);
        Assert.Equal(2, showCard.UnwatchedCount);
        Assert.Equal(2, showCard.SeasonCount);
        Assert.Equal("2 left", showCard.UnwatchedPill);
        Assert.Equal("IMDb 9.0", showCard.ImdbBadge);

        var showCardZh = LibraryGroupingHelper.BuildLibraryCards(items, history, pins, "tv", "", null, null, isChineseOverride: true).Single();
        Assert.Equal("未看 2 集", showCardZh.UnwatchedPill);

        var movieCard = allCards.Single(c => !c.IsShowGroup);
        Assert.True(movieCard.IsPinned);
        Assert.True(movieCard.HasProgressBar);
        Assert.Equal(0.25, movieCard.ProgressFraction, 2);
        Assert.Equal("2:00:00", movieCard.DurationBadge);

        // Season drill-in returns strictly season 1 sorted by episode number.
        var s1Episodes = LibraryGroupingHelper.BuildLibraryCards(items, history, pins, "all", "", showCard.GroupKey, 1, isChineseOverride: false);
        Assert.Equal(2, s1Episodes.Count);
        Assert.True(s1Episodes[0].IsWatched);
        Assert.False(s1Episodes[1].IsWatched);
        Assert.Equal("E01 · Pilot", s1Episodes[0].DisplayTitle);
        Assert.Equal("E02 · Drift", s1Episodes[1].DisplayTitle);

        Assert.Equal([1, 2], LibraryGroupingHelper.GetSeasonsForShow(items, showCard.GroupKey));
    }

    [Fact]
    public void LibraryGroupingHelper_GroupsByStableShowDirAndTitle_SeparatesDistinctShowsWithSameEpisodeTitle()
    {
        var items = new List<LocalMediaItem>
        {
            // Two episodes of ONE show whose DisplayTitle was overwritten with distinct <episodedetails><title>
            new() { FilePath = @"C:\media\SignalHorizon\Season 1\S01E01.mkv", FileName = "S01E01.mkv", DisplayTitle = "Pilot", ShowTitle = "Signal Horizon", ShowDirectory = @"C:\media\SignalHorizon", Kind = "episode", Season = 1, Episode = 1, EpisodeTitle = "Pilot" },
            new() { FilePath = @"C:\media\SignalHorizon\Season 2\S02E01.mkv", FileName = "S02E01.mkv", DisplayTitle = "Drift", ShowTitle = "Signal Horizon", ShowDirectory = @"C:\media\SignalHorizon", Kind = "episode", Season = 2, Episode = 1, EpisodeTitle = "Drift" },
            // Second distinct show ALSO having episode title "Pilot"
            new() { FilePath = @"C:\media\HarborLight\S01E01.mkv", FileName = "S01E01.mkv", DisplayTitle = "Pilot", ShowTitle = "Harbor Light", ShowDirectory = @"C:\media\HarborLight", Kind = "episode", Season = 1, Episode = 1, EpisodeTitle = "Pilot" },
            // Third distinct folder even if parsed ShowTitle collides with "Harbor Light"
            new() { FilePath = @"C:\media\HarborLight2026\S01E01.mkv", FileName = "S01E01.mkv", DisplayTitle = "Harbor Light", ShowTitle = "Harbor Light", ShowDirectory = @"C:\media\HarborLight2026", Kind = "episode", Season = 1, Episode = 1, EpisodeTitle = "Pilot" },
        };

        Assert.Equal(@"C:\media\SignalHorizon".Replace('\\', Path.DirectorySeparatorChar), LibraryGroupingHelper.ResolveShowDirectory(@"C:\media\SignalHorizon\Season 1\S01E01.mkv"));
        Assert.Equal(@"C:\media\SignalHorizon".Replace('\\', Path.DirectorySeparatorChar), LibraryGroupingHelper.ResolveShowDirectory(@"C:\media\SignalHorizon\S01\S01E01.mkv"));
        Assert.Equal(@"C:\media\SignalHorizon".Replace('\\', Path.DirectorySeparatorChar), LibraryGroupingHelper.ResolveShowDirectory(@"C:\media\SignalHorizon\Specials\S00E01.mkv"));

        var emptyHistory = new Dictionary<string, WatchHistoryEntry>(StringComparer.OrdinalIgnoreCase);
        var cards = LibraryGroupingHelper.BuildLibraryCards(items, emptyHistory, null, "tv", "", null, null, isChineseOverride: false);
        Assert.Equal(3, cards.Count);

        var signalCard = cards.Single(c => c.DisplayTitle == "Signal Horizon");
        Assert.Equal(2, signalCard.EpisodeCount);
        Assert.Equal(2, signalCard.SeasonCount);

        // Drilling into HarborLight returns strictly its own 1 episode (never HarborLight2026).
        var harborOne = cards.First(c => c.DisplayTitle == "Harbor Light");
        var drill = LibraryGroupingHelper.BuildLibraryCards(items, emptyHistory, null, "tv", "", harborOne.GroupKey, null, isChineseOverride: false);
        Assert.Single(drill);
        Assert.Equal(harborOne.PrimaryItem!.FilePath, drill[0].FilePath);
    }

    [Fact]
    public void LibraryGroupingHelper_PartiallyWatchedShow_OffersMarkWatchedAndPreservesCompletedEpisodes()
    {
        var ep1 = new LocalMediaItem { FilePath = @"C:\media\Show\S01E01.mkv", FileName = "S01E01.mkv", DisplayTitle = "Show", ShowTitle = "Show", ShowDirectory = @"C:\media\Show", Kind = "episode", Season = 1, Episode = 1 };
        var ep2 = new LocalMediaItem { FilePath = @"C:\media\Show\S01E02.mkv", FileName = "S01E02.mkv", DisplayTitle = "Show", ShowTitle = "Show", ShowDirectory = @"C:\media\Show", Kind = "episode", Season = 1, Episode = 2 };
        var history = LibraryGroupingHelper.BuildLocalHistoryLookup(
        [
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = ep1.FilePath, IsCompleted = true, PositionSeconds = 2400, DurationSeconds = 2400 },
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = ep2.FilePath, IsCompleted = false, PositionSeconds = 600, DurationSeconds = 2400 },
        ]);

        var showCard = LibraryGroupingHelper.BuildLibraryCards([ep1, ep2], history, null, "tv", "", null, null, isChineseOverride: false).Single();

        // With ep1 completed & ep2 partially watched, show is NOT fully watched — must offer Mark Watched, NOT Mark Unwatched!
        Assert.False(LibraryGroupingHelper.ComputeSelectionIsWatched(showCard, history));
        var toMarkWatched = LibraryGroupingHelper.ResolveEpisodesToMark(showCard, markCompleted: true, history);
        Assert.Single(toMarkWatched);
        Assert.Equal(ep2.FilePath, toMarkWatched[0].FilePath);

        // Search matching ONLY completed ep1 must STILL preserve full unfiltered show episodes & partial watched state!
        var searchedShow = LibraryGroupingHelper.BuildLibraryCards([ep1, ep2], history, null, "tv", "S01E01", null, null, isChineseOverride: false).Single();
        Assert.Equal(2, searchedShow.EpisodeCount);
        Assert.Equal(1, searchedShow.UnwatchedCount);
        Assert.False(searchedShow.IsWatched);
        Assert.False(LibraryGroupingHelper.ComputeSelectionIsWatched(searchedShow, history));
        var searchedToMark = LibraryGroupingHelper.ResolveEpisodesToMark(searchedShow, markCompleted: true, history);
        Assert.Single(searchedToMark);
        Assert.Equal(ep2.FilePath, searchedToMark[0].FilePath);

        // Once ALL episodes are completed, ComputeSelectionIsWatched turns true.
        var allDoneHistory = LibraryGroupingHelper.BuildLocalHistoryLookup(
        [
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = ep1.FilePath, IsCompleted = true, PositionSeconds = 2400, DurationSeconds = 2400 },
            new WatchHistoryEntry { SourceKind = "localFile", ResumeTarget = ep2.FilePath, IsCompleted = true, PositionSeconds = 2400, DurationSeconds = 2400 },
        ]);
        var allDoneCard = LibraryGroupingHelper.BuildLibraryCards([ep1, ep2], allDoneHistory, null, "tv", "", null, null, isChineseOverride: false).Single();
        Assert.True(LibraryGroupingHelper.ComputeSelectionIsWatched(allDoneCard, allDoneHistory));
        Assert.Equal(2, LibraryGroupingHelper.ResolveEpisodesToMark(allDoneCard, markCompleted: false, allDoneHistory).Count);

        // Individual episode card toggles strictly that single episode.
        var ep1Card = LibraryGroupingHelper.BuildItemCard(ep1, history, null);
        Assert.True(LibraryGroupingHelper.ComputeSelectionIsWatched(ep1Card, history));
        var ep2Card = LibraryGroupingHelper.BuildItemCard(ep2, history, null);
        Assert.False(LibraryGroupingHelper.ComputeSelectionIsWatched(ep2Card, history));
    }

    [Fact]
    public void SubtitleOverlayHelper_ResolveOverlayLayout_SeparatesPrimaryAndSecondaryAcrossAllFourModes()
    {
        var topBoth = SubtitleOverlayHelper.ResolveOverlayLayout(
            new SubtitleStyleSpec("Segoe UI", 24, 19, "semibold", "#F8FAFC", "translucentPill", "top", 10, SecondaryTopAnchored: true),
            600);
        Assert.True(topBoth.PrimaryAtTop);
        Assert.True(topBoth.UsesUnifiedTopStack);
        Assert.NotEqual(topBoth.PrimarySlot, topBoth.SecondarySlot);
        Assert.Equal("top-stack-primary", topBoth.PrimarySlot);
        Assert.Equal("top-stack-secondary-above", topBoth.SecondarySlot);
        Assert.True(topBoth.DualGapPx >= 4);

        var topStacked = SubtitleOverlayHelper.ResolveOverlayLayout(
            new SubtitleStyleSpec("Segoe UI", 24, 19, "semibold", "#F8FAFC", "translucentPill", "top", 10, SecondaryTopAnchored: false),
            600);
        Assert.True(topStacked.UsesUnifiedTopStack);
        Assert.NotEqual(topStacked.PrimarySlot, topStacked.SecondarySlot);
        Assert.Equal("top-stack-secondary-below", topStacked.SecondarySlot);

        var split = SubtitleOverlayHelper.ResolveOverlayLayout(
            new SubtitleStyleSpec("Segoe UI", 24, 19, "semibold", "#F8FAFC", "translucentPill", "bottom", 8, SecondaryTopAnchored: true),
            600);
        Assert.False(split.PrimaryAtTop);
        Assert.False(split.UsesUnifiedTopStack);
        Assert.NotEqual(split.PrimarySlot, split.SecondarySlot);

        var bottomStacked = SubtitleOverlayHelper.ResolveOverlayLayout(
            new SubtitleStyleSpec("Segoe UI", 24, 19, "semibold", "#F8FAFC", "translucentPill", "bottom", 8, SecondaryTopAnchored: false),
            600);
        Assert.False(bottomStacked.PrimaryAtTop);
        Assert.False(bottomStacked.UsesUnifiedTopStack);
        Assert.NotEqual(bottomStacked.PrimarySlot, bottomStacked.SecondarySlot);
    }

    [Fact]
    public void LibraryGroupingHelper_LocalizedRelativeTime_MatchesEnAndZhHans()
    {
        var now = new DateTimeOffset(2026, 12, 30, 12, 0, 0, TimeSpan.Zero);
        Assert.Equal("Just now", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddSeconds(-20).ToString("O"), now, isChineseOverride: false));
        Assert.Equal("刚刚", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddSeconds(-20).ToString("O"), now, isChineseOverride: true));
        Assert.Equal("5m ago", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddMinutes(-5).ToString("O"), now, isChineseOverride: false));
        Assert.Equal("5 分钟前", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddMinutes(-5).ToString("O"), now, isChineseOverride: true));
        Assert.Equal("2h ago", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddHours(-2).ToString("O"), now, isChineseOverride: false));
        Assert.Equal("2 小时前", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddHours(-2).ToString("O"), now, isChineseOverride: true));
        Assert.Equal("3d ago", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddDays(-3).ToString("O"), now, isChineseOverride: false));
        Assert.Equal("3 天前", LibraryGroupingHelper.FormatLocalizedRelativeTime(now.AddDays(-3).ToString("O"), now, isChineseOverride: true));
    }

    [Fact]
    public void ResourcesResw_ContainsExactCasedOpmlAndCraftKeys_InBothLocales()
    {
        string appRoot = LocateWindowsAppRoot();
        string[] requiredKeys =
        [
            "podcasts_importOPML",
            "podcasts_exportOPML",
            "inspector_ratingDouban",
            "nav_pinned",
            "history_minutesAgo",
            "history_hoursAgo",
            "history_resumeOnFormat",
            "library_unwatchedCountFormat",
            "sleepTimer_endOfItem",
            "abLoop_setA",
        ];

        foreach (string lang in new[] { "en-US", "zh-Hans" })
        {
            string reswPath = Path.Combine(appRoot, "Generated", "Strings", lang, "Resources.resw");
            Assert.True(File.Exists(reswPath), $"Missing {reswPath}");
            var doc = XDocument.Load(reswPath);
            var keys = doc.Descendants("data")
                .Select(d => d.Attribute("name")?.Value)
                .Where(k => !string.IsNullOrEmpty(k))
                .ToHashSet(StringComparer.Ordinal);
            foreach (string key in requiredKeys)
            {
                Assert.Contains(key, keys);
            }
        }
    }

    [Fact]
    public void WatchHistoryService_SetLocalMediaCompleted_PersistsWatchedAndUnwatched()
    {
        using var kernel = new CoreKernelService();
        if (!kernel.IsAvailable)
        {
            return;
        }
        var prefs = new AppPreferencesStore(Path.Combine(_tempDir, "watched-prefs"));
        prefs.Load();
        var svc = new WatchHistoryService(kernel, prefs);
        svc.Load();

        string file = Path.Combine(_tempDir, "episode1.mkv");
        File.WriteAllBytes(file, [1, 2, 3]);
        Assert.True(svc.SetLocalMediaCompleted(file, true, "Signal Horizon", null, 2400));

        var reloaded = new WatchHistoryService(kernel, prefs);
        reloaded.Load();
        Assert.Single(reloaded.Document.Entries);
        Assert.True(reloaded.Document.Entries[0].IsCompleted);

        Assert.True(svc.SetLocalMediaCompleted(file, false));
        reloaded.Load();
        Assert.False(reloaded.Document.Entries[0].IsCompleted);
        Assert.Equal(0, reloaded.Document.Entries[0].PositionSeconds);
    }

    public void Dispose()
    {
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
