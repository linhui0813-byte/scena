using System.Text.Json;
using Scena.Windows.Models;
using Scena.Windows.Services;
using Xunit;

namespace Scena.Windows.Tests;

public sealed class Stage1BTests : IDisposable
{
    private readonly CoreKernelService _kernel = new();
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"scena-stage1b-tests-{Guid.NewGuid():N}");

    public Stage1BTests()
    {
        Directory.CreateDirectory(_tempDir);
    }

    private void RequireKernel()
    {
        Assert.True(_kernel.IsAvailable, _kernel.UnavailableReason ?? "Native Rust core DLL must be available.");
    }

    [Fact]
    public void LocalizedStrings_FormatUsesDotNetPlaceholdersWithoutPercentLeaks()
    {
        string result = LocalizedStrings.Format("webChannel_openedInFormat", "Opened in {0}", "YouTube");
        Assert.Contains("YouTube", result);
        Assert.DoesNotContain("%@", result);
        Assert.DoesNotContain("{0}", result);
    }

    [Fact]
    public void ChannelsStateService_RoundTripsMasterSecretPinOrderHostsAndCustomChannels()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "channels-state");
        var prefs = new AppPreferencesStore(supportDir);
        prefs.Load();
        var svc = new ChannelsStateService(_kernel, prefs);
        Assert.True(svc.Load());
        Assert.True(svc.MasterEnabled);

        Assert.True(svc.SetMasterEnabled(false));
        Assert.False(svc.MasterEnabled);
        Assert.False(svc.IsChannelEnabled("com.scenaplayer.plugin.youtube"));
        Assert.True(svc.SetMasterEnabled(true));

        Assert.True(svc.SetChannelSecret("com.scenaplayer.plugin.imdb", true));
        Assert.True(svc.IsChannelSecret("com.scenaplayer.plugin.imdb"));
        Assert.False(svc.IsChannelVisible("com.scenaplayer.plugin.imdb", isSecretRevealed: false));
        Assert.True(svc.IsChannelVisible("com.scenaplayer.plugin.imdb", isSecretRevealed: true));

        Assert.True(svc.SetChannelPinned("com.scenaplayer.plugin.youtube", true));
        Assert.True(svc.IsChannelPinned("com.scenaplayer.plugin.youtube"));

        Assert.True(svc.AddExtraAllowedHost("com.scenaplayer.plugin.youtube", "studio.youtube.com"));
        Assert.Contains("studio.youtube.com", svc.GetExtraAllowedHosts("com.scenaplayer.plugin.youtube"));
        Assert.True(svc.RemoveExtraAllowedHost("com.scenaplayer.plugin.youtube", "studio.youtube.com"));
        Assert.DoesNotContain("studio.youtube.com", svc.GetExtraAllowedHosts("com.scenaplayer.plugin.youtube"));

        string customJson = """
            {
              "id": "com.scenaplayer.plugin.stage1b-custom",
              "name": "Stage1B Custom",
              "homeURL": "https://stage1b.example.org/",
              "allowedHosts": ["stage1b.example.org"],
              "authHosts": [],
              "historyPatterns": ["/watch/"],
              "category": "international"
            }
            """;
        var imported = svc.ImportCustomChannelJson(customJson, [], [], out string? importErr);
        Assert.Null(importErr);
        Assert.NotNull(imported);
        Assert.Contains(svc.State.CustomChannels, c => c.Id == "com.scenaplayer.plugin.stage1b-custom");

        Assert.True(svc.MoveChannel("com.scenaplayer.plugin.stage1b-custom", -1,
            ["com.scenaplayer.plugin.netflix", "com.scenaplayer.plugin.stage1b-custom"]));
        Assert.Equal("com.scenaplayer.plugin.stage1b-custom", svc.State.ChannelOrder[0]);

        var reloaded = new ChannelsStateService(_kernel, prefs);
        Assert.True(reloaded.Load());
        Assert.True(reloaded.IsChannelSecret("com.scenaplayer.plugin.imdb"));
        Assert.True(reloaded.IsChannelPinned("com.scenaplayer.plugin.youtube"));
        Assert.True(reloaded.RemoveCustomChannel("com.scenaplayer.plugin.stage1b-custom"));
        Assert.DoesNotContain(reloaded.State.CustomChannels, c => c.Id == "com.scenaplayer.plugin.stage1b-custom");
    }

    [Fact]
    public void RatingsCache_OpsRoundTrip_ClearExpired_AndPreservePins()
    {
        RequireKernel();
        string dbPath = Path.Combine(_tempDir, "ratings_cache.sqlite");
        var open = _kernel.OpenRatingsCache(dbPath);
        Assert.NotNull(open.HandleId);
        string h = open.HandleId!;
        try
        {
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            Assert.True(_kernel.PutIdMap(h, new RatingsCacheIdMapRecord
            {
                NormKey = "movie:arrival:2016",
                ImdbId = "tt2543164",
                TmdbId = 329865,
                Source = "tmdb",
                Confidence = 0.99,
                FetchedAtEpoch = now - 100,
                ExpiresAtEpoch = now + 3600,
            }));
            Assert.True(_kernel.PutIdMap(h, new RatingsCacheIdMapRecord
            {
                NormKey = "movie:expired:2000",
                ImdbId = "tt0000001",
                Source = "tmdb",
                Confidence = 0.5,
                FetchedAtEpoch = now - 200,
                ExpiresAtEpoch = now - 10,
            }));
            Assert.True(_kernel.PutTmdbCache(h, "k1", "{\"ok\":true}", now, now + 3600));
            Assert.Equal("{\"ok\":true}", _kernel.GetTmdbCache(h, "k1", now));
            Assert.True(_kernel.PutDoubanCache(h, new RatingsCacheDoubanRecord
            {
                NormKey = "movie:arrival:2016",
                DoubanId = "21324900",
                Title = "Arrival",
                Rating = 7.7,
                Votes = 500000,
                Source = "manual",
                Status = "ok",
                FetchedAtEpoch = now,
                ExpiresAtEpoch = now + 3600,
            }));
            Assert.NotNull(_kernel.GetDoubanCache(h, "movie:arrival:2016", now));
            Assert.True(_kernel.PutPin(h, new UserPinRecord
            {
                SubjectKey = "file:arrival.mkv",
                ImdbId = "tt2543164",
                LockedAtEpoch = now,
            }));

            var expired = _kernel.ClearExpiredRatingsCache(h, now);
            Assert.Equal(1, expired.Deleted.IdMap);
            Assert.NotNull(_kernel.GetIdMap(h, "movie:arrival:2016", now));
            Assert.Null(_kernel.GetIdMap(h, "movie:expired:2000", now));

            Assert.True(_kernel.ClearRatingsCachesPreservingPins(h));
            Assert.Null(_kernel.GetIdMap(h, "movie:arrival:2016", now));
            Assert.NotNull(_kernel.GetPin(h, "file:arrival.mkv"));
        }
        finally
        {
            _kernel.CloseRatingsCache(h);
        }
    }

    [Fact]
    public void AudioDspPresets_BuildsLavfiFilterAndVoiceClarity()
    {
        Assert.Equal(string.Empty, AudioDspPresets.BuildFilterString("cinema", enabled: false));
        Assert.Equal(string.Empty, AudioDspPresets.BuildFilterString("flat", enabled: true));
        string cinema = AudioDspPresets.BuildFilterString("cinema", enabled: true);
        Assert.Contains("lavfi=[equalizer=", cinema);
        Assert.Contains("acompressor=", AudioDspPresets.BuildVoiceClarityFilter(enabled: true));
        Assert.Equal(string.Empty, AudioDspPresets.BuildVoiceClarityFilter(enabled: false));
    }

    [Fact]
    public void VideoWallService_StageRailBookmarksCollectionsAndHeatmap()
    {
        string supportDir = Path.Combine(_tempDir, "wall-stage1b");
        var prefs = new AppPreferencesStore(supportDir);
        var wall = new VideoWallService(prefs);
        Assert.True(wall.Load());
        Assert.True(wall.SetLayout("stageRail"));
        Assert.Equal("stageRail", wall.Document.Layout);

        string clip = Path.Combine(_tempDir, "clip.mp4");
        File.WriteAllBytes(clip, [0, 1]);
        File.WriteAllText(Path.Combine(_tempDir, "clip.info.json"), """
            { "heatmap": [ { "start_time": 0, "end_time": 10, "value": 0.25 }, { "start_time": 10, "end_time": 20, "value": 0.92 } ] }
            """);
        Assert.Equal(0.25, VideoWallService.SampleHeatAtPosition(clip, 5.0), precision: 2);
        Assert.Equal(0.92, VideoWallService.SampleHeatAtPosition(clip, 15.0), precision: 2);

        var bm = wall.AddBookmark("Peak", clip, 15.0, "Favorites");
        Assert.NotNull(bm);
        var col = wall.SaveCollection("Favorites", ["tile-1", "tile-2"]);
        Assert.NotNull(col);
        Assert.Single(wall.Document.Bookmarks);
        Assert.Single(wall.Document.Collections);
        Assert.True(wall.RemoveBookmark(bm!.Id));
        Assert.Empty(wall.Document.Bookmarks);
    }

    [Fact]
    public async Task ExternalStdioPluginService_RejectsNonHttpsUrls()
    {
        var (ok, doc, err) = await ExternalStdioPluginService.FetchMetadataJsonAsync("http://insecure.example.org/video");
        Assert.False(ok);
        Assert.Null(doc);
        Assert.False(string.IsNullOrWhiteSpace(err));
    }

    [Fact]
    public void CliRunner_VersionDoctorPluginAndChannelJson()
    {
        RequireKernel();
        string supportDir = Path.Combine(_tempDir, "cli-json");

        var outVer = new StringWriter();
        Assert.Equal(0, CliRunner.Execute(["--version", "--json"], outVer, new StringWriter(), supportDir));
        using (var doc = JsonDocument.Parse(outVer.ToString()))
        {
            Assert.Equal("windows", doc.RootElement.GetProperty("platform").GetString());
        }

        var outDoc = new StringWriter();
        Assert.Equal(0, CliRunner.Execute(["--doctor", "--json"], outDoc, new StringWriter(), supportDir));
        using (var doc = JsonDocument.Parse(outDoc.ToString()))
        {
            Assert.True(doc.RootElement.GetProperty("kernelAvailable").GetBoolean());
            Assert.Equal(31, doc.RootElement.GetProperty("channelsCount").GetInt32());
        }

        var outPlug = new StringWriter();
        Assert.Equal(0, CliRunner.Execute(["plugin", "disable", "com.scenaplayer.plugin.podcasts", "--json"], outPlug, new StringWriter(), supportDir));
        var outPlugList = new StringWriter();
        Assert.Equal(0, CliRunner.Execute(["plugin", "list", "--json"], outPlugList, new StringWriter(), supportDir));
        using (var doc = JsonDocument.Parse(outPlugList.ToString()))
        {
            var pods = doc.RootElement.GetProperty("plugins").EnumerateArray()
                .Single(p => p.GetProperty("id").GetString() == "com.scenaplayer.plugin.podcasts");
            Assert.False(pods.GetProperty("enabled").GetBoolean());
        }

        var outCh = new StringWriter();
        Assert.Equal(0, CliRunner.Execute(["channel", "list", "--json"], outCh, new StringWriter(), supportDir));
        using (var doc = JsonDocument.Parse(outCh.ToString()))
        {
            Assert.True(doc.RootElement.GetProperty("masterEnabled").GetBoolean());
            Assert.Equal(31, doc.RootElement.GetProperty("channels").GetArrayLength());
        }
    }

    public void Dispose()
    {
        _kernel.Dispose();
        try { Directory.Delete(_tempDir, recursive: true); } catch { }
    }
}
