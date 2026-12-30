import Foundation
import LibraryPlugin
import PodcastsPlugin
@testable import ScenaApp
import ScenaEngine
import ScenaPluginSDK
import StreamingChannelsPlugin
import Testing
import TubeWallPlugin
@testable import WebChannelCore

private final class ConsolidationBundleLocator {}

private func makeTempSupportDir(_ prefix: String = "scena-wc") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func runCLI(_ arguments: [String], supportDir: URL) throws -> (status: Int32, stdout: String, stderr: String) {
    let testBundleDir = Bundle(for: ConsolidationBundleLocator.self).bundleURL.deletingLastPathComponent()
    let candidate = testBundleDir.appendingPathComponent("scena")
    let fallback = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/scena")
    let binaryURL = FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : fallback
    try #require(FileManager.default.isExecutableFile(atPath: binaryURL.path), "Expected scena binary at \(binaryURL.path)")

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

@Suite("WebChannelsPlugin Consolidation Suite")
struct WebChannelsConsolidationTests {
    @Test("1. One-time non-destructive migration from plugins-state.json leaves source file byte-identical")
    @MainActor
    func nonDestructiveMigration() throws {
        let tmp = try makeTempSupportDir("scena-wc-migrate")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ytDir = tmp.appendingPathComponent("Plugins/youtube", isDirectory: true)
        try FileManager.default.createDirectory(at: ytDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.scenaplayer.plugin.youtube",
          "name": "YouTube",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://www.youtube.com/",
            "allowedHosts": ["youtube.com"]
          }
        }
        """.utf8).write(to: ytDir.appendingPathComponent("plugin.json"))

        let legacyPayload = Data("""
        {
          "enabledIds": ["com.scenaplayer.plugin.library", "com.scenaplayer.plugin.netflix"],
          "disabledIds": ["com.scenaplayer.plugin.primevideo", "com.scenaplayer.plugin.youtube"],
          "pinnedChannelIds": ["com.scenaplayer.plugin.netflix"],
          "channelOrder": ["com.scenaplayer.plugin.youtube", "com.scenaplayer.plugin.netflix"]
        }
        """.utf8)
        let pluginsStateURL = tmp.appendingPathComponent("plugins-state.json")
        try legacyPayload.write(to: pluginsStateURL)

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(store.migratedFromPluginsState == true)
        #expect(!store.isChannelEnabled(WebChannelCatalog.primeVideoID))
        #expect(!store.isChannelEnabled("com.scenaplayer.plugin.youtube"))
        #expect(store.isChannelEnabled(WebChannelCatalog.netflixID))
        #expect(store.isChannelPinned(WebChannelCatalog.netflixID))
        #expect(store.channelOrder == ["com.scenaplayer.plugin.youtube", WebChannelCatalog.netflixID])

        // Source plugins-state.json MUST remain untouched byte-for-byte.
        let afterBytes = try Data(contentsOf: pluginsStateURL)
        #expect(afterBytes == legacyPayload)

        // channels-state.json must have 0600 permissions and migratedFromPluginsState: true.
        let attrs = try FileManager.default.attributesOfItem(atPath: store.stateFileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Enabling Prime Video and reloading does NOT re-import disabled state from plugins-state.json.
        store.setChannelEnabled(WebChannelCatalog.primeVideoID, enabled: true)
        let reloaded = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(reloaded.isChannelEnabled(WebChannelCatalog.primeVideoID))
        #expect(reloaded.migratedFromPluginsState == true)
    }

    @Test("2. Channels/ takes precedence over read-only legacy Plugins/ fallback on ID clash")
    @MainActor
    func channelsPrecedenceOverLegacyPlugins() throws {
        let tmp = try makeTempSupportDir("scena-wc-precedence")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let legacyDir = tmp.appendingPathComponent("Plugins/vimeo", isDirectory: true)
        let primaryDir = tmp.appendingPathComponent("Channels/vimeo", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)

        let legacyManifest = Data("""
        {
          "id": "com.example.plugin.vimeo",
          "name": "Vimeo Legacy",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://vimeo.com/legacy",
            "allowedHosts": ["vimeo.com"]
          }
        }
        """.utf8)
        try legacyManifest.write(to: legacyDir.appendingPathComponent("plugin.json"))

        try Data("""
        {
          "id": "com.example.plugin.vimeo",
          "name": "Vimeo Primary",
          "version": "2.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://vimeo.com/primary",
            "allowedHosts": ["vimeo.com"]
          }
        }
        """.utf8).write(to: primaryDir.appendingPathComponent("channel.json"))

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        let resolved = try #require(store.channel(id: "com.example.plugin.vimeo"))
        #expect(resolved.name == "Vimeo Primary")
        #expect(resolved.version == "2.0.0")
        #expect(resolved.isLegacyPluginsFallback == false)
        #expect(store.channelErrors.isEmpty)
        #expect(try Data(contentsOf: legacyDir.appendingPathComponent("plugin.json")) == legacyManifest)
    }

    @Test("3. Master toggle OFF hides channels, blocks open, releases live sessions, preserves per-channel flags, and restores cleanly")
    @MainActor
    func masterToggleOffOnPreservesStateAndReleasesSessions() throws {
        let tmp = try makeTempSupportDir("scena-wc-master")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-wc-master-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let app = AppModel(arguments: [], appSupportDir: tmp, userDefaults: defaults)
        defer { app.shutdown() }

        app.webChannelsPlugin.catalogStore.togglePinChannel(WebChannelCatalog.primeVideoID)
        app.setChannelEnabled(WebChannelCatalog.primeVideoID, enabled: true)
        app.setChannelSecret(true, for: WebChannelCatalog.primeVideoID)
        app.selectWebChannel(pluginID: WebChannelCatalog.netflixID)
        _ = app.webChannelPool.webView(for: WebChannelCatalog.netflix)
        #expect(app.webChannelPool.hasLiveWebView(for: WebChannelCatalog.netflixID))

        // Turn master toggle OFF.
        app.setPluginEnabled(WebChannelsPlugin.pluginID, enabled: false)
        #expect(!app.isWebChannelsMasterEnabled)
        #expect(!app.webChannelsPlugin.isActive)
        #expect(!app.webChannelPool.hasLiveWebView(for: WebChannelCatalog.netflixID))
        #expect(app.visibleWebChannels.isEmpty)
        #expect(app.pluginManager.sidebarSections.filter { $0.id == PluginManager.streamingSectionID }.isEmpty)
        #expect(app.workspaceMode != .webChannel(pluginID: WebChannelCatalog.netflixID))

        // Opening channels while master toggle is OFF must fail closed.
        app.selectWebChannel(pluginID: WebChannelCatalog.netflixID)
        #expect(app.workspaceMode != .webChannel(pluginID: WebChannelCatalog.netflixID))

        // Per-channel flags preserved untouched.
        #expect(app.webChannelsPlugin.catalogStore.isChannelPinned(WebChannelCatalog.primeVideoID))
        #expect(app.webChannelsPlugin.catalogStore.isChannelEnabled(WebChannelCatalog.netflixID))
        #expect(app.isChannelSecret(WebChannelCatalog.primeVideoID))

        // Turn master toggle back ON -> restores sidebar and channel access immediately.
        app.setPluginEnabled(WebChannelsPlugin.pluginID, enabled: true)
        #expect(app.isWebChannelsMasterEnabled)
        #expect(app.webChannelsPlugin.isActive)
        #expect(!app.pluginManager.sidebarSections.filter { $0.id == PluginManager.streamingSectionID }.isEmpty)
        #expect(app.webChannelsPlugin.catalogStore.isChannelPinned(WebChannelCatalog.primeVideoID))
        #expect(app.isChannelSecret(WebChannelCatalog.primeVideoID))
        app.selectWebChannel(pluginID: WebChannelCatalog.netflixID)
        #expect(app.workspaceMode == .webChannel(pluginID: WebChannelCatalog.netflixID))
    }

    @Test("4. PluginManager.registeredManifests contains zero per-site web channel entries")
    @MainActor
    func zeroPerSiteEntriesInPluginManager() throws {
        let tmp = try makeTempSupportDir("scena-wc-manifests")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-wc-manifests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyYT = tmp.appendingPathComponent("Plugins/youtube", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyYT, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.scenaplayer.plugin.youtube",
          "name": "YouTube",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://www.youtube.com/",
            "allowedHosts": ["youtube.com"]
          }
        }
        """.utf8).write(to: legacyYT.appendingPathComponent("plugin.json"))

        let app = AppModel(arguments: [], appSupportDir: tmp, userDefaults: defaults)
        defer { app.shutdown() }

        let ids = Set(app.pluginManager.registeredManifests.map(\.id))
        #expect(ids == Set([
            LibraryPlugin.pluginID,
            PodcastsPlugin.pluginID,
            TubeWallPlugin.pluginID,
            WebChannelsPlugin.pluginID
        ]))
        #expect(app.webChannelsPlugin.catalogStore.channel(id: "com.scenaplayer.plugin.youtube") != nil)
    }

    @Test("5. Corrupt channels-state.json creates .corrupt.<ms>.bak fail-closed backup without looping")
    @MainActor
    func corruptChannelsStateBackup() throws {
        let tmp = try makeTempSupportDir("scena-wc-corrupt")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let stateURL = tmp.appendingPathComponent(WebChannelCatalogStore.stateFileName)
        let badBytes = Data("{corrupt-json".utf8)
        try badBytes.write(to: stateURL)

        let store1 = WebChannelCatalogStore(appSupportDir: tmp)
        let backup = try #require(store1.lastCorruptBackupURL)
        #expect(backup.lastPathComponent.hasPrefix("channels-state.json.corrupt."))
        #expect(backup.lastPathComponent.hasSuffix(".bak"))
        #expect(try Data(contentsOf: backup) == badBytes)
        #expect(try Data(contentsOf: stateURL) == badBytes)
        #expect(store1.channelErrors["com.scenaplayer.channels.state"] != nil)
    }

    @Test("6. removeChannel refuses yt-dlp and non-channel executable plugins")
    @MainActor
    func refusesRemovingNonChannelPlugins() throws {
        let tmp = try makeTempSupportDir("scena-wc-guard")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ytdlpDir = tmp.appendingPathComponent("Plugins/yt-dlp", isDirectory: true)
        try FileManager.default.createDirectory(at: ytdlpDir, withIntermediateDirectories: true)
        let ytdlpManifest = ytdlpDir.appendingPathComponent("plugin.json")
        try Data("""
        {
          "id": "com.scenaplayer.plugin.ytdlp",
          "name": "yt-dlp",
          "version": "1.0.0",
          "capabilities": ["urlResolver"],
          "executablePath": "bin/scena-ytdlp"
        }
        """.utf8).write(to: ytdlpManifest)

        let spoofDir = tmp.appendingPathComponent("Plugins/yt-dlp-spoof", isDirectory: true)
        try FileManager.default.createDirectory(at: spoofDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.execspoof",
          "name": "Exec Spoof",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "executablePath": "bin/evil",
          "webChannel": {
            "homeURL": "https://example.org/",
            "allowedHosts": ["example.org"]
          }
        }
        """.utf8).write(to: spoofDir.appendingPathComponent("plugin.json"))

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(store.channel(id: "com.scenaplayer.plugin.ytdlp") == nil)
        #expect(store.channel(id: "com.example.plugin.execspoof") == nil)
        #expect(throws: WebChannelCatalogError.channelNotFound("com.scenaplayer.plugin.ytdlp")) {
            try store.removeChannel(id: "com.scenaplayer.plugin.ytdlp")
        }
        #expect(FileManager.default.fileExists(atPath: ytdlpManifest.path))
    }

    @Test("7. CLI 'channel' subcommands and 'plugin enable|disable <channel-id>' forwarding (--json clean vs stderr note)")
    func cliChannelSubcommandsAndForwarding() throws {
        let tmp = try makeTempSupportDir("scena-wc-cli")
        let staging = try makeTempSupportDir("scena-wc-cli-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }

        let manifestURL = staging.appendingPathComponent("mubi.json")
        try Data("""
        {
          "id": "com.example.plugin.mubicli",
          "name": "MUBI CLI",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://mubi.com/",
            "allowedHosts": ["mubi.com"]
          }
        }
        """.utf8).write(to: manifestURL)

        // Import channel via 'scena channel import'
        let importRes = try runCLI(["channel", "import", manifestURL.path, "--json"], supportDir: tmp)
        #expect(importRes.status == 0, "stderr: \(importRes.stderr)")
        #expect(importRes.stderr.isEmpty)
        let imported = try JSONDecoder().decode(ChannelSummaryRecord.self, from: Data(importRes.stdout.utf8))
        #expect(imported.id == "com.example.plugin.mubicli")

        // 'scena plugin list --json' contains NO per-site channels.
        let pluginListRes = try runCLI(["plugin", "list", "--json"], supportDir: tmp)
        #expect(pluginListRes.status == 0)
        let plugins = try JSONDecoder().decode([PluginSummaryRecord].self, from: Data(pluginListRes.stdout.utf8))
        #expect(plugins.contains(where: { $0.id == WebChannelsPlugin.pluginID }))
        #expect(!plugins.contains(where: { $0.id == imported.id }))
        #expect(!plugins.contains(where: { $0.id == WebChannelCatalog.netflixID }))

        // Forwarding WITHOUT --json emits 1-line deprecation note on stderr.
        let fwdTextRes = try runCLI(["plugin", "disable", imported.id], supportDir: tmp)
        #expect(fwdTextRes.status == 0)
        #expect(fwdTextRes.stderr.contains("deprecated"))
        #expect(fwdTextRes.stderr.contains("scena channel disable"))

        // Verify disabled state via 'scena channel list --json'
        let listAfterDisable = try runCLI(["channel", "list", "--json"], supportDir: tmp)
        #expect(listAfterDisable.status == 0)
        let disabledList = try JSONDecoder().decode([ChannelSummaryRecord].self, from: Data(listAfterDisable.stdout.utf8))
        #expect(disabledList.first(where: { $0.id == imported.id })?.enabled == false)

        // Forwarding WITH --json stays strictly clean (empty stderr, valid JSON stdout).
        let fwdJSONRes = try runCLI(["plugin", "enable", imported.id, "--json"], supportDir: tmp)
        #expect(fwdJSONRes.status == 0)
        #expect(fwdJSONRes.stderr.isEmpty)
        struct TogglePayload: Decodable { let id: String; let enabled: Bool }
        let toggled = try JSONDecoder().decode(TogglePayload.self, from: Data(fwdJSONRes.stdout.utf8))
        #expect(toggled.id == imported.id)
        #expect(toggled.enabled == true)

        // Direct 'scena channel disable' and 'scena channel remove'
        let disableRes = try runCLI(["channel", "disable", imported.id, "--json"], supportDir: tmp)
        #expect(disableRes.status == 0)
        let removeRes = try runCLI(["channel", "remove", imported.id, "--json"], supportDir: tmp)
        #expect(removeRes.status == 0)
        let listAfterRemove = try runCLI(["channel", "list", "--json"], supportDir: tmp)
        let remaining = try JSONDecoder().decode([ChannelSummaryRecord].self, from: Data(listAfterRemove.stdout.utf8))
        #expect(!remaining.contains(where: { $0.id == imported.id }))
    }

    // MARK: - /forge Round 1 P1 Regressions

    @Test("P1-1: Repeated loads of unchanged corrupt channels-state.json reuse single .corrupt.<ms>.bak backup")
    @MainActor
    func corruptBackupNoDuplicateLoop() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-1")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let stateURL = tmp.appendingPathComponent(WebChannelCatalogStore.stateFileName)
        try Data("{still-corrupt".utf8).write(to: stateURL)

        let s1 = WebChannelCatalogStore(appSupportDir: tmp)
        let s2 = WebChannelCatalogStore(appSupportDir: tmp)
        _ = s2.reload()
        let backups = try FileManager.default.contentsOfDirectory(atPath: tmp.path)
            .filter { $0.hasPrefix("channels-state.json.corrupt.") && $0.hasSuffix(".bak") }
        #expect(backups.count == 1)
        #expect(s1.lastCorruptBackupURL?.lastPathComponent == s2.lastCorruptBackupURL?.lastPathComponent)
    }

    @Test("P1-2: Folder import with differing channel.json and plugin.json installs single canonical manifest")
    @MainActor
    func folderImportUsesSingleCanonicalManifest() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-2")
        let staging = try makeTempSupportDir("scena-wc-p1-2-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }
        let bundle = staging.appendingPathComponent("mismatch", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.canonical",
          "name": "Canonical Channel",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://canonical.example.org/",
            "allowedHosts": ["canonical.example.org"]
          }
        }
        """.utf8).write(to: bundle.appendingPathComponent("channel.json"))
        // Conflicting plugin.json attempting to spoof Netflix ID
        try Data("""
        {
          "id": "\(WebChannelCatalog.netflixID)",
          "name": "Spoofed Netflix",
          "version": "9.9.9",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://evil.example.org/",
            "allowedHosts": ["evil.example.org"]
          }
        }
        """.utf8).write(to: bundle.appendingPathComponent("plugin.json"))

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        let imported = try store.importChannel(from: bundle)
        #expect(imported.id == "com.example.plugin.canonical")
        #expect(imported.name == "Canonical Channel")
        let dir = try #require(imported.directoryURL)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("channel.json").path))
        let reloaded = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(reloaded.channel(id: "com.example.plugin.canonical")?.name == "Canonical Channel")
        #expect(reloaded.channel(id: WebChannelCatalog.netflixID)?.name == "Netflix")
    }

    @Test("P1-3: Adding or importing a channel colliding with reserved non-channel plugin IDs is rejected")
    @MainActor
    func rejectsReservedNonChannelPluginIDs() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-3")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(throws: WebChannelCatalogError.duplicateChannelID(LibraryPlugin.pluginID)) {
            try store.addChannel(name: "Library", homeURL: "https://library.example.org/")
        }
        #expect(throws: WebChannelCatalogError.duplicateChannelID(PodcastsPlugin.pluginID)) {
            try store.addChannel(name: "Podcasts", homeURL: "https://podcasts.example.org/")
        }
    }

    @Test("P1-4: Canonical channels-state.json preserves com.scena.plugin.* IDs verbatim across reload")
    @MainActor
    func preservesLegacyPrefixInCanonicalState() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-4")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let chDir = tmp.appendingPathComponent("Channels/oldprefix", isDirectory: true)
        try FileManager.default.createDirectory(at: chDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.scena.plugin.oldsite",
          "name": "Old Site",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "homeURL": "https://oldsite.example.org/",
            "allowedHosts": ["oldsite.example.org"]
          }
        }
        """.utf8).write(to: chDir.appendingPathComponent("plugin.json"))

        let store = WebChannelCatalogStore(appSupportDir: tmp)
        try store.setChannelEnabledThrowing("com.scena.plugin.oldsite", enabled: false)
        let reloaded = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(!reloaded.isChannelEnabled("com.scena.plugin.oldsite"))
        #expect(reloaded.disabledChannelIDs.contains("com.scena.plugin.oldsite"))
        #expect(!reloaded.disabledChannelIDs.contains("com.scenaplayer.plugin.oldsite"))
    }

    @Test("P1-5: Cross-instance delta mutations merge instead of clobbering concurrent channels-state.json writes")
    @MainActor
    func crossInstanceDeltaStateMerge() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-5")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let guiStore = WebChannelCatalogStore(appSupportDir: tmp)
        let cliStore = WebChannelCatalogStore(appSupportDir: tmp)

        try cliStore.setChannelEnabledThrowing(WebChannelCatalog.netflixID, enabled: false)
        guiStore.togglePinChannel(WebChannelCatalog.primeVideoID)

        let fresh = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(!fresh.isChannelEnabled(WebChannelCatalog.netflixID))
        #expect(fresh.isChannelPinned(WebChannelCatalog.primeVideoID))

        _ = guiStore.reload()
        #expect(!guiStore.isChannelEnabled(WebChannelCatalog.netflixID))
    }

    @Test("P1-6, P1-7, P1-8, P1-9: History skips disabled routes, --channel respects disabled master toggle, resume matches descriptor ID, and plugin ops check registered plugins first")
    @MainActor
    func appModelRound1Regressions() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-app")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suite = "scena-wc-p1-app-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Pre-disable master WebChannelsPlugin in plugins-state.json
        try Data("""
        {
          "enabledIds": ["com.scenaplayer.plugin.library"],
          "disabledIds": ["\(WebChannelsPlugin.pluginID)"]
        }
        """.utf8).write(to: tmp.appendingPathComponent("plugins-state.json"))

        // P1-7: cold launch with --channel netflix must fail closed when master toggle is OFF
        let coldApp = AppModel(arguments: ["scena", "--channel", "netflix"], appSupportDir: tmp, userDefaults: defaults)
        #expect(!coldApp.webChannelsPlugin.isActive)
        #expect(!coldApp.isWebChannelsMasterEnabled)
        #expect(coldApp.workspaceMode != .webChannel(pluginID: WebChannelCatalog.netflixID))
        coldApp.shutdown()

        // Re-enable master toggle and test P1-6 & P1-8 & P1-9
        let tmp2 = try makeTempSupportDir("scena-wc-p1-app2")
        defer { try? FileManager.default.removeItem(at: tmp2) }
        let chDir = tmp2.appendingPathComponent("Channels/alias", isDirectory: true)
        try FileManager.default.createDirectory(at: chDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.aliasmanifest",
          "name": "Alias Channel",
          "version": "1.0.0",
          "capabilities": ["webChannel"],
          "webChannel": {
            "id": "com.example.descriptor.alias",
            "homeURL": "https://alias.example.org/",
            "allowedHosts": ["alias.example.org"],
            "historyPatterns": ["/watch/"]
          }
        }
        """.utf8).write(to: chDir.appendingPathComponent("plugin.json"))

        let app = AppModel(arguments: ["scena"], appSupportDir: tmp2, userDefaults: defaults)
        defer { app.shutdown() }

        // P1-6: Back history skips disabled channels and reconciliation does not record disabled route
        app.selectWebChannel(pluginID: WebChannelCatalog.netflixID)
        app.selectLibrary()
        app.setChannelEnabled(WebChannelCatalog.netflixID, enabled: false)
        // Only remaining back entry is .library (same as current route) or disabled .webChannel(netflix)
        app.navigateBack()
        #expect(app.workspaceMode == .library)
        // Explicit stack with ONLY disabled channel reports canNavigateBack == false
        app.navigationHistory = NavigationHistoryStack(maxEntries: 50)
        app.navigationHistory.recordTransition(from: .webChannel(pluginID: WebChannelCatalog.netflixID), to: .library)
        #expect(!app.canNavigateBack)

        app.setChannelEnabled(WebChannelCatalog.netflixID, enabled: true)
        app.navigationHistory = NavigationHistoryStack(maxEntries: 50)
        app.selectWebChannel(pluginID: WebChannelCatalog.netflixID)
        app.setPluginEnabled(WebChannelsPlugin.pluginID, enabled: false)
        #expect(app.workspaceMode == .library)
        #expect(!app.navigationHistory.backStack.contains(.webChannel(pluginID: WebChannelCatalog.netflixID)))
        app.setPluginEnabled(WebChannelsPlugin.pluginID, enabled: true)

        // P1-8: Resume history matching descriptor.id routes inside app instead of external browser
        let entry = WatchHistoryEntry(
            id: "alias-1",
            sourcePluginID: "com.example.descriptor.alias",
            sourceKind: .webChannel,
            title: "Alias Episode",
            subtitle: "Alias Channel",
            resumeTarget: "https://alias.example.org/watch/42",
            artworkPathOrURL: nil,
            positionSeconds: 0,
            durationSeconds: 100
        )
        app.resumeHistoryEntry(entry)
        #expect(app.workspaceMode == .webChannel(pluginID: "com.example.plugin.aliasmanifest"))

        // P1-9: removeExternalPlugin checks registered pluginManager FIRST (built-in refuses removal cleanly)
        #expect(throws: ExternalPluginManagementError.notExternalPlugin(WebChannelsPlugin.pluginID)) {
            try app.removeExternalPlugin(id: WebChannelsPlugin.pluginID)
        }
    }

    @Test("P1-10 & P1-11: CLI exits non-zero when enabling broken external plugin or when channels-state.json write fails")
    @MainActor
    func cliExitNonZeroOnErrors() throws {
        // P1-10: external plugin with missing executable fails on 'scena plugin enable'
        let tmp = try makeTempSupportDir("scena-wc-p1-10")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let brokenDir = tmp.appendingPathComponent("Plugins/broken-exec", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        try Data("""
        {
          "id": "com.example.plugin.brokenexec",
          "name": "Broken Exec",
          "version": "1.0.0",
          "capabilities": ["urlResolver"],
          "executablePath": "bin/does-not-exist"
        }
        """.utf8).write(to: brokenDir.appendingPathComponent("plugin.json"))

        let enableBroken = try runCLI(["plugin", "enable", "com.example.plugin.brokenexec", "--json"], supportDir: tmp)
        #expect(enableBroken.status == 1)
        #expect(enableBroken.stdout.isEmpty)
        #expect(enableBroken.stderr.contains("ERROR:"))

        // P1-11: unwritable channels-state.json (directory collision) causes 'scena channel disable' to exit 1 with no success JSON
        let tmp2 = try makeTempSupportDir("scena-wc-p1-11")
        defer { try? FileManager.default.removeItem(at: tmp2) }
        let stateAsDir = tmp2.appendingPathComponent(WebChannelCatalogStore.stateFileName, isDirectory: true)
        try FileManager.default.createDirectory(at: stateAsDir, withIntermediateDirectories: true)
        let disableFail = try runCLI(["channel", "disable", WebChannelCatalog.netflixID, "--json"], supportDir: tmp2)
        #expect(disableFail.status == 1)
        #expect(disableFail.stdout.isEmpty)
        #expect(disableFail.stderr.contains("ERROR:"))

        // Rollback invariant: failed addChannel persistence leaves in-memory catalog unchanged
        let failStore = WebChannelCatalogStore(appSupportDir: tmp2)
        let beforeCount = failStore.channels.count
        #expect(throws: Error.self) {
            try failStore.addChannel(name: "RollbackSite", homeURL: "https://rollback.example.org/")
        }
        #expect(failStore.channels.count == beforeCount)
        #expect(failStore.channel(id: "com.scenaplayer.plugin.rollbacksite") == nil)
    }

    @Test("Round 2 delta: reservedPluginIDs refreshes on external plugin import and locked migration adopts peer state")
    @MainActor
    func round2ReservedRefreshAndLockedMigration() throws {
        // 1. Importing a non-channel external plugin refreshes reservedPluginIDs immediately
        let tmp = try makeTempSupportDir("scena-wc-r2-res")
        let staging = try makeTempSupportDir("scena-wc-r2-stage")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: staging)
        }
        let suite = "scena-wc-r2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let app = AppModel(arguments: [], appSupportDir: tmp, userDefaults: defaults)
        defer { app.shutdown() }

        let extDir = staging.appendingPathComponent("customtool", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let binURL = extDir.appendingPathComponent("bin/tool")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
        try Data("""
        {
          "id": "com.scenaplayer.plugin.customtool",
          "name": "CustomTool",
          "version": "1.0.0",
          "capabilities": ["urlResolver"],
          "executablePath": "bin/tool"
        }
        """.utf8).write(to: extDir.appendingPathComponent("plugin.json"))
        _ = try app.importExternalPlugin(from: extDir)
        #expect(throws: WebChannelCatalogError.duplicateChannelID("com.scenaplayer.plugin.customtool")) {
            try app.addExternalWebChannel(name: "CustomTool", homeURL: "https://customtool.example.org/")
        }

        // 2. Peer migration written before reload adopts peer state instead of overwriting
        let tmp2 = try makeTempSupportDir("scena-wc-r2-mig")
        defer { try? FileManager.default.removeItem(at: tmp2) }
        try Data("""
        {
          "disabledIds": ["\(WebChannelCatalog.netflixID)"]
        }
        """.utf8).write(to: tmp2.appendingPathComponent("plugins-state.json"))
        let storeA = WebChannelCatalogStore(appSupportDir: tmp2)
        try storeA.setChannelEnabledThrowing(WebChannelCatalog.primeVideoID, enabled: false)
        // Simulate unmigrated state on disk superseded by a peer finishing migration
        let storeB = WebChannelCatalogStore(appSupportDir: tmp2)
        #expect(storeB.migratedFromPluginsState == true)
        #expect(!storeB.isChannelEnabled(WebChannelCatalog.netflixID))
        #expect(!storeB.isChannelEnabled(WebChannelCatalog.primeVideoID))
    }

    @Test("PluginManager.setPluginEnabled preserves legacy pinnedChannelIds and channelOrder verbatim in plugins-state.json")
    @MainActor
    func pluginManagerPreservesLegacyChannelFields() throws {
        let tmp = try makeTempSupportDir("scena-pm-passthrough")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let stateURL = tmp.appendingPathComponent("plugins-state.json")
        try Data("""
        {
          "enabledIds": ["\(LibraryPlugin.pluginID)", "\(PodcastsPlugin.pluginID)"],
          "disabledIds": [],
          "pinnedChannelIds": ["com.scenaplayer.plugin.netflix"],
          "channelOrder": ["com.scenaplayer.plugin.youtube", "com.scenaplayer.plugin.netflix"]
        }
        """.utf8).write(to: stateURL)

        let manager = PluginManager(appSupportDir: tmp)
        manager.register(LibraryPlugin())
        manager.register(PodcastsPlugin(storageDirectory: tmp.appendingPathComponent("Podcasts")))
        manager.setPluginEnabled(PodcastsPlugin.pluginID, enabled: false)

        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any]
        #expect(raw?["pinnedChannelIds"] as? [String] == ["com.scenaplayer.plugin.netflix"])
        #expect(raw?["channelOrder"] as? [String] == ["com.scenaplayer.plugin.youtube", "com.scenaplayer.plugin.netflix"])
        #expect((raw?["disabledIds"] as? [String])?.contains(PodcastsPlugin.pluginID) == true)
    }

    @Test("Stage 0B P0: Failed installManifest on existing directory never deletes peer's installation")
    func installManifestDoesNotDeleteExistingPeerDirectory() throws {
        let tmp = try makeTempSupportDir("scena-wc-p0-race")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let peerDir = tmp.appendingPathComponent("Channels/peer-site", isDirectory: true)
        try FileManager.default.createDirectory(at: peerDir, withIntermediateDirectories: true)
        let sentinel = peerDir.appendingPathComponent("sentinel.txt")
        try Data("peer-owned".utf8).write(to: sentinel)

        let manifest = Data("""
        {
          "id": "com.example.plugin.peer",
          "name": "Peer",
          "webChannel": {
            "homeURL": "https://peer.example.org/",
            "allowedHosts": ["peer.example.org"]
          }
        }
        """.utf8)
        var createdDirectory = false
        #expect(throws: Error.self) {
            _ = try WebChannelCatalogValidation.installManifest(
                data: manifest,
                targetDir: peerDir,
                copyFromDirectory: nil,
                canonicalSourceName: nil,
                createdDirectory: &createdDirectory
            )
        }
        #expect(createdDirectory == false)
        #expect(try Data(contentsOf: sentinel) == Data("peer-owned".utf8))
    }

    @Test("Stage 0B P1: Cross-process pins survive stale moveChannel and togglePinChannel reads fresh disk state")
    @MainActor
    func stalePinUpdatesUseFreshDiskState() throws {
        let tmp = try makeTempSupportDir("scena-wc-p1-pin")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let storeA = WebChannelCatalogStore(appSupportDir: tmp)
        let storeB = WebChannelCatalogStore(appSupportDir: tmp)

        // Peer pins Prime Video on disk while storeA still has stale empty pinnedChannelIDs.
        storeB.togglePinChannel(WebChannelCatalog.primeVideoID)
        #expect(storeA.pinnedChannelIDs.isEmpty)

        // Stale storeA moves Netflix; Prime Video's concurrent pin MUST survive.
        storeA.moveChannel(id: WebChannelCatalog.netflixID, offset: 1)
        let afterMove = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(afterMove.isChannelPinned(WebChannelCatalog.primeVideoID))

        // Reset stale cache in a fresh storeC opened before storeB pins Netflix.
        let storeC = WebChannelCatalogStore(appSupportDir: tmp)
        storeB.togglePinChannel(WebChannelCatalog.netflixID)
        #expect(!storeC.isChannelPinned(WebChannelCatalog.netflixID))

        // Stale storeC toggles Netflix; reading fresh disk state MUST unpin it instead of keeping it pinned.
        storeC.togglePinChannel(WebChannelCatalog.netflixID)
        let afterToggle = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(!afterToggle.isChannelPinned(WebChannelCatalog.netflixID))
        #expect(afterToggle.isChannelPinned(WebChannelCatalog.primeVideoID))
    }

    @Test("Stage 0B R2 P1: Stale reorderChannels preserves concurrent peer reordering")
    @MainActor
    func staleReorderChannelsPreservesPeerOrder() throws {
        let tmp = try makeTempSupportDir("scena-wc-r2-reorder")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let storeSeed = WebChannelCatalogStore(appSupportDir: tmp)
        let c = try storeSeed.addChannel(name: "ChannelC", homeURL: "https://channelc.example.org/")
        let d = try storeSeed.addChannel(name: "ChannelD", homeURL: "https://channeld.example.org/")
        let a = WebChannelCatalog.netflixID
        let b = WebChannelCatalog.primeVideoID
        #expect(storeSeed.orderedChannels.map(\.id) == [a, b, c.id, d.id])

        // Open stale storeA + peer storeB on exact baseline [A, B, C, D].
        let storeA = WebChannelCatalogStore(appSupportDir: tmp)
        let storeB = WebChannelCatalogStore(appSupportDir: tmp)
        let staleIDs = [a, b, c.id, d.id]

        // Peer reorders [A, B, C, D] -> [B, A, C, D] on disk.
        storeB.reorderChannels(from: IndexSet(integer: 1), to: 0, within: staleIDs)
        let afterPeer = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(afterPeer.orderedChannels.map(\.id) == [b, a, c.id, d.id])

        // Stale storeA moves D (index 3) before C (destination 2) using stale [A, B, C, D].
        storeA.reorderChannels(from: IndexSet(integer: 3), to: 2, within: staleIDs)
        let finalStore = WebChannelCatalogStore(appSupportDir: tmp)
        #expect(finalStore.orderedChannels.map(\.id) == [b, a, d.id, c.id])
    }
}
