import Foundation
@testable import ScenaApp
import ScenaPluginSDK
import Testing
import WebChannelCore

@Suite("Wave 3 Channel Ecosystem, Pinning, Favicon & Dynamic Shortcuts Tests")
struct ChannelEcosystemTests {
    @Test("WebChannelCategory infers International, CN, Music, Reading, Custom, and honors explicit override")
    func categoryInference() {
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.netflix", homeURL: "https://www.netflix.com") == .international)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.youtube", homeURL: "https://www.youtube.com") == .international)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.iqiyi", homeURL: "https://www.iqiyi.com") == .cn)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.bilibili", homeURL: "https://www.bilibili.com") == .cn)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.spotify", homeURL: "https://open.spotify.com") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.applemusic", homeURL: "https://music.apple.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.neteasemusic", homeURL: "https://music.163.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.qqmusic", homeURL: "https://y.qq.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.applepodcasts", homeURL: "https://podcasts.apple.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.audible", homeURL: "https://www.audible.com/library/titles") == .music)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://www.audible.co.jp/library/titles") == .music)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://www.audible.co.uk/library/titles") == .music)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://www.audible.de/library/titles") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.youtubemusic", homeURL: "https://music.youtube.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.ximalaya", homeURL: "https://www.ximalaya.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.soundcloud", homeURL: "https://soundcloud.com/") == .music)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://music.youtube.com/") == .music)
        #expect(WebChannelCategory.music.displayName == "Listening")
        #expect(WebChannelCategory.reading.displayName == "Reading")
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.weread", homeURL: "https://weread.qq.com/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://weread.qq.com/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.scenaplayer.plugin.kindle", homeURL: "https://read.amazon.com/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://read.amazon.co.jp/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://readmoo.com/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://bookwalker.jp/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://ebook.hyread.com.tw/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://www.kobo.com/") == .reading)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://stream.example.org") == .custom)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://stream.example.org", explicit: "music") == .music)
        #expect(WebChannelCategory.infer(id: "com.example.custom", homeURL: "https://stream.example.org", explicit: "reading") == .reading)
    }

    @Test("Kindle manifest declares 4 valid region presets (us, jp, uk, de) and WeRead resolves as .reading")
    func readingPluginManifests() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ScenaTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // worktree root
        let channelsDir = repoRoot.appendingPathComponent("plugins/streaming/channels", isDirectory: true)

        let wereadDir = channelsDir.appendingPathComponent("weread", isDirectory: true)
        let wereadManifest = try PluginManager.decodeExternalManifest(
            data: Data(contentsOf: wereadDir.appendingPathComponent("plugin.json")),
            pluginDirectoryURL: wereadDir
        )
        let wereadDesc = try #require(wereadManifest.webChannel).resolved(
            fallbackID: wereadManifest.id,
            fallbackName: wereadManifest.name
        )
        #expect(wereadDesc.resolvedCategory == .reading)
        #expect(wereadDesc.systemImage == "book.closed")

        let kindleDir = channelsDir.appendingPathComponent("kindle", isDirectory: true)
        let kindleManifest = try PluginManager.decodeExternalManifest(
            data: Data(contentsOf: kindleDir.appendingPathComponent("plugin.json")),
            pluginDirectoryURL: kindleDir
        )
        let kindleDesc = try #require(kindleManifest.webChannel).resolved(
            fallbackID: kindleManifest.id,
            fallbackName: kindleManifest.name
        )
        #expect(kindleDesc.resolvedCategory == .reading)
        #expect(kindleDesc.systemImage == "book")
        #expect(kindleDesc.defaultRegionID == "us")
        #expect(kindleDesc.regionPresets.map(\.id) == ["us", "jp", "uk", "de"])
        #expect(kindleDesc.effectiveHomeURL(selectedRegionID: "jp")?.absoluteString == "https://read.amazon.co.jp/")
        #expect(kindleDesc.effectiveHomeURL(selectedRegionID: "uk")?.absoluteString == "https://read.amazon.co.uk/")
        #expect(kindleDesc.effectiveHomeURL(selectedRegionID: "de")?.absoluteString == "https://read.amazon.de/")

        let audibleDir = channelsDir.appendingPathComponent("audible", isDirectory: true)
        let audibleManifest = try PluginManager.decodeExternalManifest(
            data: Data(contentsOf: audibleDir.appendingPathComponent("plugin.json")),
            pluginDirectoryURL: audibleDir
        )
        let audibleDesc = try #require(audibleManifest.webChannel).resolved(
            fallbackID: audibleManifest.id,
            fallbackName: audibleManifest.name
        )
        #expect(audibleDesc.resolvedCategory == .music)
        #expect(audibleDesc.systemImage == "headphones")
        #expect(audibleDesc.defaultRegionID == "us")
        #expect(audibleDesc.regionPresets.map(\.id) == ["us", "jp", "uk", "de"])
        #expect(audibleDesc.effectiveHomeURL(selectedRegionID: "us")?.absoluteString == "https://www.audible.com/library/titles")
        #expect(audibleDesc.effectiveHomeURL(selectedRegionID: "jp")?.absoluteString == "https://www.audible.co.jp/library/titles")
        #expect(audibleDesc.effectiveHomeURL(selectedRegionID: "uk")?.absoluteString == "https://www.audible.co.uk/library/titles")
        #expect(audibleDesc.effectiveHomeURL(selectedRegionID: "de")?.absoluteString == "https://www.audible.de/library/titles")

        let imdbDir = channelsDir.appendingPathComponent("imdb", isDirectory: true)
        let imdbManifest = try PluginManager.decodeExternalManifest(
            data: Data(contentsOf: imdbDir.appendingPathComponent("plugin.json")),
            pluginDirectoryURL: imdbDir
        )
        let imdbDesc = try #require(imdbManifest.webChannel).resolved(
            fallbackID: imdbManifest.id,
            fallbackName: imdbManifest.name
        )
        #expect(imdbManifest.id == "com.scenaplayer.plugin.imdb")
        #expect(imdbDesc.resolvedCategory == .international)
        #expect(imdbDesc.systemImage == "film")
        #expect(imdbDesc.historyPatterns == ["/title/tt"])
        #expect(imdbDesc.effectiveHomeURL(selectedRegionID: nil)?.absoluteString == "https://www.imdb.com/")
    }

    @Test("PluginManager decodes legacy plugins-state.json safely and supports pin + reorder persistence")
    @MainActor
    func pinningAndReorderPersistence() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-w3-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let stateURL = tmp.appendingPathComponent("plugins-state.json")
        let legacyState = """
        {
          "enabledIds": [
            "com.scenaplayer.plugin.library",
            "com.scenaplayer.plugin.tubewall",
            "com.scenaplayer.plugin.netflix",
            "com.scenaplayer.plugin.primevideo"
          ]
        }
        """
        try Data(legacyState.utf8).write(to: stateURL)

        let suiteName = "scena-w3-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(model.pluginManager.registeredManifests.map(\.id).contains("com.scenaplayer.plugin.webchannels"))
        #expect(!model.pluginManager.registeredManifests.contains(where: { $0.id == WebChannelCatalog.netflixID }))
        #expect(!model.pluginManager.registeredManifests.contains(where: { $0.id == WebChannelCatalog.primeVideoID }))
        #expect(model.webChannelsPlugin.catalogStore.pinnedChannelIDs.isEmpty)
        #expect(model.webChannelsPlugin.enabledChannels.map(\.id) == [
            WebChannelCatalog.netflixID,
            WebChannelCatalog.primeVideoID
        ])

        // Pin Prime Video -> moves ahead of Netflix
        model.webChannelsPlugin.catalogStore.togglePinChannel(WebChannelCatalog.primeVideoID)
        #expect(model.webChannelsPlugin.catalogStore.isChannelPinned(WebChannelCatalog.primeVideoID))
        #expect(model.webChannelsPlugin.enabledChannels.first?.id == WebChannelCatalog.primeVideoID)

        // Verify dynamic Cmd+1..9 reflects pinned ordering
        let shortcuts = model.visibleSidebarShortcuts
        #expect(shortcuts.count <= 9)
        #expect(shortcuts.first?.sidebarID == AppModel.recentlyWatchedSidebarID)
        if let firstChannel = shortcuts.first(where: { $0.sidebarID.contains("primevideo") }) {
            #expect(firstChannel.slot < (shortcuts.first(where: { $0.sidebarID.contains("netflix") })?.slot ?? 99))
        }

        // Unpin & move Netflix down via moveChannel
        model.webChannelsPlugin.catalogStore.togglePinChannel(WebChannelCatalog.primeVideoID)
        model.webChannelsPlugin.catalogStore.moveChannel(id: WebChannelCatalog.netflixID, offset: 1)
        #expect(model.webChannelsPlugin.enabledChannels.first?.id == WebChannelCatalog.primeVideoID)

        // Reload WebChannelCatalogStore from disk to confirm persistence in channels-state.json
        let reloaded = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(reloaded.migratedFromPluginsState)
        #expect(reloaded.channelOrder.first == WebChannelCatalog.primeVideoID)
    }
}
