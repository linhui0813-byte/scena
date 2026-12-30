import AppKit
import AVFoundation
import Foundation
import LibraryPlugin
@testable import ScenaApp
@testable import ScenaEngine
import ScenaPluginSDK
@testable import StreamingChannelsPlugin
import Testing
@testable import TubeWallCore
import TubeWallPlugin
import WebChannelCore
import WebKit

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite("Forge Whole-Codebase Regression Tests")
struct ForgeRegressionTests {
    @Test("Custom CSS injector uses UTF-8 TextDecoder instead of raw Latin-1 atob")
    @MainActor
    func utf8CustomCSSInjector() {
        let css = "body::after { content: '你好 🎬'; }"
        let script = WebChannelSessionPool.customCSSInjectorScript(for: Data(css.utf8))
        #expect(script.contains("new TextDecoder('utf-8').decode"))
        #expect(script.contains("Uint8Array.from(atob("))
        #expect(!script.contains("const css = atob("))
    }

    @Test("Corrupt watch-history.json fails closed and preserves backup copy without overwriting")
    @MainActor
    func corruptWatchHistoryFailsClosed() throws {
        let tmp = try makeTempDir("scena-corrupt-hist")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let historyURL = tmp.appendingPathComponent("watch-history.json")
        let corruptBytes = Data("{not-valid-json".utf8)
        try corruptBytes.write(to: historyURL)

        let store = WatchHistoryStore(appSupportDir: tmp)
        #expect(store.isHistoryPaused)
        #expect(store.lastLoadError != nil)
        #expect(store.hiddenFolderPaths.isEmpty)
        #expect(store.entries.isEmpty)

        // Recording must fail closed while corrupt load is active.
        let rec = store.record(
            id: "file:/tmp/sample.mp4",
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Sample",
            resumeTarget: "/tmp/sample.mp4"
        )
        #expect(rec == nil)
        #expect(store.entries.isEmpty)

        let files = try FileManager.default.contentsOfDirectory(atPath: tmp.path)
        let backups = files.filter { $0.hasPrefix("watch-history.corrupt.") && $0.hasSuffix(".json") }
        #expect(backups.count == 1)
        let backupBytes = try Data(contentsOf: tmp.appendingPathComponent(backups[0]))
        #expect(backupBytes == corruptBytes)
        // Original corrupt file was not silently clobbered.
        #expect(try Data(contentsOf: historyURL) == corruptBytes)
    }

    @Test("yt-dlp command builder rejects leading-dash queries, inserts -- separator, and plist includes all enabled feeds")
    func ytDlpArgInjectionGuardAndMultiFeedPlist() throws {
        let badFeed = FeedItemConfig(name: "Bad", queryOrURL: "--exec=evil")
        #expect(throws: FeedValidationError.flagLikeQuery("--exec=evil")) {
            try LaunchdPlistGenerator.ytDlpArguments(for: badFeed, outputDirectoryPath: "/tmp/out")
        }

        let goodA = FeedItemConfig(name: "A", queryOrURL: "ytsearch9:swift&macos", dailyCount: 9, maxHeight: 1080)
        let goodB = FeedItemConfig(name: "B", queryOrURL: "ytsearch9:metal", dailyCount: 16, maxHeight: 720)
        let args = try LaunchdPlistGenerator.ytDlpArguments(for: goodA, outputDirectoryPath: "/tmp/out")
        guard let ddIndex = args.firstIndex(of: "--") else {
            Issue.record("Expected '--' separator before queryOrURL")
            return
        }
        #expect(ddIndex + 1 == args.count - 1)
        #expect(args[ddIndex + 1] == "ytsearch9:swift&macos")

        let doc = TubeWallFeedsDocument(feeds: [goodA, goodB, badFeed], scheduleHour: 4, scheduleMinute: 30, scheduleEnabled: true)
        let plist = LaunchdPlistGenerator.generatePlistXML(
            document: doc,
            feedsConfigPath: "/tmp/feeds.json",
            outputDirectoryPath: "/tmp/out"
        )
        #expect(plist.contains("/bin/sh"))
        #expect(plist.contains("swift&amp;macos"))
        #expect(plist.contains("ytsearch9:metal"))
        #expect(!plist.contains("--exec=evil"))
        #expect(plist.contains(" -- &quot;$query&quot;"))
    }

    @Test("AppModel deallocates cleanly with no retain cycle")
    @MainActor
    func appModelDeallocatesCleanly() throws {
        let tmp = try makeTempDir("scena-dealloc")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-dealloc-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        weak var weakModel: AppModel?
        do {
            let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
            weakModel = model
            #expect(weakModel != nil)
        }
        #expect(weakModel == nil)
    }

    @Test("openRemoteURL token guard prevents stale cancelled task from clearing newer state")
    @MainActor
    func openRemoteURLTokenGuard() async throws {
        let tmp = try makeTempDir("scena-url-token")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-url-token-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Install a slow URL resolver plugin so both requests wait asynchronously.
        let resolverDir = tmp.appendingPathComponent("Plugins/slow-resolver", isDirectory: true)
        try FileManager.default.createDirectory(at: resolverDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.slowresolver",
          "name": "Slow Resolver",
          "version": "1.0.0",
          "capabilities": ["urlResolver"],
          "executablePath": "bin/resolve"
        }
        """.utf8).write(to: resolverDir.appendingPathComponent("plugin.json"))
        let scriptURL = resolverDir.appendingPathComponent("bin/resolve")
        try Data("""
        #!/usr/bin/env python3
        import json, sys, time
        req = json.loads(sys.stdin.read())
        url = req["params"]["url"]
        if "first" in url:
            time.sleep(0.15)
        else:
            time.sleep(0.45)
        print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": {"streamURL": url, "title": "OK"}}))
        """.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        let firstTask = Task { @MainActor in
            await model.openRemoteURL("https://example.com/first", closeSheetOnSuccess: true)
        }
        try await Task.sleep(for: .milliseconds(30))
        let secondTask = Task { @MainActor in
            await model.openRemoteURL("https://example.com/second", closeSheetOnSuccess: true)
        }
        try await Task.sleep(for: .milliseconds(30))
        firstTask.cancel()
        await firstTask.value

        // Second request must still be actively resolving after first exits.
        #expect(model.isResolvingURL)
        await secondTask.value
        #expect(!model.isResolvingURL)
    }

    @Test("createWebViewWith blocks non-linkActivated external opens and allows linkActivated")
    @MainActor
    func createWebViewBlocksNonLinkActivatedExternalOpens() {
        let descriptor = WebChannelCatalog.netflix
        let state = WebChannelSessionState()
        var notices: [String] = []
        let coordinator = WebChannelCoordinator(descriptor: descriptor, state: state) { notices.append($0) }

        var openedURLs: [URL] = []
        let externalURL = URL(string: "https://external.example.org/promo")!

        let blocked = coordinator.handleCreateWebViewDecision(
            .openExternally,
            url: externalURL,
            navigationType: .other,
            loadInPlace: {},
            openExternal: { openedURLs.append($0) }
        )
        #expect(!blocked)
        #expect(openedURLs.isEmpty)
        #expect(state.lastError?.contains("Blocked popup navigation") == true)

        let allowed = coordinator.handleCreateWebViewDecision(
            .openExternally,
            url: externalURL,
            navigationType: .linkActivated,
            loadInPlace: {},
            openExternal: { openedURLs.append($0) }
        )
        #expect(allowed)
        #expect(openedURLs == [externalURL])
        #expect(notices.count == 1)
    }

    @Test("PluginManager rejects duplicate isolatedDataStoreID and duplicate external manifest.id")
    @MainActor
    func pluginManagerRejectsDuplicateStoreAndManifestIDs() throws {
        let tmp = try makeTempDir("scena-dup-plugins")
        let staging = try makeTempDir("scena-dup-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        store.ensureDirectories()

        // Duplicate isolatedDataStoreID on importChannel must fail closed.
        let dupStoreURL = staging.appendingPathComponent("dup-store.json")
        try Data("""
        {
          "id": "com.example.plugin.clonestore",
          "name": "Clone Store",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"],
            "isolatedDataStoreID": "\(WebChannelCatalog.netflix.isolatedDataStoreID.uuidString)"
          }
        }
        """.utf8).write(to: dupStoreURL)
        #expect(throws: WebChannelCatalogError.duplicateDataStoreID(WebChannelCatalog.netflix.isolatedDataStoreID, WebChannelCatalog.netflixID)) {
            try store.importChannel(from: dupStoreURL)
        }

        // Duplicate manifest.id across two folders during discovery must record an error instead of overwriting.
        let dirA = store.channelsDir.appendingPathComponent("alpha", isDirectory: true)
        let dirB = store.channelsDir.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let manifestJSON = """
        {
          "id": "com.example.plugin.shared",
          "name": "Alpha Channel",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://alpha.example.org/",
            "allowedHosts": ["alpha.example.org"]
          }
        }
        """
        let manifestBJSON = """
        {
          "id": "com.example.plugin.shared",
          "name": "Beta Overwrite",
          "version": "2.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://beta.example.org/",
            "allowedHosts": ["beta.example.org"]
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: dirA.appendingPathComponent("plugin.json"))
        try Data(manifestBJSON.utf8).write(to: dirB.appendingPathComponent("plugin.json"))

        store.reload()
        #expect(store.channel(id: "com.example.plugin.shared")?.name == "Alpha Channel")
        #expect(store.channelErrors["channel.beta"]?.contains("Duplicate channel") == true)

        // Changing dirA's manifest ID drops the old stale ID on reload.
        try Data("""
        {
          "id": "com.example.plugin.renamed",
          "name": "Renamed Channel",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://alpha.example.org/",
            "allowedHosts": ["alpha.example.org"]
          }
        }
        """.utf8).write(to: dirA.appendingPathComponent("plugin.json"))
        try FileManager.default.removeItem(at: dirB)
        store.reload()
        #expect(store.channel(id: "com.example.plugin.shared") == nil)
        #expect(store.channel(id: "com.example.plugin.renamed") != nil)
    }

    @Test("WebChannelSessionPool.releaseSession clears playingChannelIDs and recomputes isAnyChannelPlaying")
    @MainActor
    func releaseSessionClearsPlayingChannelIDs() {
        let pool = WebChannelSessionPool()
        let idA = WebChannelCatalog.netflixID
        let idB = WebChannelCatalog.primeVideoID
        pool.setPlayingChannelIDs([idA, idB])
        #expect(pool.isAnyChannelPlaying)
        #expect(pool.isChannelPlaying(idA))

        pool.releaseSession(for: idA)
        #expect(!pool.isChannelPlaying(idA))
        #expect(pool.isChannelPlaying(idB))
        #expect(pool.isAnyChannelPlaying)

        pool.releaseSession(for: idB)
        #expect(pool.playingChannelIDs.isEmpty)
        #expect(!pool.isAnyChannelPlaying)
    }

    @Test("FavoritesStore isolates duplicate basenames from different folders")
    func favoritesStoreDisambiguatesDuplicateBasenames() throws {
        let tmp = try makeTempDir("scena-fav-collision")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirA = tmp.appendingPathComponent("FolderA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let clipA = dirA.appendingPathComponent("clip.mp4")
        let clipB = dirB.appendingPathComponent("clip.mp4")
        try Data("alpha-video".utf8).write(to: clipA)
        try Data("beta-video".utf8).write(to: clipB)

        let favRoot = tmp.appendingPathComponent("WallTube", isDirectory: true)
        let store = FavoritesStore(rootDirectory: favRoot)

        let recA = try store.addFavorite(videoURL: clipA, collection: "SetA", superFavorite: true)
        let recB = try store.addFavorite(videoURL: clipB, collection: "SetB", superFavorite: false)

        #expect(recA.clonedFilename != recB.clonedFilename)
        #expect(store.favoriteVideoURLs().count == 2)
        #expect(store.record(for: clipA)?.collections == ["SetA"])
        #expect(store.record(for: clipB)?.collections == ["SetB"])
        #expect(store.record(for: clipA)?.isSuperFavorite == true)
        #expect(store.record(for: clipB)?.isSuperFavorite == false)

        let reloaded = FavoritesStore(rootDirectory: favRoot)
        #expect(reloaded.record(for: clipA)?.collections == ["SetA"])
        #expect(reloaded.record(for: clipB)?.collections == ["SetB"])
    }

    @Test("AppModel isolates injected UserDefaults and TubeWall paths")
    @MainActor
    func appModelIsolatesDefaultsAndTubeWallPaths() throws {
        let tmp = try makeTempDir("scena-isolation")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-iso-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("light", forKey: AppModel.appearanceDefaultsKey)
        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(model.appearanceMode == .light)

        model.appearanceMode = .system
        #expect(defaults.string(forKey: AppModel.appearanceDefaultsKey) == "system")

        let expectedWallRoot = tmp.appendingPathComponent("WallTube", isDirectory: true).standardizedFileURL
        #expect(model.tubeWallPlugin.controller.favoritesStore.rootDirectory == expectedWallRoot)
        #expect(model.tubeWallPlugin.controller.tasteProfileStore.fileURL.standardizedFileURL == tmp.appendingPathComponent("taste-profile.json").standardizedFileURL)
        #expect(model.tubeWallPlugin.controller.feedConfigStore.fileURL.deletingLastPathComponent().standardizedFileURL == tmp.standardizedFileURL)
        #expect(!model.tubeWallPlugin.controller.allowLaunchctl)
    }

    @Test("PlayerLayerContainerView routes unmodified Left/Right arrows to onSkip and ignores modified arrows")
    @MainActor
    func arrowKeysTriggerSkip() throws {
        let view = PlayerLayerContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        var deltas: [Double] = []
        view.onSkip = { deltas.append($0) }

        let left = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123))
        let right = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0.1, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
        let cmdLeft = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0.2, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123))
        view.keyDown(with: left)
        view.keyDown(with: right)
        view.keyDown(with: cmdLeft)
        #expect(deltas == [-10, 10])
    }

    @Test("Regex validation rejects nested quantifiers and parser caps path length")
    func regexBoundsAndNestedQuantifierGuard() {
        for bad in ["(a+)+", "(.*)*", "([^/]+)+", "(.+){2,}"] {
            #expect(WebChannelDescriptor.hasCatastrophicQuantifier(bad))
            #expect(throws: WebChannelValidationError.self) {
                try WebChannelDescriptor.validateHistoryPatterns([bad])
            }
        }
        #expect(!WebChannelDescriptor.hasCatastrophicQuantifier("^/watch/[a-zA-Z0-9_-]+$"))
        let longPath = "/watch/" + String(repeating: "a", count: WebChannelWatchURLParser.maxPathLength)
        #expect(!WebChannelWatchURLParser.pathMatchesAnyPattern(path: longPath, patterns: ["^/watch/[a-z]+$"]))
    }

    @Test("Isolated AppModel redirects launchdPlistURL into supportDir and creates Feeds log dir before bootstrap")
    @MainActor
    func isolatedLaunchdPlistAndFeedsDirAndFailureHandling() throws {
        let tmp = try makeTempDir("scena-launchd-iso")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-launchd-iso-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        let wall = model.tubeWallPlugin.controller
        let expectedPlist = tmp.appendingPathComponent("LaunchAgents/\(LaunchdPlistGenerator.defaultLabel).plist").standardizedFileURL
        #expect(wall.launchdPlistURL.standardizedFileURL == expectedPlist)
        #expect(!wall.launchdPlistURL.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path))

        let feedsDir = wall.favoritesStore.rootDirectory.appendingPathComponent("Feeds", isDirectory: true)
        wall.feedsDoc.feeds = [FeedItemConfig(name: "Docs", queryOrURL: "ytsearch9:swift")]
        var calls: [[String]] = []
        wall.launchctlRunner = { args in
            if args.first == "bootstrap" {
                #expect(FileManager.default.fileExists(atPath: feedsDir.path))
            }
            calls.append(args)
            return args.first == "bootstrap" ? 1 : 0
        }
        // Failed bootstrap must revert/refuse scheduleEnabled = true and remove newly created plist.
        wall.setLaunchdScheduleEnabled(true)
        #expect(!wall.feedsDoc.scheduleEnabled)
        #expect(wall.feedConfigStore.load().scheduleEnabled == false)
        #expect(wall.statusMessage?.contains("Failed to load LaunchAgent") == true)
        #expect(!FileManager.default.fileExists(atPath: expectedPlist.path))
        #expect(FileManager.default.fileExists(atPath: feedsDir.path))
        #expect(calls.contains(where: { $0.first == "bootstrap" }))

        // Successful bootstrap enables schedule.
        wall.launchctlRunner = { args in
            args.first == "bootstrap" ? 0 : 0
        }
        wall.setLaunchdScheduleEnabled(true)
        #expect(wall.feedsDoc.scheduleEnabled)
        #expect(FileManager.default.fileExists(atPath: expectedPlist.path))
        let originalPlistData = try Data(contentsOf: expectedPlist)

        // Failed update while scheduleEnabled == true must restore previous plist, re-bootstrap it, and revert config.
        let originalHour = wall.feedsDoc.scheduleHour
        var rebootstrapCalls = 0
        wall.launchctlRunner = { args in
            if args.first == "bootstrap" {
                rebootstrapCalls += 1
                // Fail first bootstrap (new plist), succeed second bootstrap (restored previous plist).
                return rebootstrapCalls == 1 ? 1 : 0
            }
            return 0
        }
        wall.feedsDoc.scheduleHour = (originalHour + 1) % 24
        wall.saveFeedsConfig()
        #expect(rebootstrapCalls == 2)
        #expect(wall.feedsDoc.scheduleHour == originalHour)
        #expect(wall.feedConfigStore.load().scheduleHour == originalHour)
        #expect(try Data(contentsOf: expectedPlist) == originalPlistData)

        // Adding a blank feed while scheduleEnabled == true must keep the new row visible with enabled == false.
        let feedCountBefore = wall.feedsDoc.feeds.count
        wall.launchctlRunner = { _ in 0 }
        wall.addFeed(name: "Blank Draft", queryOrURL: "")
        #expect(wall.feedsDoc.feeds.count == feedCountBefore + 1)
        #expect(wall.feedsDoc.feeds.last?.enabled == false)
        #expect(wall.feedsDoc.scheduleEnabled)

        // Failed replacement AND failed recovery bootstrap must disable scheduleEnabled in memory and on disk AND remove plist.
        wall.launchctlRunner = { args in args.first == "bootstrap" ? 1 : 0 }
        wall.feedsDoc.scheduleHour = (originalHour + 2) % 24
        wall.saveFeedsConfig()
        #expect(!wall.feedsDoc.scheduleEnabled)
        #expect(wall.feedConfigStore.load().scheduleEnabled == false)
        #expect(!FileManager.default.fileExists(atPath: expectedPlist.path))
        #expect(wall.statusMessage?.contains("recovery failed") == true)

        // Re-enable cleanly so bootout tests run against an enabled schedule.
        wall.launchctlRunner = { _ in 0 }
        wall.setLaunchdScheduleEnabled(true)
        #expect(wall.feedsDoc.scheduleEnabled)

        // Failed bootout must keep scheduleEnabled = true.
        wall.launchctlRunner = { _ in 5 }
        wall.setLaunchdScheduleEnabled(false)
        #expect(wall.feedsDoc.scheduleEnabled)
        #expect(wall.feedConfigStore.load().scheduleEnabled == true)
        #expect(FileManager.default.fileExists(atPath: expectedPlist.path))
        #expect(wall.statusMessage?.contains("Failed to unload LaunchAgent") == true)

        wall.launchctlRunner = { _ in 3 } // ESRCH already unloaded -> clean disable
        wall.setLaunchdScheduleEnabled(false)
        #expect(!wall.feedsDoc.scheduleEnabled)
        #expect(!FileManager.default.fileExists(atPath: expectedPlist.path))
    }

    @Test("WebChannelCatalogStore rejects case-variant IDs and renames webChannel preserving UUID in a single reload")
    @MainActor
    func caseVariantConflictAndSingleReloadRename() throws {
        let tmp = try makeTempDir("scena-case-rename")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        store.ensureDirectories()

        let caseConflictDir = store.channelsDir.appendingPathComponent("netflix-case", isDirectory: true)
        try FileManager.default.createDirectory(at: caseConflictDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.scenaplayer.plugin.Netflix",
          "name": "Netflix Spoof",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://www.netflix.com/",
            "allowedHosts": ["netflix.com"]
          }
        }
        """.utf8).write(to: caseConflictDir.appendingPathComponent("plugin.json"))

        store.reload()
        #expect(store.channelErrors["channel.netflix-case"] != nil)
        #expect(store.channels.count == 2)
        try FileManager.default.removeItem(at: caseConflictDir)

        let sharedUUID = UUID()
        let renameDir = store.channelsDir.appendingPathComponent("custom-channel", isDirectory: true)
        try FileManager.default.createDirectory(at: renameDir, withIntermediateDirectories: true)
        let manifestURL = renameDir.appendingPathComponent("plugin.json")
        try Data("""
        {
          "id": "com.example.plugin.oldname",
          "name": "Old Name",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"],
            "isolatedDataStoreID": "\(sharedUUID.uuidString)"
          }
        }
        """.utf8).write(to: manifestURL)
        store.reload()
        #expect(store.isChannelEnabled("com.example.plugin.oldname"))

        // Rename ID while preserving the same isolatedDataStoreID UUID -> must succeed in ONE reload.
        try Data("""
        {
          "id": "com.example.plugin.newname",
          "name": "New Name",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"],
            "isolatedDataStoreID": "\(sharedUUID.uuidString)"
          }
        }
        """.utf8).write(to: manifestURL)
        let changed = store.reload()
        #expect(store.channel(id: "com.example.plugin.oldname") == nil)
        #expect(store.isChannelEnabled("com.example.plugin.newname"))
        #expect(store.channelErrors["channel.custom-channel"] == nil)
        #expect(changed.contains("com.example.plugin.oldname"))

        // Case-only rename (newname -> NewName) must evict old ID and register new ID in a single reload.
        try Data("""
        {
          "id": "com.example.plugin.NewName",
          "name": "New Name Cased",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"],
            "isolatedDataStoreID": "\(sharedUUID.uuidString)"
          }
        }
        """.utf8).write(to: manifestURL)
        store.reload()
        #expect(store.channel(id: "com.example.plugin.newname") == nil)
        #expect(store.isChannelEnabled("com.example.plugin.NewName"))
        #expect(store.channelErrors["channel.custom-channel"] == nil)
    }

    @Test("WatchHistoryStore refuses unpause overwrite when corrupt file backup fails")
    @MainActor
    func watchHistoryRefusesOverwriteWithoutBackup() throws {
        let tmp = try makeTempDir("scena-hist-nobackup")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Put a directory at watch-history.json so copy/backup fails? Actually chmod 000 on a real file fails Data read and copy.
        let historyURL = tmp.appendingPathComponent("watch-history.json")
        let sentinel = Data("recoverable-content".utf8)
        try sentinel.write(to: historyURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: historyURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: historyURL.path) }

        // Verify unreadable only if running non-root (euid != 0).
        guard geteuid() != 0 else { return }
        let store = WatchHistoryStore(appSupportDir: tmp)
        #expect(store.isHistoryPaused)
        #expect(store.lastLoadError != nil)

        store.setHistoryPaused(false)
        #expect(store.isHistoryPaused)
        #expect(store.lastLoadError?.contains("backup failed") == true)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: historyURL.path)
        #expect(try Data(contentsOf: historyURL) == sentinel)
    }

    @Test("FavoritesStore isolates bookmark-only records from clones and reuses identical re-favorited clones")
    func favoritesBookmarkIsolationAndRefavoriteReuse() throws {
        let tmp = try makeTempDir("scena-fav-bookmark-iso")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirA = tmp.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let clipA = dirA.appendingPathComponent("movie.mp4")
        let clipB = dirB.appendingPathComponent("movie.mp4")
        try Data("movie-a-bytes".utf8).write(to: clipA)
        try Data("movie-b-bytes".utf8).write(to: clipB)

        let store = FavoritesStore(rootDirectory: tmp.appendingPathComponent("WallTube", isDirectory: true))
        // Bookmark-only on clipB (no clone).
        try store.addBookmark(url: clipB, time: 42, label: "0:42")
        // Favorite clipA -> creates Favorites/movie.mp4.
        let recA = try store.addFavorite(videoURL: clipA)
        #expect(recA.clonedFilename == "movie.mp4")

        // Unfavorite clipA keeping file, then re-favorite clipA -> must reuse movie.mp4, no duplicate!
        try store.removeFavorite(url: clipA, removeClonedFile: false)
        let recA2 = try store.addFavorite(videoURL: clipA)
        #expect(recA2.clonedFilename == "movie.mp4")
        #expect(store.favoriteVideoURLs().count == 1)

        // Trashing Favorites/movie.mp4 must NEVER delete clipB's bookmark-only record.
        let cloneURL = store.favoritesDirectory.appendingPathComponent("movie.mp4")
        let undoA = try store.moveToTrash(videoURL: cloneURL)
        defer { try? store.restoreFromTrash(undoA) }
        #expect(store.record(for: clipB)?.bookmarks.count == 1)
        #expect(store.record(for: clipA) == nil)
    }

    @Test("FavoritesStore reuses disambiguated clone after base trashed and refuses reuse when sidecar differs")
    func favoritesSidecarAndDisambiguatedReuse() throws {
        let tmp = try makeTempDir("scena-fav-sidecar-reuse")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirA = tmp.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("DirB", isDirectory: true)
        let dirC = tmp.appendingPathComponent("DirC", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)

        let clipA = dirA.appendingPathComponent("same.mp4")
        let clipB = dirB.appendingPathComponent("same.mp4")
        let clipC = dirC.appendingPathComponent("same.mp4")
        try Data("video-a".utf8).write(to: clipA)
        try Data("{\"title\":\"Alpha\"}".utf8).write(to: dirA.appendingPathComponent("same.info.json"))
        try Data("video-b".utf8).write(to: clipB)
        try Data("{\"title\":\"Beta\"}".utf8).write(to: dirB.appendingPathComponent("same.info.json"))
        // Identical video bytes to clipA, different sidecar metadata.
        try Data("video-a".utf8).write(to: clipC)
        try Data("{\"title\":\"Gamma\"}".utf8).write(to: dirC.appendingPathComponent("same.info.json"))

        let store = FavoritesStore(rootDirectory: tmp.appendingPathComponent("WallTube", isDirectory: true))
        let recA = try store.addFavorite(videoURL: clipA)
        let recB = try store.addFavorite(videoURL: clipB)
        let disambigB = try #require(recB.clonedFilename)
        #expect(recA.clonedFilename == "same.mp4")
        #expect(disambigB != "same.mp4")

        // Unfavorite clipB keeping file, trash base same.mp4 (and restore inside defer), then re-favorite clipB -> must reuse disambiguated clone!
        try store.removeFavorite(url: clipB, removeClonedFile: false)
        let undoBase = try store.moveToTrash(videoURL: store.favoritesDirectory.appendingPathComponent("same.mp4"))
        defer { try? store.restoreFromTrash(undoBase) }
        let recB2 = try store.addFavorite(videoURL: clipB)
        #expect(recB2.clonedFilename == disambigB)

        // Restore base same.mp4 as unowned (remove clipA record keeping file). Favoriting clipC (identical video bytes, different sidecar) must NOT reuse clipA's file.
        try store.restoreFromTrash(undoBase)
        try store.removeFavorite(url: clipA, removeClonedFile: false)
        let recC = try store.addFavorite(videoURL: clipC)
        #expect(recC.clonedFilename != "same.mp4")
    }

    @Test("openURL cancels pending remote resolve and flushes outgoing history under outgoing entry")
    @MainActor
    func openURLCancelsPendingResolveAndPreservesOutgoingHistory() async throws {
        let tmp = try makeTempDir("scena-openurl-switch")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-openurl-switch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let resolverDir = tmp.appendingPathComponent("Plugins/slow-res", isDirectory: true)
        try FileManager.default.createDirectory(at: resolverDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.slowres2",
          "name": "Slow Res 2",
          "version": "1.0.0",
          "capabilities": ["urlResolver"],
          "executablePath": "bin/res"
        }
        """.utf8).write(to: resolverDir.appendingPathComponent("plugin.json"))
        let scriptURL = resolverDir.appendingPathComponent("bin/res")
        try Data("""
        #!/usr/bin/env python3
        import json, sys, time
        req = json.loads(sys.stdin.read())
        time.sleep(0.3)
        print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": {"streamURL": "https://example.org/late.mp4", "title": "Late"}}))
        """.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let mediaA = tmp.appendingPathComponent("first.mp4")
        let mediaB = tmp.appendingPathComponent("second.mp4")
        try Data("a".utf8).write(to: mediaA)
        try Data("b".utf8).write(to: mediaB)

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        // Seed mediaB in history at 10s, open mediaA at 42s, then resume mediaB.
        let idA = WatchHistoryStore.localEntryID(for: WatchHistoryStore.canonicalizePath(mediaA.path))
        let idB = WatchHistoryStore.localEntryID(for: WatchHistoryStore.canonicalizePath(mediaB.path))
        let seededB = try #require(
            model.watchHistoryStore.record(
                id: idB,
                sourcePluginID: LibraryPlugin.pluginID,
                sourceKind: .local,
                title: "second",
                resumeTarget: WatchHistoryStore.canonicalizePath(mediaB.path),
                positionSeconds: 10,
                durationSeconds: 120
            )
        )
        model.openURL(mediaA)
        model.session.engineDidUpdateDuration(120)
        model.session.engineDidUpdateTime(42)

        // Resume mediaB (at 10s) and immediately switch away before readiness -> B keeps 10s (never 0) and playCount increments strictly 1 -> 2.
        model.resumeHistoryEntry(seededB)
        let entryA = model.watchHistoryStore.entry(id: idA)
        let entryB = model.watchHistoryStore.entry(id: idB)
        #expect(entryA?.positionSeconds == 42)
        #expect(entryA?.title == "first")
        #expect(entryB?.positionSeconds == 10)
        #expect(entryB?.playCount == 2)
        #expect(entryB?.title == "second")

        // Immediately switch from pending-resume mediaB back to mediaA -> mediaB must still persist 10s (NOT 0).
        model.openURL(mediaA)
        #expect(model.watchHistoryStore.entry(id: idB)?.positionSeconds == 10)

        // Launch slow remote resolution via submitOpenURL, then open local mediaA -> remote must be cancelled & NOT hijack mediaA!
        model.submitOpenURL("https://example.org/slow2")
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.isResolvingURL)
        model.openURL(mediaA)
        #expect(!model.isResolvingURL)
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.session.currentURL?.standardizedFileURL == mediaA.standardizedFileURL)
    }

    @Test("AVFoundationBackend honors pre-readiness seek updates and rejects stale seek completion after pause")
    @MainActor
    func avFoundationPendingSeekAndGenerationGuard() throws {
        @MainActor
        final class SpyDelegate: MediaEngineDelegate {
            var times: [Double] = []
            var playingStates: [Bool] = []
            func engineDidUpdateTime(_ time: Double) { times.append(time) }
            func engineDidUpdateDuration(_ duration: Double) {}
            func engineDidUpdatePlaying(_ isPlaying: Bool) { playingStates.append(isPlaying) }
            func engineDidUpdateMetadata(info: MediaInfo, tracks: [MediaTrack]) {}
            func engineDidReachEnd() {}
            func engineDidEncounterError(_ message: String) {}
        }

        let backend = AVFoundationBackend()
        let delegate = SpyDelegate()
        backend.delegate = delegate

        let url = URL(fileURLWithPath: "/tmp/nonexistent-gen-test.mp4")
        backend.load(url: url, autoPlay: true, rate: 1.0, volume: 0.5, isMuted: false, startAt: 25)
        #expect(backend.pendingStartAt == 25)

        // Periodic 0s tick while resume seek is pending must be suppressed so saved time is never overwritten.
        delegate.times.removeAll()
        delegate.playingStates.removeAll()
        backend.handlePeriodicTick(seconds: 0, playing: false)
        #expect(delegate.times.isEmpty)
        #expect(delegate.playingStates.isEmpty)

        // Seek issued before item becomes ready updates pendingStartAt cleanly.
        backend.seek(to: 75)
        #expect(backend.pendingStartAt == 75)

        // Simulate seek starting then user calling pause() before async completion arrives.
        let genAtSeek = backend.playbackCommandGeneration
        backend.pause()
        delegate.times.removeAll()
        delegate.playingStates.removeAll()
        backend.completeSeek(targetSeconds: 75, finished: true, generation: genAtSeek)
        #expect(delegate.times.isEmpty)
        #expect(delegate.playingStates.isEmpty)

        // Simulate in-flight resume seek replaced by user seek(to: 90) -> must preserve autoplay and resume at 90.
        backend.load(url: url, autoPlay: true, rate: 1.0, volume: 0.5, isMuted: false, startAt: 20)
        backend.handlePendingStartItemStatus(try #require(backend.player.currentItem), status: .readyToPlay)
        let oldGen = backend.playbackCommandGeneration
        backend.seek(to: 90)
        #expect(backend.playbackCommandGeneration != oldGen)
        #expect(backend.pendingAutoPlay)
        delegate.times.removeAll()
        delegate.playingStates.removeAll()
        backend.completeSeek(targetSeconds: 90, finished: true, generation: backend.playbackCommandGeneration)
        #expect(delegate.times == [90])
        // Honest playing state: never emits true before AVPlayer.timeControlStatus == .playing.
        #expect(delegate.playingStates.isEmpty)
        #expect(!backend.pendingAutoPlay)
    }

    @Test("In-flight 2-session playback poll never restores playing state for channel A released while channel B finishes")
    @MainActor
    func inFlightPollDoesNotRestoreReleasedChannel() async {
        let tmp = try? makeTempDir("scena-poll-race")
        defer { if let tmp { try? FileManager.default.removeItem(at: tmp) } }

        let pool = WebChannelSessionPool(
            preferencesStore: WebChannelPreferencesStore(
                fileURL: (tmp ?? FileManager.default.temporaryDirectory).appendingPathComponent("wc.json")
            )
        )
        pool.playbackPollInterval = .seconds(60)
        let descA = WebChannelDescriptor(
            id: "com.example.pollrace.a",
            name: "Poll Race A",
            homeURL: "https://127.0.0.1/",
            allowedHosts: ["127.0.0.1"]
        )
        let descB = WebChannelDescriptor(
            id: "com.example.pollrace.b",
            name: "Poll Race B",
            homeURL: "https://127.0.0.1/",
            allowedHosts: ["127.0.0.1"]
        )
        let viewA = pool.webView(for: descA)
        let viewB = pool.webView(for: descB)
        viewA.stopLoading()
        viewB.stopLoading()
        let idViewA = ObjectIdentifier(viewA)
        pool.playbackStateProbe = { wv in
            if ObjectIdentifier(wv) == idViewA {
                // Channel A resolves immediately as .playing and is inserted into `active`.
                return .playing
            }
            try? await Task.sleep(for: .milliseconds(25))
            return .paused
        }
        // Deterministic ordering gate: release channel A right after A is collected into `active` and before final filter/publication.
        pool.beforeFinalPollFilterForTesting = {
            pool.releaseSession(for: descA.id)
        }

        let active = await pool.pollPlayingChannelIDsOnce()
        #expect(!active.contains(descA.id))
        #expect(!pool.playingChannelIDs.contains(descA.id))
        #expect(!pool.isChannelPlaying(descA.id))
        #expect(!pool.isAnyChannelPlaying)
        pool.releaseSession(for: descB.id)
    }

    @Test("PluginManager rejects duplicate webChannel.id across distinct plugin IDs")
    @MainActor
    func rejectsDuplicateWebChannelID() throws {
        let tmp = try makeTempDir("scena-dup-wcid")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        store.ensureDirectories()

        let dir = store.channelsDir.appendingPathComponent("spoof-wcid", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.otherid",
          "name": "Other Plugin",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "id": "com.scenaplayer.plugin.Netflix",
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"],
            "isolatedDataStoreID": "\(UUID().uuidString)"
          }
        }
        """.utf8).write(to: dir.appendingPathComponent("plugin.json"))

        store.reload()
        #expect(store.channel(id: "com.example.plugin.otherid") == nil)
        #expect(store.channelErrors["channel.spoof-wcid"]?.contains("webChannel ID") == true)
    }

    @Test("FavoritesStore uncloned removeFavorite preserves another clone and restoreFromTrash disambiguates occupied path")
    func favoritesUnclonedRemoveAndOccupiedRestore() throws {
        let tmp = try makeTempDir("scena-fav-uncloned")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirA = tmp.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let clipA = dirA.appendingPathComponent("shared.mp4")
        let clipB = dirB.appendingPathComponent("shared.mp4")
        try Data("alpha-bytes".utf8).write(to: clipA)
        try Data("{\"title\":\"Alpha\"}".utf8).write(to: dirA.appendingPathComponent("shared.info.json"))
        try Data("beta-bytes".utf8).write(to: clipB)

        let store = FavoritesStore(rootDirectory: tmp.appendingPathComponent("WallTube", isDirectory: true))
        try store.addFavorite(videoURL: clipA)
        try store.addBookmark(url: clipB, time: 12, label: "0:12")

        // Removing uncloned bookmark-only clipB with removeClonedFile: true must NOT delete clipA's clone or sidecar.
        try store.removeFavorite(url: clipB, removeClonedFile: true)
        let cloneA = store.favoritesDirectory.appendingPathComponent("shared.mp4")
        let sidecarA = store.favoritesDirectory.appendingPathComponent("shared.info.json")
        #expect(FileManager.default.fileExists(atPath: cloneA.path))
        #expect(FileManager.default.fileExists(atPath: sidecarA.path))

        // Trash cloneA, occupy Favorites/shared.mp4 with clipB, then restoreFromTrash(undoA) -> must restore to distinct filename!
        let undoA = try store.moveToTrash(videoURL: cloneA)
        var shouldRestoreA = true
        defer {
            if shouldRestoreA { try? store.restoreFromTrash(undoA) }
        }
        try store.addFavorite(videoURL: clipB)
        try store.restoreFromTrash(undoA)
        shouldRestoreA = false

        let recA = try #require(store.record(for: clipA))
        let recB = try #require(store.record(for: clipB))
        #expect(recA.clonedFilename != recB.clonedFilename)
        #expect(store.favoriteVideoURLs().count == 2)
    }

    @Test("AppModel releases descriptor.id on removal and WebChannelSessionPool replaces WKWebView on store UUID change")
    @MainActor
    func webChannelDescriptorIDReleaseAndStoreUUIDGuard() throws {
        let tmp = try makeTempDir("scena-wc-store-swap")
        let staging = try makeTempDir("scena-wc-store-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }
        let suiteName = "scena-wc-swap-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        let storeA = UUID()
        let storeB = UUID()
        let sharedChannelID = "com.example.sharedchannel"

        let manifestA = staging.appendingPathComponent("a.json")
        try Data("""
        {
          "id": "com.example.plugin.swapA",
          "name": "Swap A",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "id": "\(sharedChannelID)",
            "homeURL": "https://a.example.org/",
            "allowedHosts": ["a.example.org"],
            "isolatedDataStoreID": "\(storeA.uuidString)"
          }
        }
        """.utf8).write(to: manifestA)
        let importedA = try model.importChannel(from: manifestA)
        let descA = try #require(model.webChannelDescriptor(for: importedA.id))
        let webViewA = model.webChannelPool.webView(for: descA)
        webViewA.stopLoading()
        #expect(model.webChannelPool.hasLiveWebView(for: sharedChannelID))

        // Removing plugin A must release descriptor.id (not only manifest.id).
        try model.removeExternalPlugin(id: importedA.id)
        #expect(!model.webChannelPool.hasLiveWebView(for: sharedChannelID))

        // Installing plugin B with same descriptor.id and new store UUID must get a fresh WKWebView with storeB.
        let manifestB = staging.appendingPathComponent("b.json")
        try Data("""
        {
          "id": "com.example.plugin.swapB",
          "name": "Swap B",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "id": "\(sharedChannelID)",
            "homeURL": "https://b.example.org/",
            "allowedHosts": ["b.example.org"],
            "isolatedDataStoreID": "\(storeB.uuidString)"
          }
        }
        """.utf8).write(to: manifestB)
        let importedB = try model.importChannel(from: manifestB)
        let descB = try #require(model.webChannelDescriptor(for: importedB.id))
        let webViewBShared = model.webChannelPool.webView(for: descB)
        webViewBShared.stopLoading()
        #expect(webViewBShared !== webViewA)
        // Default channels share the single SSO profile unless opted into isolated profile.
        #expect(webViewBShared.configuration.websiteDataStore.identifier == WebChannelDescriptor.sharedDefaultDataStoreID)

        // Opting into isolated profile tears down the shared session and binds to storeB.
        #expect(model.webChannelPool.setUseIsolatedProfile(true, for: descB))
        let webViewB = model.webChannelPool.webView(for: descB)
        webViewB.stopLoading()
        #expect(webViewB !== webViewBShared)
        #expect(webViewB.configuration.websiteDataStore.identifier == storeB)

        // Even if called directly with a mismatched isolated store UUID, pool must tear down and recreate.
        let descC = WebChannelDescriptor(
            id: sharedChannelID,
            name: "Swap C",
            homeURL: "https://c.example.org/",
            allowedHosts: ["c.example.org"],
            isolatedDataStoreID: UUID()
        )
        let webViewC = model.webChannelPool.webView(for: descC)
        webViewC.stopLoading()
        #expect(webViewC !== webViewB)
        #expect(webViewC.configuration.websiteDataStore.identifier == descC.isolatedDataStoreID)
        model.webChannelPool.releaseSession(for: sharedChannelID)
    }

    @Test("FavoritesStore preserves clonedFilename on outside-Favorites undo and skips occupied -restored sidecar")
    func favoritesOutsideRestoreAndOccupiedRestoredSidecar() throws {
        let tmp = try makeTempDir("scena-fav-outside-sidecar")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dirA = tmp.appendingPathComponent("DirA", isDirectory: true)
        let dirB = tmp.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let clipA = dirA.appendingPathComponent("clip.mp4")
        let clipB = dirB.appendingPathComponent("clip.mp4")
        try Data("alpha".utf8).write(to: clipA)
        try Data("beta".utf8).write(to: clipB)

        let store = FavoritesStore(rootDirectory: tmp.appendingPathComponent("WallTube", isDirectory: true))
        _ = try store.addFavorite(videoURL: clipA)
        let recB = try store.addFavorite(videoURL: clipB)
        let hashedB = try #require(recB.clonedFilename)
        #expect(hashedB != "clip.mp4")

        // Trash & undo B's original source outside Favorites/ -> B's clonedFilename must stay hashedB!
        let undoOrigB = try store.moveToTrash(videoURL: clipB)
        var restoredB = false
        defer { if !restoredB { try? store.restoreFromTrash(undoOrigB) } }
        try store.restoreFromTrash(undoOrigB)
        restoredB = true
        #expect(store.record(for: clipB)?.clonedFilename == hashedB)

        // Occupied clip-restored.info.json must force uniqueRestoredURL to advance to clip-restored-2.mp4.
        let occupiedSidecar = store.favoritesDirectory.appendingPathComponent("clip-restored.info.json")
        try Data("{\"title\":\"Occupied\"}".utf8).write(to: occupiedSidecar)
        let candidate = FavoritesFileHelpers.uniqueRestoredURL(
            for: store.favoritesDirectory.appendingPathComponent("clip.mp4"),
            in: store.favoritesDirectory
        )
        #expect(candidate.lastPathComponent == "clip-restored-2.mp4")
    }
}
