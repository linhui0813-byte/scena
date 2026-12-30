import Foundation
import LibraryPlugin
@testable import ScenaApp
import ScenaPluginSDK
import StreamingChannelsPlugin
import Testing
import TubeWallPlugin
import WebChannelCore

private final class BundleLocator {}

private func makeIsolatedSupportDir(_ prefix: String = "scena-crud") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
private func makeHost(appSupportDir: URL) -> (PluginManager, WebChannelsPlugin) {
    let manager = PluginManager(appSupportDir: appSupportDir)
    manager.ensureDirectories()
    let webChannels = WebChannelsPlugin(appSupportDir: appSupportDir)
    webChannels.catalogStore.ensureDirectories()
    manager.register(LibraryPlugin())
    manager.register(
        TubeWallPlugin(
            favoritesRootDirectory: appSupportDir.appendingPathComponent("WallTube", isDirectory: true),
            tasteProfileURL: appSupportDir.appendingPathComponent("taste-profile.json"),
            feedSupportDirectory: appSupportDir,
            hasInjectedFavoritesRoot: true
        )
    )
    manager.register(webChannels)
    manager.discoverExternalPlugins()
    return (manager, webChannels)
}

private func runScenaCLI(_ arguments: [String], supportDir: URL) throws -> (status: Int32, stdout: String, stderr: String) {
    let testBundleDir = Bundle(for: BundleLocator.self).bundleURL.deletingLastPathComponent()
    let candidate = testBundleDir.appendingPathComponent("scena")
    let fallback = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/scena")
    let binaryURL = FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : fallback
    try #require(FileManager.default.isExecutableFile(atPath: binaryURL.path), "Expected built scena binary at \(binaryURL.path)")

    let process = Process()
    process.executableURL = binaryURL
    process.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["SCENA_SUPPORT_DIR"] = supportDir.path
    process.environment = env

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    try process.run()
    let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    return (
        status: process.terminationStatus,
        stdout: String(decoding: outData, as: UTF8.self),
        stderr: String(decoding: errData, as: UTF8.self)
    )
}

@Suite("WebChannelCatalogStore CRUD & CLI Tests")
struct PluginManagerCRUDTests {
    @Test("addChannel creates valid manifest under Channels/, auto-enables, persists, handles collision, and rejects invalid input")
    @MainActor
    func addChannelLifecycle() throws {
        let tmp = try makeIsolatedSupportDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let (manager, webChannels) = makeHost(appSupportDir: tmp)
        let store = webChannels.catalogStore

        // Pre-occupy the natural slug folder to confirm collision suffixing (-2).
        let occupiedDir = store.channelsDir.appendingPathComponent("disney", isDirectory: true)
        try FileManager.default.createDirectory(at: occupiedDir, withIntermediateDirectories: true)
        let sentinel = occupiedDir.appendingPathComponent("keep.txt")
        try Data("sentinel".utf8).write(to: sentinel)

        let channel = try store.addChannel(
            name: "Disney+",
            homeURL: "https://www.disneyplus.com/home",
            systemImage: "sparkles.tv",
            allowedHosts: ["cdn.disneyplus.com", "DISNEYPLUS.COM", "  "],
            authHosts: ["auth.disneyplus.com"],
            historyPatterns: ["/video/"],
            summary: "Disney streaming channel"
        )

        #expect(channel.id == "com.scenaplayer.plugin.disney")
        #expect(channel.summary == "Disney streaming channel")
        #expect(channel.descriptor.systemImage == "sparkles.tv")
        #expect(channel.descriptor.allowedHosts == ["disneyplus.com", "cdn.disneyplus.com"])
        #expect(channel.descriptor.authHosts == ["auth.disneyplus.com"])
        #expect(channel.descriptor.historyPatterns == ["/video/"])
        #expect(store.isChannelEnabled(channel.id))
        #expect(store.isRemovableChannel(channel.id))
        #expect(!manager.registeredManifests.contains(where: { $0.id == channel.id }))
        #expect(FileManager.default.fileExists(atPath: sentinel.path))

        let channelDir = try #require(store.directoryURL(for: channel.id))
        #expect(channelDir.lastPathComponent == "disney-2")
        #expect(FileManager.default.fileExists(atPath: channelDir.appendingPathComponent("plugin.json").path))

        // Reload in a fresh host and confirm persistence.
        let (reloadedManager, reloadedWebChannels) = makeHost(appSupportDir: tmp)
        #expect(reloadedWebChannels.catalogStore.isChannelEnabled(channel.id))
        #expect(reloadedWebChannels.catalogStore.isRemovableChannel(channel.id))
        #expect(!reloadedManager.registeredManifests.contains(where: { $0.id == channel.id }))

        let dirCountBeforeRejects = try FileManager.default.contentsOfDirectory(atPath: store.channelsDir.path).count

        // Reject empty name, non-HTTPS URL, and duplicate ID without creating folders.
        #expect(throws: WebChannelCatalogError.invalidChannelName) {
            try store.addChannel(name: "   ", homeURL: "https://example.com")
        }
        #expect(throws: WebChannelCatalogError.invalidHomeURL) {
            try store.addChannel(name: "Bad HTTP", homeURL: "http://example.com")
        }
        #expect(throws: WebChannelCatalogError.invalidHomeURL) {
            try store.addChannel(name: "Bad Scheme", homeURL: "javascript:alert(1)")
        }
        #expect(throws: WebChannelCatalogError.duplicateChannelID("com.scenaplayer.plugin.disney")) {
            try store.addChannel(name: "Disney+", homeURL: "https://www.disneyplus.com")
        }
        #expect(throws: WebChannelCatalogError.duplicateChannelID(WebChannelCatalog.netflixID)) {
            try store.addChannel(name: "Netflix", homeURL: "https://www.netflix.com")
        }

        let dirCountAfterRejects = try FileManager.default.contentsOfDirectory(atPath: store.channelsDir.path).count
        #expect(dirCountAfterRejects == dirCountBeforeRejects)
    }

    @Test("importChannel imports standalone plugin.json and directory with CSS into Channels/, and fails closed without residue")
    @MainActor
    func importChannelValidationAndCleanup() throws {
        let tmp = try makeIsolatedSupportDir()
        let staging = try makeIsolatedSupportDir("scena-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }

        let (_, webChannels) = makeHost(appSupportDir: tmp)
        let store = webChannels.catalogStore

        // 1. Standalone plugin.json import
        let standaloneURL = staging.appendingPathComponent("plugin.json")
        let standaloneJSON = """
        {
          "id": "com.example.plugin.mubi",
          "name": "MUBI",
          "version": "1.2.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://mubi.com/",
            "allowedHosts": ["mubi.com"]
          }
        }
        """
        try Data(standaloneJSON.utf8).write(to: standaloneURL)
        let importedStandalone = try store.importChannel(from: standaloneURL)
        #expect(importedStandalone.id == "com.example.plugin.mubi")
        #expect(store.isChannelEnabled(importedStandalone.id))
        #expect(store.isRemovableChannel(importedStandalone.id))

        // Duplicate import rejected cleanly
        #expect(throws: WebChannelCatalogError.duplicateChannelID("com.example.plugin.mubi")) {
            try store.importChannel(from: standaloneURL)
        }

        // 2. Directory import with optional channel.css
        let bundleDir = staging.appendingPathComponent("criterion-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        try Data("body { background: #101010; }".utf8).write(to: bundleDir.appendingPathComponent("channel.css"))
        let bundleJSON = """
        {
          "id": "com.example.plugin.criterion",
          "name": "Criterion Channel",
          "version": "2.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://www.criterionchannel.com/",
            "allowedHosts": ["criterionchannel.com"],
            "customCSSPath": "channel.css"
          }
        }
        """
        try Data(bundleJSON.utf8).write(to: bundleDir.appendingPathComponent("plugin.json"))
        let importedDir = try store.importChannel(from: bundleDir)
        let installedDir = try #require(store.directoryURL(for: importedDir.id))
        #expect(installedDir.deletingLastPathComponent().standardizedFileURL == store.channelsDir.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("channel.css").path))
        #expect(store.isChannelEnabled(importedDir.id))

        let dirsBeforeInvalid = Set(try FileManager.default.contentsOfDirectory(atPath: store.channelsDir.path))

        // 3. Invalid manifest JSON
        let badJSON = staging.appendingPathComponent("bad.json")
        try Data("{broken".utf8).write(to: badJSON)
        do {
            try store.importChannel(from: badJSON)
            Issue.record("Expected invalidManifestImport for malformed JSON")
        } catch let error as WebChannelCatalogError {
            if case .invalidManifestImport = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 4. Non-HTTPS web channel manifest
        let httpJSON = staging.appendingPathComponent("http.json")
        try Data("""
        {
          "id": "com.example.plugin.insecure",
          "name": "Insecure",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "http://example.com/",
            "allowedHosts": ["example.com"]
          }
        }
        """.utf8).write(to: httpJSON)
        do {
            try store.importChannel(from: httpJSON)
            Issue.record("Expected invalidHomeURL for http:// homeURL")
        } catch let error as WebChannelValidationError {
            if case .invalidHomeURL = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 5. Standalone plugin.json referencing local CSS must fail cleanly
        let missingAssetJSON = staging.appendingPathComponent("missing-asset.json")
        try Data("""
        {
          "id": "com.example.plugin.missingcss",
          "name": "Missing CSS",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.com/",
            "allowedHosts": ["example.com"],
            "customCSSPath": "channel.css"
          }
        }
        """.utf8).write(to: missingAssetJSON)
        do {
            try store.importChannel(from: missingAssetJSON)
            Issue.record("Expected invalidManifestImport for standalone manifest referencing customCSSPath")
        } catch let error as WebChannelCatalogError {
            if case .invalidManifestImport = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 6. Directory manifest with escaping symlink asset fails closed without copying residue
        let outsideCSS = staging.appendingPathComponent("outside.css")
        try Data("body { color: red; }".utf8).write(to: outsideCSS)
        let escapeDir = staging.appendingPathComponent("escape-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: escapeDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: escapeDir.appendingPathComponent("escape.css"),
            withDestinationURL: outsideCSS
        )
        try Data("""
        {
          "id": "com.example.plugin.escape",
          "name": "Escape",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.com/",
            "allowedHosts": ["example.com"],
            "customCSSPath": "escape.css"
          }
        }
        """.utf8).write(to: escapeDir.appendingPathComponent("plugin.json"))
        do {
            try store.importChannel(from: escapeDir)
            Issue.record("Expected assetOutsidePluginDirectory for escaping symlink asset")
        } catch let error as WebChannelValidationError {
            if case .assetOutsidePluginDirectory = error {} else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        let dirsAfterInvalid = Set(try FileManager.default.contentsOfDirectory(atPath: store.channelsDir.path))
        #expect(dirsAfterInvalid == dirsBeforeInvalid)
    }

    @Test("removeChannel deletes safe folder, persists state, and refuses built-in and symlink-escaped channels")
    @MainActor
    func removeChannelSafety() throws {
        let tmp = try makeIsolatedSupportDir()
        let outsideDir = try makeIsolatedSupportDir("scena-outside")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: outsideDir)
        }

        let (_, webChannels) = makeHost(appSupportDir: tmp)
        let store = webChannels.catalogStore
        let added = try store.addChannel(name: "Kanopy", homeURL: "https://www.kanopy.com")
        let addedDir = try #require(store.directoryURL(for: added.id))
        #expect(FileManager.default.fileExists(atPath: addedDir.path))

        // Refuse missing and built-in channels
        #expect(throws: WebChannelCatalogError.channelNotFound("com.example.nope")) {
            try store.removeChannel(id: "com.example.nope")
        }
        #expect(!store.isRemovableChannel(WebChannelCatalog.netflixID))
        #expect(throws: WebChannelCatalogError.notRemovableChannel(WebChannelCatalog.netflixID)) {
            try store.removeChannel(id: WebChannelCatalog.netflixID)
        }

        // Remove legitimate user channel
        try store.removeChannel(id: added.id)
        #expect(!FileManager.default.fileExists(atPath: addedDir.path))
        #expect(store.channel(id: added.id) == nil)

        let (_, reloadedWebChannels) = makeHost(appSupportDir: tmp)
        #expect(reloadedWebChannels.catalogStore.channel(id: added.id) == nil)

        // Symlinked channel directory pointing outside Channels/ must be rejected and left intact
        let outsideManifest = outsideDir.appendingPathComponent("plugin.json")
        try Data("""
        {
          "id": "com.example.plugin.symlinked",
          "name": "Symlinked",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"]
          }
        }
        """.utf8).write(to: outsideManifest)
        let symlinkEntry = store.channelsDir.appendingPathComponent("symlinked-escape")
        try FileManager.default.createSymbolicLink(at: symlinkEntry, withDestinationURL: outsideDir)

        store.reload()
        #expect(store.channel(id: "com.example.plugin.symlinked") != nil)
        #expect(!store.isRemovableChannel("com.example.plugin.symlinked"))
        #expect(throws: WebChannelCatalogError.unsafeChannelPath("com.example.plugin.symlinked")) {
            try store.removeChannel(id: "com.example.plugin.symlinked")
        }
        #expect(FileManager.default.fileExists(atPath: outsideManifest.path))
    }

    @Test("reload discovers newly added folders, updates edited manifests, drops deleted folders, and keeps built-ins")
    @MainActor
    func reloadChannelsLive() throws {
        let tmp = try makeIsolatedSupportDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let (_, webChannels) = makeHost(appSupportDir: tmp)
        let store = webChannels.catalogStore

        // Add a broken folder and reload -> surfaces channel.* error
        let brokenDir = store.channelsDir.appendingPathComponent("broken-live", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        try Data("{invalid".utf8).write(to: brokenDir.appendingPathComponent("plugin.json"))
        store.reload()
        #expect(store.channelErrors["channel.broken-live"] != nil)

        // Remove broken folder and add a valid channel folder on disk
        try FileManager.default.removeItem(at: brokenDir)
        let liveDir = store.channelsDir.appendingPathComponent("tubi-live", isDirectory: true)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        let liveManifest = liveDir.appendingPathComponent("plugin.json")
        try Data("""
        {
          "id": "com.example.plugin.tubi",
          "name": "Tubi",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://tubitv.com/",
            "allowedHosts": ["tubitv.com"]
          }
        }
        """.utf8).write(to: liveManifest)

        store.reload()
        #expect(store.channelErrors["channel.broken-live"] == nil)
        #expect(store.isChannelEnabled("com.example.plugin.tubi"))
        #expect(store.channel(id: WebChannelCatalog.netflixID) != nil)

        // Edit manifest on disk and reload -> picks up updated name
        try Data("""
        {
          "id": "com.example.plugin.tubi",
          "name": "Tubi Free TV",
          "version": "1.1.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://tubitv.com/",
            "allowedHosts": ["tubitv.com"]
          }
        }
        """.utf8).write(to: liveManifest)
        store.reload()
        #expect(store.channel(id: "com.example.plugin.tubi")?.name == "Tubi Free TV")

        // Delete folder manually and reload -> dropped cleanly
        try FileManager.default.removeItem(at: liveDir)
        store.reload()
        #expect(store.channel(id: "com.example.plugin.tubi") == nil)
        #expect(store.isChannelEnabled(WebChannelCatalog.netflixID))
    }

    @Test("AppModel.removeExternalPlugin releases session, falls back cleanly, and preserves built-ins")
    @MainActor
    func appModelRemovalAndFallback() throws {
        let tmp = try makeIsolatedSupportDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-appmodel-crud-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let app = AppModel(arguments: [], appSupportDir: tmp, userDefaults: defaults)
        let added = try app.addExternalWebChannel(name: "Pluto TV", homeURL: "https://pluto.tv")
        app.selectWebChannel(pluginID: added.id)
        #expect(app.workspaceMode == .webChannel(pluginID: added.id))

        // webChannelDescriptor still resolves when channel is temporarily disabled
        app.setPluginEnabled(added.id, enabled: false)
        #expect(app.webChannelDescriptor(for: added.id)?.name == "Pluto TV")
        app.setPluginEnabled(added.id, enabled: true)
        app.selectWebChannel(pluginID: added.id)

        // Built-in removal throws without changing active workspaceMode
        #expect(throws: WebChannelCatalogError.notRemovableChannel(WebChannelCatalog.netflixID)) {
            try app.removeExternalPlugin(id: WebChannelCatalog.netflixID)
        }
        #expect(app.workspaceMode == .webChannel(pluginID: added.id))

        // Remove active external channel -> falls back to Library cleanly
        try app.removeExternalPlugin(id: added.id)
        #expect(app.workspaceMode == .library)
        #expect(app.selectedSidebarID == LibraryPlugin.allVideosSidebarID)
        #expect(app.webChannelDescriptor(for: added.id) == nil)
    }

    @Test("CLI --add-channel and --remove-plugin round-trip cleanly against isolated SCENA_SUPPORT_DIR")
    func cliAddAndRemoveRoundTrip() throws {
        let tmp = try makeIsolatedSupportDir("scena-cli")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let addResult = try runScenaCLI(
            [
                "--add-channel", "Plex Live", "https://watch.plex.tv",
                "--icon", "tv",
                "--hosts", "plex.tv,cdn.plex.tv",
                "--auth-hosts", "accounts.plex.tv",
                "--history", "/watch/",
                "--json"
            ],
            supportDir: tmp
        )
        #expect(addResult.status == 0, "stderr: \(addResult.stderr)")
        let addedRecord = try JSONDecoder().decode(ChannelSummaryRecord.self, from: Data(addResult.stdout.utf8))
        #expect(addedRecord.id == "com.scenaplayer.plugin.plexlive")
        #expect(addedRecord.name == "Plex Live")
        #expect(addedRecord.enabled == true)
        #expect(addedRecord.removable == true)

        // Verify --plugins lists capability plugins ONLY (NOT per-site Plex Live)
        let listPluginsResult = try runScenaCLI(["--plugins", "--json"], supportDir: tmp)
        #expect(listPluginsResult.status == 0)
        let listedPlugins = try JSONDecoder().decode([PluginSummaryRecord].self, from: Data(listPluginsResult.stdout.utf8))
        #expect(!listedPlugins.contains(where: { $0.id == addedRecord.id }))
        #expect(listedPlugins.contains(where: { $0.id == WebChannelsPlugin.pluginID }))

        // Verify 'channel list --json' lists Plex Live
        let listChannelsResult = try runScenaCLI(["channel", "list", "--json"], supportDir: tmp)
        #expect(listChannelsResult.status == 0)
        let listedChannels = try JSONDecoder().decode([ChannelSummaryRecord].self, from: Data(listChannelsResult.stdout.utf8))
        #expect(listedChannels.contains(where: { $0.id == addedRecord.id }))

        // Verify --remove-plugin removes it
        let removeResult = try runScenaCLI(["--remove-plugin", addedRecord.id, "--json"], supportDir: tmp)
        #expect(removeResult.status == 0, "stderr: \(removeResult.stderr)")
        struct RemovedJSON: Decodable {
            let id: String
            let removed: Bool
        }
        let removedPayload = try JSONDecoder().decode(RemovedJSON.self, from: Data(removeResult.stdout.utf8))
        #expect(removedPayload.id == addedRecord.id)
        #expect(removedPayload.removed == true)

        // Verify 'channel list --json' no longer lists it
        let afterRemove = try runScenaCLI(["channel", "list", "--json"], supportDir: tmp)
        #expect(afterRemove.status == 0)
        let remaining = try JSONDecoder().decode([ChannelSummaryRecord].self, from: Data(afterRemove.stdout.utf8))
        #expect(!remaining.contains(where: { $0.id == addedRecord.id }))

        // Verify --remove-plugin rejects built-in channel
        let builtInFail = try runScenaCLI(["--remove-plugin", WebChannelCatalog.netflixID], supportDir: tmp)
        #expect(builtInFail.status != 0)
    }
}
