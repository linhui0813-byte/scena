import Foundation
import LibraryPlugin
import PodcastsPlugin
import RatingsCore
@testable import ScenaApp
import ScenaEngine
import ScenaPluginSDK
import Testing
@testable import TubeWallCore
@testable import TubeWallPlugin

@Suite("Track A Parity Batch Tests (P10, P15, P18/P29, P19, P23, P24)")
struct ParityBatchTests {
    @Test("P10: AudioDSPSettings supports symmetric -5000...+5000 ms audio delay with default 0")
    func audioDelaySymmetricRange() {
        let defaults = AudioDSPSettings()
        #expect(defaults.delayMs == 0)
        #expect(AudioDSPSettings.minDelayMs == -5000)
        #expect(AudioDSPSettings.maxDelayMs == 5000)
        #expect(AudioDSPSettings.clampDelayMs(-6500) == -5000)
        #expect(AudioDSPSettings.clampDelayMs(-250) == -250)
        #expect(AudioDSPSettings.clampDelayMs(0) == 0)
        #expect(AudioDSPSettings.clampDelayMs(250) == 250)
        #expect(AudioDSPSettings.clampDelayMs(6500) == 5000)

        let negative = AudioDSPSettings(volume: 1.0, delayMs: -350)
        #expect(negative.delayMs == -350)
        #expect(!negative.isBypassed)

        let zero = AudioDSPSettings(volume: 1.0, delayMs: 0)
        #expect(zero.isBypassed)
    }

    @Test("P15: WallStageController heatmap peak helpers handle empty state and extract peaks")
    @MainActor
    func wallHeatmapPeaks() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-wall-peaks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let controller = WallStageController(
            favoritesRootDirectory: tmp.appendingPathComponent("favs"),
            tasteProfileURL: tmp.appendingPathComponent("taste.json"),
            feedSupportDirectory: tmp.appendingPathComponent("feeds"),
            allowLaunchctl: false
        )
        controller.seekHeroToFirstPeak()
        #expect(controller.statusMessage != nil)
        controller.seekHeroToRandomHeatPoint()
        #expect(controller.statusMessage != nil)

        let tileURL = tmp.appendingPathComponent("sample.mp4")
        FileManager.default.createFile(atPath: tileURL.path, contents: Data())
        let tile = WallTileController(id: "t1", url: tileURL)
        defer { tile.teardown() }
        tile.duration = 100
        #expect(WallStageController.heatmapPeakTimes(for: tile).isEmpty)

        // Curve with local maxima above 0.70 (points at 0, 25, 50, 75, 100s)
        tile.activityOverlay = ExternalTimelineOverlay(
            kind: "heatmap",
            points: [0.1, 0.85, 0.2, 0.92, 0.1],
            markers: []
        )
        let curvePeaks = WallStageController.heatmapPeakTimes(for: tile)
        #expect(curvePeaks == [25.0, 75.0])

        // Explicit markers take precedence over curve sampling
        tile.activityOverlay = ExternalTimelineOverlay(
            kind: "heatmap",
            points: [0.1, 0.85, 0.2, 0.92, 0.1],
            markers: [
                ExternalOverlayMarker(time: 60.0, normalizedX: 0.6, intensity: 0.9, label: "Peak B"),
                ExternalOverlayMarker(time: 12.5, normalizedX: 0.125, intensity: 0.85, label: "Peak A"),
                ExternalOverlayMarker(time: 150.0, normalizedX: 1.0, intensity: 0.8, label: "Out of range")
            ]
        )
        let markerPeaks = WallStageController.heatmapPeakTimes(for: tile)
        #expect(markerPeaks == [12.5, 60.0])
    }

    @Test("P18/P29: ScenaCoreBridge loads shared Rust core and serves all 6 parser ops")
    func coreBridgeAllSixParserOps() throws {
        let bridge = try #require(ScenaCoreBridge.shared)

        let xy = try bridge.dispatch(
            op: "podcast.parse_xiaoyuzhou_html",
            payload: ["html": #"<meta property="og:title" content="Test"/><meta property="og:audio" content="https://media.xyzcdn.net/a.m4a"/>"#]
        )
        #expect(xy["audioUrl"] as? String == "https://media.xyzcdn.net/a.m4a")
        #expect(xy["title"] as? String == "Test")

        let sub = try bridge.dispatch(
            op: "subtitle.parse",
            payload: ["text": "1\n00:00:01,000 --> 00:00:02,000\nHello", "format": "srt"]
        )
        #expect((sub["cues"] as? [[String: Any]])?.count == 1)

        let fn = try bridge.dispatch(
            op: "media.parse_filename",
            payload: ["path": "/Movies/Inception.2010.1080p.mkv", "currentYear": 2026]
        )
        #expect(fn["title"] as? String == "Inception")
        #expect((fn["year"] as? NSNumber)?.intValue == 2010)

        let nfo = try bridge.dispatch(
            op: "media.parse_nfo",
            payload: ["xml": "<movie><title>Heat</title><year>1995</year></movie>"]
        )
        #expect(nfo["title"] as? String == "Heat")

        let feedXML = """
        <rss version="2.0"><channel><title>Pod</title><item><guid>g1</guid><title>Ep1</title><enclosure url="https://example.com/1.mp3" type="audio/mpeg"/></item></channel></rss>
        """
        let feed = try bridge.dispatch(
            op: "podcast.parse_feed",
            payload: ["xml": feedXML, "feedURL": "https://example.com/feed.xml", "allowLocalFileURLs": false]
        )
        #expect((feed["episodes"] as? [[String: Any]])?.count == 1)

        let opml = try bridge.dispatch(
            op: "podcast.parse_opml",
            payload: ["xml": #"<opml><body><outline title="Pod" xmlUrl="https://example.com/feed.xml"/></body></opml>"#]
        )
        #expect((opml["subscriptions"] as? [[String: Any]])?.count == 1)
    }

    @Test("P19: playPodcastEpisode enqueues clicked + subsequent unplayed episodes and Auto-Next advances cleanly")
    @MainActor
    func podcastEpisodeQueueAndAutoNext() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-pod-queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-pod-queue-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        let f1 = tmp.appendingPathComponent("ep1.mp3")
        let f2 = tmp.appendingPathComponent("ep2.mp3")
        let f3 = tmp.appendingPathComponent("ep3.mp3")
        let f4 = tmp.appendingPathComponent("ep4.mp3")
        for f in [f1, f2, f3, f4] {
            try Data().write(to: f)
        }

        let showID = PodcastShow.makeID(feedURL: "https://example.com/queue.xml")
        let ep1 = PodcastEpisode(showID: showID, guid: "1", title: "Episode 1", duration: 600, audioURL: "https://example.com/1.mp3", localFilePath: f1.path, downloadState: .downloaded, isPlayed: false)
        let ep2 = PodcastEpisode(showID: showID, guid: "2", title: "Episode 2 (Played)", duration: 600, audioURL: "https://example.com/2.mp3", localFilePath: f2.path, downloadState: .downloaded, isPlayed: true)
        let ep3 = PodcastEpisode(showID: showID, guid: "3", title: "Episode 3", duration: 900, audioURL: "https://example.com/3.mp3", localFilePath: f3.path, downloadState: .downloaded, isPlayed: false)
        let ep4 = PodcastEpisode(showID: showID, guid: "4", title: "Episode 4", duration: 1200, audioURL: "https://example.com/4.mp3", localFilePath: f4.path, downloadState: .downloaded, isPlayed: false)
        let show = PodcastShow(
            id: showID,
            feedURL: "https://example.com/queue.xml",
            title: "Queue Show",
            episodes: [ep1, ep2, ep3, ep4]
        )
        _ = try model.podcastsPlugin.store.addAndRefreshParsedShow(show)

        model.playPodcastEpisode(ep1, show: show)
        #expect(model.session.queue.items.map(\.id) == [ep1.id, ep3.id, ep4.id])
        #expect(model.session.queue.currentItem?.id == ep1.id)
        #expect(model.session.queue.hasNext == true)

        model.playNextInQueue()
        #expect(model.session.queue.currentItem?.id == ep3.id)
        #expect(model.session.queue.items.map(\.id) == [ep1.id, ep3.id, ep4.id])
        #expect(model.session.title == "Episode 3")
        #expect(model.session.queue.hasNext == true)
    }
}
