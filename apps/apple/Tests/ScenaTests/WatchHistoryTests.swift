import Foundation
import LibraryPlugin
@testable import ScenaApp
import ScenaEngine
import ScenaPluginSDK
import Testing
import TubeWallCore
import TubeWallPlugin
@testable import WebChannelCore

@Suite("WatchHistoryStore, Hidden Folders, WebChannel Parsers & Official Namespace Tests")
struct WatchHistoryTests {
    @Test("WatchHistoryStore persists, dedupes, orders descending, increments playCount, caps entries, removes, and clears")
    @MainActor
    func storeCRUDAndCap() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-wh-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WatchHistoryStore(appSupportDir: tmp, maxEntries: 3)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let f1 = tmp.appendingPathComponent("videos/one.mp4").path
        let f2 = tmp.appendingPathComponent("videos/two.mp4").path
        let f3 = tmp.appendingPathComponent("videos/three.mp4").path
        let f4 = tmp.appendingPathComponent("videos/four.mp4").path
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("videos"), withIntermediateDirectories: true)
        for p in [f1, f2, f3, f4] {
            try Data("m".utf8).write(to: URL(fileURLWithPath: p))
        }

        let e1 = try #require(store.record(
            id: WatchHistoryStore.localEntryID(for: f1),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "One",
            subtitle: "videos",
            resumeTarget: f1,
            positionSeconds: 10,
            durationSeconds: 100,
            watchedAt: base.addingTimeInterval(10),
            incrementPlayCount: true
        ))
        _ = store.saveThumbnailPNG(Data([0x89, 0x50, 0x4E, 0x47]), forEntryID: e1.id, localPath: f1)
        let e1Loaded = try #require(store.entry(id: e1.id))
        let e1Thumb = try #require(store.cachedThumbnailURL(for: e1Loaded))
        #expect(FileManager.default.fileExists(atPath: e1Thumb.path))

        // Update same entry -> dedupes, bumps playCount, preserves cached thumb
        let e1Again = try #require(store.record(
            id: WatchHistoryStore.localEntryID(for: f1),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "One Updated",
            resumeTarget: f1,
            positionSeconds: 96,
            durationSeconds: 100,
            watchedAt: base.addingTimeInterval(20),
            incrementPlayCount: true
        ))
        #expect(e1Again.playCount == 2)
        #expect(e1Again.isCompleted == true)
        #expect(store.entry(id: e1.id)?.localThumbnailFilename != nil)

        _ = store.record(
            id: WatchHistoryStore.localEntryID(for: f2),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Two",
            resumeTarget: f2,
            watchedAt: base.addingTimeInterval(30)
        )
        _ = store.record(
            id: WatchHistoryStore.localEntryID(for: f3),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Three",
            resumeTarget: f3,
            watchedAt: base.addingTimeInterval(40)
        )
        // Adding 4th entry evicts oldest (One) and deletes One's thumbnail from disk
        _ = store.record(
            id: WatchHistoryStore.localEntryID(for: f4),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Four",
            resumeTarget: f4,
            watchedAt: base.addingTimeInterval(50)
        )
        #expect(store.entries.map(\.title) == ["Four", "Three", "Two"])
        #expect(!FileManager.default.fileExists(atPath: e1Thumb.path))

        // Reload persists order and entries
        let reloaded = WatchHistoryStore(appSupportDir: tmp, maxEntries: 3)
        #expect(reloaded.entries.map(\.title) == ["Four", "Three", "Two"])

        // Remove single entry + its thumbnail
        let f2ID = WatchHistoryStore.localEntryID(for: f2)
        _ = reloaded.saveThumbnailPNG(Data([0x89, 0x50, 0x4E, 0x47]), forEntryID: f2ID, localPath: f2)
        let f2Loaded = try #require(reloaded.entry(id: f2ID))
        let f2Thumb = try #require(reloaded.cachedThumbnailURL(for: f2Loaded))
        reloaded.removeEntry(id: f2ID)
        #expect(reloaded.entry(id: f2ID) == nil)
        #expect(!FileManager.default.fileExists(atPath: f2Thumb.path))

        // Clear all wipes entries + thumbs directory while preserving paused & hiddenFolders
        reloaded.addHiddenFolder(tmp.appendingPathComponent("secret").path)
        reloaded.setHistoryPaused(true)
        let f3ID = WatchHistoryStore.localEntryID(for: f3)
        reloaded.clearAllHistory()
        #expect(reloaded.entries.isEmpty)
        #expect(reloaded.isHistoryPaused == true)
        #expect(reloaded.hiddenFolderPaths.count == 1)
        #expect(reloaded.entry(id: f3ID) == nil)
        let leftoverThumbs = (try? FileManager.default.contentsOfDirectory(atPath: reloaded.thumbsDirectoryURL.path)) ?? []
        #expect(leftoverThumbs.isEmpty)
    }

    @Test("Hidden Folders enforce zero-trace: symlinks, nested subfolders, sibling prefix isolation, paused no-op, and retroactive purge")
    @MainActor
    func hiddenFoldersZeroTraceInvariant() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-hide-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let privateDir = tmp.appendingPathComponent("Private", isDirectory: true)
        let nestedDir = privateDir.appendingPathComponent("sub/deep", isDirectory: true)
        let siblingDir = tmp.appendingPathComponent("Private2", isDirectory: true)
        let linkDir = tmp.appendingPathComponent("PrivateAlias", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linkDir, withDestinationURL: privateDir)

        let directVideo = privateDir.appendingPathComponent("a.mp4")
        let nestedVideo = nestedDir.appendingPathComponent("b.mp4")
        let siblingVideo = siblingDir.appendingPathComponent("c.mp4")
        let symlinkVideo = linkDir.appendingPathComponent("a.mp4")
        for url in [directVideo, nestedVideo, siblingVideo] {
            try Data("video".utf8).write(to: url)
        }

        let store = WatchHistoryStore(appSupportDir: tmp.appendingPathComponent("Support"))
        // Seed entries BEFORE hiding folder
        let directEntry = try #require(store.record(
            id: WatchHistoryStore.localEntryID(for: directVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Direct",
            resumeTarget: directVideo.path
        ))
        let nestedEntry = try #require(store.record(
            id: WatchHistoryStore.localEntryID(for: nestedVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Nested",
            resumeTarget: nestedVideo.path
        ))
        let siblingEntry = try #require(store.record(
            id: WatchHistoryStore.localEntryID(for: siblingVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Sibling",
            resumeTarget: siblingVideo.path
        ))
        _ = store.saveThumbnailPNG(Data([1, 2, 3]), forEntryID: directEntry.id, localPath: directVideo.path)
        _ = store.saveThumbnailPNG(Data([4, 5, 6]), forEntryID: nestedEntry.id, localPath: nestedVideo.path)
        _ = store.saveThumbnailPNG(Data([7, 8, 9]), forEntryID: siblingEntry.id, localPath: siblingVideo.path)

        let directLoaded = try #require(store.entry(id: directEntry.id))
        let directThumb = try #require(store.cachedThumbnailURL(for: directLoaded))
        let nestedLoaded = try #require(store.entry(id: nestedEntry.id))
        let nestedThumb = try #require(store.cachedThumbnailURL(for: nestedLoaded))
        let siblingLoaded = try #require(store.entry(id: siblingEntry.id))
        let siblingThumb = try #require(store.cachedThumbnailURL(for: siblingLoaded))

        // Hide via symlink path -> canonicalizes to real Private dir and retroactively purges direct + nested + thumbs!
        store.addHiddenFolder(linkDir.path)
        #expect(store.entry(id: directEntry.id) == nil)
        #expect(store.entry(id: nestedEntry.id) == nil)
        #expect(!fm.fileExists(atPath: directThumb.path))
        #expect(!fm.fileExists(atPath: nestedThumb.path))
        // Sibling /Private2 MUST remain untouched!
        #expect(store.entry(id: siblingEntry.id) != nil)
        #expect(fm.fileExists(atPath: siblingThumb.path))

        // Recording via real path or symlink path is a strict no-op (zero entry, zero thumb)
        #expect(store.isPathHidden(directVideo.path) == true)
        #expect(store.isPathHidden(nestedVideo.path) == true)
        #expect(store.isPathHidden(symlinkVideo.path) == true)
        #expect(store.isPathHidden(siblingVideo.path) == false)
        #expect(store.record(
            id: WatchHistoryStore.localEntryID(for: symlinkVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Blocked Symlink",
            resumeTarget: symlinkVideo.path
        ) == nil)
        #expect(store.saveThumbnailPNG(Data([9, 9]), forEntryID: WatchHistoryStore.localEntryID(for: directVideo.path), localPath: directVideo.path) == nil)
        #expect(!fm.fileExists(atPath: directThumb.path))

        // Paused mode is a strict no-op even for non-hidden paths
        store.setHistoryPaused(true)
        let extraVideo = siblingDir.appendingPathComponent("d.mp4")
        try Data("v".utf8).write(to: extraVideo)
        #expect(store.record(
            id: WatchHistoryStore.localEntryID(for: extraVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Paused Video",
            resumeTarget: extraVideo.path
        ) == nil)
        #expect(store.saveThumbnailPNG(Data([8, 8]), forEntryID: WatchHistoryStore.localEntryID(for: extraVideo.path), localPath: extraVideo.path) == nil)
        #expect(store.entries.count == 1)
    }

    @Test("Netflix, Prime Video, and 3rd-party historyPatterns parsing, title cleaning, and fail-closed validation")
    func webChannelHistoryParsers() throws {
        // Netflix watch URL canonicalizes & strips tracking params + title noise
        let netflixURL = URL(string: "https://www.netflix.com/watch/81234567?trackId=255824129&tctx=foo")!
        let nf = try #require(WebChannelWatchURLParser.parse(
            url: netflixURL,
            pageTitle: "Watch Arrival - Netflix",
            ogImageURL: "https://occ-0-1.nflxso.net/poster.jpg",
            descriptor: WebChannelCatalog.netflix
        ))
        #expect(nf.contentID == "81234567")
        #expect(nf.canonicalURL.absoluteString == "https://www.netflix.com/watch/81234567")
        #expect(nf.title == "Arrival")
        #expect(nf.artworkURL == "https://occ-0-1.nflxso.net/poster.jpg")

        // Netflix browse page ignored
        #expect(WebChannelWatchURLParser.parse(
            url: URL(string: "https://www.netflix.com/browse")!,
            pageTitle: "Home - Netflix",
            ogImageURL: nil,
            descriptor: WebChannelCatalog.netflix
        ) == nil)

        // Prime Video /gp/video/detail/ & /detail/ canonicalize + reject non-https og:image
        let primeURL = URL(string: "https://www.amazon.com/gp/video/detail/0ABC12345/ref=atv_dp?tag=x")!
        let pv = try #require(WebChannelWatchURLParser.parse(
            url: primeURL,
            pageTitle: "Watch Dune: Part Two | Prime Video",
            ogImageURL: "javascript:alert(1)",
            descriptor: WebChannelCatalog.primeVideo
        ))
        #expect(pv.contentID == "0ABC12345")
        #expect(pv.canonicalURL.absoluteString == "https://www.amazon.com/gp/video/detail/0ABC12345")
        #expect(pv.title == "Dune: Part Two")
        #expect(pv.artworkURL == nil)

        // 3rd-party .webChannel plugin with declarative historyPatterns (prefix + regex)
        let customJSON = """
        {
          "id": "com.example.plugin.crunchy",
          "name": "Crunchyroll",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://www.crunchyroll.com/",
            "allowedHosts": ["crunchyroll.com"],
            "historyPatterns": ["/watch/", "^/series/[a-z0-9]+"]
          }
        }
        """
        let manifest = try PluginManager.decodeExternalManifest(data: Data(customJSON.utf8))
        let customDesc = try #require(manifest.webChannel)
        let customItem = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://www.crunchyroll.com/watch/G9999/ep1?utm_source=home")!,
            pageTitle: "Episode 1 - Crunchyroll",
            ogImageURL: "https://img.crunchyroll.com/ep1.jpg",
            descriptor: customDesc
        ))
        #expect(customItem.title == "Episode 1")
        #expect(customItem.canonicalURL.absoluteString == "https://www.crunchyroll.com/watch/G9999/ep1")

        // Invalid regex in historyPatterns fails closed
        let badPatternJSON = """
        {
          "id": "com.example.plugin.badpat",
          "name": "Bad Pattern",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.com/",
            "allowedHosts": ["example.com"],
            "historyPatterns": ["[unclosed"]
          }
        }
        """
        #expect(throws: WebChannelValidationError.self) {
            try PluginManager.decodeExternalManifest(data: Data(badPatternJSON.utf8))
        }
    }

    @Test("TubeWallWatchTracker ignores passive tiles and logs hero only after >= 10s playing")
    func tubeWallTenSecondPromotionFilter() {
        var tracker = TubeWallWatchTracker(minimumWatchSeconds: 10.0, sampleIntervalSeconds: 5.0)
        // Passive/inactive stage never fires
        let r1 = tracker.tick(heroID: nil, isStageActive: true, isHeroPlaying: true, deltaSeconds: 20)
        let r2 = tracker.tick(heroID: "tile-a", isStageActive: false, isHeroPlaying: true, deltaSeconds: 20)
        let r3 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: false, deltaSeconds: 20)
        #expect(!r1)
        #expect(!r2)
        #expect(!r3)

        // Playing hero < 10s never fires
        let r4 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: true, deltaSeconds: 5)
        let r5 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: true, deltaSeconds: 4.5)
        #expect(!r4)
        #expect(!r5)
        // Crosses 10s -> fires
        let r6 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: true, deltaSeconds: 0.5)
        #expect(r6)
        // Throttled for next 5s
        let r7 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: true, deltaSeconds: 3)
        let r8 = tracker.tick(heroID: "tile-a", isStageActive: true, isHeroPlaying: true, deltaSeconds: 2)
        #expect(!r7)
        #expect(r8)

        // Switching hero resets accumulator
        let r9 = tracker.tick(heroID: "tile-b", isStageActive: true, isHeroPlaying: true, deltaSeconds: 8)
        let r10 = tracker.tick(heroID: "tile-b", isStageActive: true, isHeroPlaying: true, deltaSeconds: 2)
        #expect(!r9)
        #expect(r10)
    }

    @Test("Official com.scenaplayer.plugin.* namespace and legacy com.scena.plugin.* migration")
    @MainActor
    func namespaceAndLegacyMigration() throws {
        #expect(LibraryPlugin.pluginID == "com.scenaplayer.plugin.library")
        #expect(TubeWallPlugin.pluginID == "com.scenaplayer.plugin.tubewall")
        #expect(WebChannelCatalog.netflixID == "com.scenaplayer.plugin.netflix")
        #expect(WebChannelCatalog.primeVideoID == "com.scenaplayer.plugin.primevideo")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-mig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let settingsDir = tmp.appendingPathComponent("plugin-settings", isDirectory: true)
        try FileManager.default.createDirectory(at: settingsDir, withIntermediateDirectories: true)

        let legacyState = """
        {
          "enabledIds": [
            "com.scena.plugin.library",
            "com.scena.plugin.netflix",
            "com.scena.plugin.primevideo",
            "com.scena.plugin.tubewall"
          ],
          "disabledIds": []
        }
        """
        try Data(legacyState.utf8).write(to: tmp.appendingPathComponent("plugins-state.json"))
        try Data("{\"folderPaths\":[]}".utf8).write(to: settingsDir.appendingPathComponent("com.scena.plugin.library.json"))

        let manager = PluginManager(appSupportDir: tmp)
        manager.register(LibraryPlugin())
        manager.register(TubeWallPlugin())

        #expect(manager.isEnabled("com.scenaplayer.plugin.library"))
        #expect(manager.isEnabled("com.scenaplayer.plugin.tubewall"))
        #expect(FileManager.default.fileExists(atPath: settingsDir.appendingPathComponent("com.scenaplayer.plugin.library.json").path))
        let persisted = try String(contentsOf: tmp.appendingPathComponent("plugins-state.json"), encoding: .utf8)
        #expect(persisted.contains("com.scenaplayer.plugin.library"))
        #expect(!persisted.contains("com.scena.plugin.library"))
    }

    @Test("N-17 startup orphan thumbnail sweep removes unreferenced files only on healthy load")
    @MainActor
    func startupOrphanThumbnailSweep() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-orphan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let store = WatchHistoryStore(appSupportDir: tmp)
        let keptEntry = store.record(
            id: "file:/tmp/kept.mp4",
            sourcePluginID: "com.scenaplayer.plugin.library",
            sourceKind: .local,
            title: "Kept",
            resumeTarget: "/tmp/kept.mp4",
            persist: true
        )
        let keptFilename = try #require(
            store.saveThumbnailPNG(Data([0x89, 0x50, 0x4E, 0x47]), forEntryID: keptEntry!.id, localPath: "/tmp/kept.mp4")
        )
        let orphanURL = store.thumbsDirectoryURL.appendingPathComponent("orphan-stale.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: orphanURL)
        #expect(FileManager.default.fileExists(atPath: orphanURL.path))

        // Corrupt JSON must NOT delete thumbnails on load (fail-closed safety)
        let validBackup = try Data(contentsOf: store.fileURL)
        try Data("{not valid json".utf8).write(to: store.fileURL)
        let corruptStore = WatchHistoryStore(appSupportDir: tmp)
        #expect(corruptStore.lastLoadError != nil)
        #expect(FileManager.default.fileExists(atPath: orphanURL.path))
        #expect(FileManager.default.fileExists(atPath: store.thumbsDirectoryURL.appendingPathComponent(keptFilename).path))

        // Restoring valid JSON sweeps orphan while preserving referenced thumbnail
        try validBackup.write(to: store.fileURL)
        let healthyStore = WatchHistoryStore(appSupportDir: tmp)
        #expect(healthyStore.lastLoadError == nil)
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
        #expect(FileManager.default.fileExists(atPath: store.thumbsDirectoryURL.appendingPathComponent(keptFilename).path))
    }

    @Test("WebChannel saveThumbnailPNG(localPath: nil) persists, respects pause, cleans up, and never downgrades specific titles")
    @MainActor
    func webChannelThumbAndTitleUpgradeProtection() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-wcthumb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let store = WatchHistoryStore(appSupportDir: tmp)
        let id = WatchHistoryStore.channelEntryID(pluginID: WebChannelCatalog.netflixID, contentID: "70143836")

        // Initial generic title arrives first -> upgrades cleanly when rich title arrives.
        let initial = try #require(store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Netflix",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/watch/70143836",
            artworkPathOrURL: "https://occ-0-1.nflxso.net/initial.jpg"
        ))
        #expect(initial.title == "Netflix")

        let upgraded = try #require(store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Breaking Bad",
            subtitle: "S1:E1 Pilot · Netflix",
            resumeTarget: "https://www.netflix.com/watch/70143836"
        ))
        #expect(upgraded.title == "Breaking Bad")
        #expect(upgraded.subtitle == "S1:E1 Pilot · Netflix")
        #expect(upgraded.sourceBadgeLabel == "Netflix")

        // Generic re-probe MUST NOT downgrade specific title or rich subtitle.
        let afterGeneric = try #require(store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Netflix",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/watch/70143836"
        ))
        #expect(afterGeneric.title == "Breaking Bad")
        #expect(afterGeneric.subtitle == "S1:E1 Pilot · Netflix")

        // Save webChannel thumbnail with localPath: nil -> persists across reload.
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let thumbName = try #require(store.saveThumbnailPNG(pngBytes, forEntryID: id, localPath: nil))
        #expect(thumbName == WatchHistoryStore.thumbnailFilename(for: id))
        let savedEntry = try #require(store.entry(id: id))
        let thumbURL = try #require(store.cachedThumbnailURL(for: savedEntry))
        #expect(FileManager.default.fileExists(atPath: thumbURL.path))

        // Remote re-probe MUST NOT overwrite the cached local PNG filename.
        _ = store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Breaking Bad",
            subtitle: "S1:E1 Pilot · Netflix",
            resumeTarget: "https://www.netflix.com/watch/70143836",
            artworkPathOrURL: "https://occ-0-1.nflxso.net/later.jpg"
        )
        #expect(store.entry(id: id)?.localThumbnailFilename == thumbName)

        // Reload keeps entry and cached thumbnail intact.
        let reloaded = WatchHistoryStore(appSupportDir: tmp)
        let reloadedEntry = try #require(reloaded.entry(id: id))
        #expect(reloadedEntry.title == "Breaking Bad")
        #expect(reloaded.cachedThumbnailURL(for: reloadedEntry)?.lastPathComponent == thumbName)

        // Paused history refuses saveThumbnailPNG(localPath: nil).
        reloaded.setHistoryPaused(true)
        #expect(reloaded.saveThumbnailPNG(Data([1, 2, 3, 4]), forEntryID: id, localPath: nil) == nil)
        reloaded.setHistoryPaused(false)

        // removeEntry deletes cached webChannel thumbnail from disk.
        reloaded.removeEntry(id: id)
        #expect(!FileManager.default.fileExists(atPath: thumbURL.path))

        // clearAllHistory removes webChannel thumbnails too + orphan sweep handles stale web thumbs.
        _ = reloaded.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Better Call Saul",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/watch/80021955"
        )
        let thumbName2 = try #require(reloaded.saveThumbnailPNG(pngBytes, forEntryID: id, localPath: nil))
        let staleURL = reloaded.thumbsDirectoryURL.appendingPathComponent("stale-web.png")
        try pngBytes.write(to: staleURL)
        let swept = WatchHistoryStore(appSupportDir: tmp)
        #expect(!FileManager.default.fileExists(atPath: staleURL.path))
        #expect(FileManager.default.fileExists(atPath: swept.thumbsDirectoryURL.appendingPathComponent(thumbName2).path))

        swept.clearAllHistory()
        #expect(!FileManager.default.fileExists(atPath: swept.thumbsDirectoryURL.appendingPathComponent(thumbName2).path))
    }

    @Test("Debounced async watch history save executes cleanly off MainActor without Swift 6 isolation trap")
    @MainActor
    func asyncDebouncedSaveOffMainActor() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-wh-async-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WatchHistoryStore(appSupportDir: tmp)
        let url = "https://www.netflix.com/watch/80021955"
        let id = WatchHistoryStore.channelEntryID(pluginID: WebChannelCatalog.netflixID, contentID: "80021955")
        _ = store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Async Save Regression",
            subtitle: "Netflix",
            resumeTarget: url,
            positionSeconds: 42,
            durationSeconds: 300
        )
        // Trigger the debounced background save path on com.scenaplayer.watchhistory.io.
        // Update progress via record(..., persistAsync: true) so watch-history.json is written by the real async path.
        let updated = try #require(store.record(
            id: id,
            sourcePluginID: WebChannelCatalog.netflixID,
            sourceKind: .webChannel,
            title: "Async Save Regression Updated",
            subtitle: "Netflix",
            resumeTarget: url,
            positionSeconds: 99,
            durationSeconds: 300,
            persistAsync: true
        ))
        #expect(updated.title == "Async Save Regression Updated")
        try await Task.sleep(for: .milliseconds(1350))
        #expect(store.lastSaveError == nil)

        let reloaded = WatchHistoryStore(appSupportDir: tmp)
        #expect(reloaded.entry(id: id)?.title == "Async Save Regression Updated")
        #expect(reloaded.entry(id: id)?.positionSeconds == 99)
    }
}
