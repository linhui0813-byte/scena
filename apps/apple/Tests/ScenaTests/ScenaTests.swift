import Foundation
import LibraryPlugin
import Testing
import ScenaDesignSystem
import ScenaEngine
import ScenaPluginSDK

@MainActor
private final class FailingPlugin: ScenaPlugin {
    enum Failure: Error { case boom }
    let manifest = PluginManifest(
        id: "com.scenaplayer.plugin.failing",
        name: "Failing Test Plugin",
        version: "0.1.0",
        summary: "Always throws during activation.",
        kind: .inProcess,
        capabilities: [.commandPalette]
    )
    func activate(context: PluginHostContext) throws {
        throw Failure.boom
    }
}

private func writeExecutableScript(_ content: String, to url: URL) throws {
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private func writeExternalManifest(_ json: String, in pluginDir: URL) throws -> URL {
    try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
    let manifestURL = pluginDir.appendingPathComponent("plugin.json")
    try Data(json.utf8).write(to: manifestURL)
    return manifestURL
}

@Suite("Scena Microkernel Tests")
struct ScenaTests {
    @Test("Spina tokens and defaults are wired into ScenaDesignSystem")
    func spinaTokensWired() {
        #expect(ScenaTokens.Space.xs == 4)
        #expect(ScenaTokens.Space.base == 16)
        #expect(ScenaTokens.Space.windowMinWidth == 880)
        #expect(ScenaTokens.Space.timelineCurveHeight == 48)
        #expect(ScenaTokens.Space.toolbarHeight == 44)
        #expect(ScenaTokens.Space.edgePeekZone == 48)
        #expect(ScenaTokens.Defaults.appearanceMode == "dark")
        #expect(ScenaTokens.Defaults.playbackSpeed == 1.0)
        #expect(ScenaTokens.Defaults.volume == 0.85)
        #expect(ScenaTokens.Defaults.miniPlayerAlwaysOnTop == true)
        #expect(ScenaTokens.Defaults.enabledPluginIds == "com.scenaplayer.plugin.library,com.scenaplayer.plugin.podcasts,com.scenaplayer.plugin.tubewall,com.scenaplayer.plugin.netflix,com.scenaplayer.plugin.primevideo")
    }

    @Test("ExternalStdioPlugin executes media.inspect, renders generic primitives, and persists toggles")
    @MainActor
    func externalStdioPluginRoundTripAndPersistence() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("up2-ext-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pluginDir = tmp.appendingPathComponent("Plugins/sample-curve", isDirectory: true)
        let manifestJSON = """
        {
          "id": "com.example.plugin.curve",
          "name": "Sample Curve",
          "version": "1.0.0",
          "summary": "Emits a declarative timelineCurve and inspector items.",
          "kind": "external-stdio",
          "capabilities": ["playerOverlay", "inspectorPane"],
          "permissions": ["files.read"],
          "author": "Test",
          "executablePath": "bin/sample-curve"
        }
        """
        _ = try writeExternalManifest(manifestJSON, in: pluginDir)
        let mockScript = """
        #!/usr/bin/env python3
        import json, sys
        req = json.loads(sys.stdin.read())
        assert req["jsonrpc"] == "2.0"
        assert req["method"] == "media.inspect"
        path = req["params"]["path"]
        resp = {
            "jsonrpc": "2.0",
            "id": req["id"],
            "result": {
                "overlay": {
                    "kind": "timelineCurve",
                    "points": [0.1, 0.5, 0.9, 0.3],
                    "markers": [{"time": 18.0, "normalizedX": 0.3, "intensity": 0.9, "label": "0:18"}]
                },
                "inspector": {
                    "title": "Timeline Activity",
                    "systemImage": "waveform.path.ecg",
                    "caption": f"Inspected {path.split('/')[-1]}",
                    "items": [{"label": "0:18", "detail": "90%", "intensity": 0.9, "seekTo": 18.0}]
                }
            }
        }
        print(json.dumps(resp))
        """
        try writeExecutableScript(mockScript, to: pluginDir.appendingPathComponent("bin/sample-curve"))

        let badDir = tmp.appendingPathComponent("Plugins/broken-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try Data("{not valid json".utf8).write(to: badDir.appendingPathComponent("plugin.json"))

        var currentURL: URL? = nil
        var seekCalls: [Double] = []
        let manager = PluginManager(
            appSupportDir: tmp,
            snapshotProvider: { PlaybackSnapshot(currentURL: currentURL, duration: 60.0) },
            actions: PluginHostActions(seek: { seekCalls.append($0) })
        )
        manager.register(LibraryPlugin())
        manager.discoverExternalPlugins()

        #expect(manager.isEnabled(LibraryPlugin.pluginID))
        #expect(manager.isEnabled("com.example.plugin.curve"))
        #expect(manager.pluginErrors["external.broken-ext"] != nil)
        #expect(manager.inspectorPanes.count == 1)
        #expect(manager.overlayPlugins.count == 1)
        #expect(manager.mediaSourcePlugins.count == 1)

        // Trigger media.inspect and await completion deterministically.
        currentURL = URL(fileURLWithPath: "/tmp/demo_video.mp4")
        manager.notifyMediaChanged(url: currentURL)
        let ext = try #require(manager.plugin(id: "com.example.plugin.curve") as? ExternalStdioPlugin)
        await ext.waitForPendingInspection()

        #expect(ext.state.errorMessage == nil)
        #expect(ext.state.overlay?.kind == "timelineCurve")
        #expect(ext.state.overlay?.points == [0.1, 0.5, 0.9, 0.3])
        #expect(ext.state.overlay?.markers?.first?.label == "0:18")
        #expect(ext.state.inspector?.title == "Timeline Activity")
        #expect(ext.state.inspector?.items?.count == 1)
        #expect(ext.state.inspector?.caption == "Inspected demo_video.mp4")
        #expect(ext.makePlayerOverlayView() != nil)
        #expect(manager.inspectorPanes.first?.title == "Timeline Activity")
        #expect(manager.pluginErrors["com.example.plugin.curve"] == nil)

        // Failing in-process plugin is isolated and auto-disabled without throwing.
        let failing = FailingPlugin()
        manager.register(failing)
        manager.setPluginEnabled(failing.manifest.id, enabled: true)
        #expect(!manager.isEnabled(failing.manifest.id))
        #expect(manager.pluginErrors[failing.manifest.id] != nil)

        // Disable external plugin live and confirm immediate removal from active panes/overlays.
        manager.setPluginEnabled("com.example.plugin.curve", enabled: false)
        #expect(!manager.isEnabled("com.example.plugin.curve"))
        #expect(manager.inspectorPanes.isEmpty)
        #expect(manager.overlayPlugins.isEmpty)

        // Add a second brand-new external plugin and reload from disk.
        let secondDir = tmp.appendingPathComponent("Plugins/second-ext", isDirectory: true)
        let secondManifest = """
        {
          "id": "com.example.plugin.second",
          "name": "Second External",
          "version": "1.0.0",
          "summary": "Newly added plugin should auto-enable.",
          "capabilities": ["inspectorPane"],
          "executablePath": "bin/second"
        }
        """
        _ = try writeExternalManifest(secondManifest, in: secondDir)
        try writeExecutableScript(
            "#!/usr/bin/env python3\nprint('{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}')\n",
            to: secondDir.appendingPathComponent("bin/second")
        )

        let reloaded = PluginManager(appSupportDir: tmp)
        reloaded.register(LibraryPlugin())
        reloaded.discoverExternalPlugins()
        #expect(reloaded.isEnabled(LibraryPlugin.pluginID))
        #expect(!reloaded.isEnabled("com.example.plugin.curve")) // explicit user toggle OFF preserved
        #expect(reloaded.isEnabled("com.example.plugin.second")) // newly installed auto-enabled
        #expect(seekCalls.isEmpty)
    }

    @Test("ExternalStdioPlugin rejects traversal, symlinks, missing executables, bad output, and timeouts")
    @MainActor
    func externalStdioSafetyAndErrors() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("up2-sec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let outsideScript = tmp.appendingPathComponent("outside.sh")
        try writeExecutableScript("#!/bin/sh\necho '{}'\n", to: outsideScript)

        let pluginDir = tmp.appendingPathComponent("Plugins/safe-check", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir.appendingPathComponent("bin"), withIntermediateDirectories: true)

        // 1. Traversal rejected
        #expect(throws: ExternalPluginError.self) {
            try ExternalStdioPlugin.resolveExecutableURL(executablePath: "../../outside.sh", pluginDirectoryURL: pluginDir)
        }
        // 2. Absolute path rejected
        #expect(throws: ExternalPluginError.self) {
            try ExternalStdioPlugin.resolveExecutableURL(executablePath: outsideScript.path, pluginDirectoryURL: pluginDir)
        }
        // 3. Symlink escaping plugin directory rejected
        let symlinkURL = pluginDir.appendingPathComponent("bin/escape")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideScript)
        #expect(throws: ExternalPluginError.self) {
            try ExternalStdioPlugin.resolveExecutableURL(executablePath: "bin/escape", pluginDirectoryURL: pluginDir)
        }
        // 4. Missing executable rejected
        #expect(throws: ExternalPluginError.self) {
            try ExternalStdioPlugin.resolveExecutableURL(executablePath: "bin/does-not-exist", pluginDirectoryURL: pluginDir)
        }
        // 5. Non-executable file rejected
        let nonExec = pluginDir.appendingPathComponent("bin/plain.txt")
        try Data("hello".utf8).write(to: nonExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)
        #expect(throws: ExternalPluginError.self) {
            try ExternalStdioPlugin.resolveExecutableURL(executablePath: "bin/plain.txt", pluginDirectoryURL: pluginDir)
        }

        // 6. Malformed stdout isolated cleanly
        let badDir = tmp.appendingPathComponent("Plugins/bad-stdout", isDirectory: true)
        let badManifest = PluginManifest(
            id: "com.example.bad",
            name: "Bad Stdout",
            version: "1.0.0",
            summary: "Prints garbage.",
            kind: .externalStdio,
            capabilities: [.playerOverlay, .inspectorPane],
            executablePath: "bin/bad"
        )
        let badManifestURL = badDir.appendingPathComponent("plugin.json")
        try writeExecutableScript("#!/usr/bin/env python3\nprint('not-json')\n", to: badDir.appendingPathComponent("bin/bad"))
        var reportedErrors: [String?] = []
        let badCtx = PluginHostContext(
            pluginID: badManifest.id,
            settingsDirectoryURL: tmp.appendingPathComponent("settings"),
            snapshotProvider: { PlaybackSnapshot(duration: 10) },
            actions: PluginHostActions(reportError: { reportedErrors.append($0) })
        )
        let badPlugin = ExternalStdioPlugin(manifest: badManifest, manifestURL: badManifestURL, pluginDirectoryURL: badDir)
        try badPlugin.activate(context: badCtx)
        badPlugin.mediaDidChange(url: URL(fileURLWithPath: "/tmp/a.mp4"))
        await badPlugin.waitForPendingInspection()
        #expect(badPlugin.state.errorMessage != nil)
        #expect(badPlugin.state.overlay == nil)
        #expect(reportedErrors.last??.contains("Invalid JSON-RPC") == true)

        // 7. Non-zero exit code isolated cleanly
        let exitDir = tmp.appendingPathComponent("Plugins/exit-fail", isDirectory: true)
        let exitManifest = PluginManifest(
            id: "com.example.exit",
            name: "Exit Fail",
            version: "1.0.0",
            summary: "Exits 2.",
            kind: .externalStdio,
            capabilities: [.inspectorPane],
            executablePath: "bin/fail"
        )
        try writeExecutableScript("#!/usr/bin/env python3\nimport sys\nsys.stderr.write('boom')\nsys.exit(2)\n", to: exitDir.appendingPathComponent("bin/fail"))
        let exitPlugin = ExternalStdioPlugin(manifest: exitManifest, manifestURL: exitDir.appendingPathComponent("plugin.json"), pluginDirectoryURL: exitDir)
        try exitPlugin.activate(context: badCtx)
        exitPlugin.mediaDidChange(url: URL(fileURLWithPath: "/tmp/a.mp4"))
        await exitPlugin.waitForPendingInspection()
        #expect(exitPlugin.state.errorMessage?.contains("boom") == true)

        // 8. Timeout enforced and isolated cleanly
        let slowDir = tmp.appendingPathComponent("Plugins/slow", isDirectory: true)
        let slowManifest = PluginManifest(
            id: "com.example.slow",
            name: "Slow Plugin",
            version: "1.0.0",
            summary: "Sleeps past timeout.",
            kind: .externalStdio,
            capabilities: [.inspectorPane],
            executablePath: "bin/slow"
        )
        try writeExecutableScript("#!/usr/bin/env python3\nimport time\ntime.sleep(5)\n", to: slowDir.appendingPathComponent("bin/slow"))
        let slowPlugin = ExternalStdioPlugin(
            manifest: slowManifest,
            manifestURL: slowDir.appendingPathComponent("plugin.json"),
            pluginDirectoryURL: slowDir,
            timeout: 0.25
        )
        try slowPlugin.activate(context: badCtx)
        slowPlugin.mediaDidChange(url: URL(fileURLWithPath: "/tmp/a.mp4"))
        await slowPlugin.waitForPendingInspection()
        #expect(slowPlugin.state.errorMessage?.contains("timed out") == true)
    }

    @Test("LibraryPlugin discovers videos, filters search, and persists Continue Watching positions")
    @MainActor
    func libraryPluginFlow() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("up2-lib-\(UUID().uuidString)", isDirectory: true)
        let mediaDir = tmp.appendingPathComponent("Movies", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let v1 = mediaDir.appendingPathComponent("Alpha_Talk.mp4")
        let v2 = mediaDir.appendingPathComponent("Beta_Demo.mov")
        let unplayable = mediaDir.appendingPathComponent("Gamma_Stub.mkv")
        let ignored = mediaDir.appendingPathComponent("notes.txt")
        try Data("fake".utf8).write(to: v1)
        try Data("fake".utf8).write(to: v2)
        try Data("fake".utf8).write(to: unplayable)
        try Data("ignored".utf8).write(to: ignored)

        let manager = PluginManager(appSupportDir: tmp.appendingPathComponent("Support", isDirectory: true))
        let lib = LibraryPlugin()
        manager.register(lib)

        lib.store.addFolder(mediaDir)
        for _ in 0..<20 where lib.store.items.count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(lib.store.items.count == 2)
        lib.store.searchQuery = "alpha"
        #expect(lib.store.filteredItems.count == 1)
        #expect(lib.store.filteredItems.first?.title == "Alpha_Talk")
        lib.store.searchQuery = ""

        lib.store.updatePlaybackPosition(url: v1, time: 30, duration: 120)
        #expect(lib.store.continueWatchingItems.count == 1)
        #expect(lib.store.continueWatchingItems.first?.progress == 0.25)

        // Verify calm WATCH sidebar section contract (folder sources tucked inside Library view).
        let sections = manager.sidebarSections
        #expect(sections.count == 1)
        #expect(sections[0].title == "Watch")
        #expect(sections[0].items.map(\.id) == [LibraryPlugin.allVideosSidebarID])
        #expect(sections[0].items[0].title == "Library")
        #expect(sections[0].items[0].badgeCount == 2)

        // Filter Continue Watching and folder source directly on store.
        lib.store.selectedFilter = .continueWatching
        #expect(lib.store.filteredItems.count == 1)
        lib.store.selectedFilter = .allVideos
        lib.store.selectedFolderPath = mediaDir.standardizedFileURL.path
        #expect(lib.store.filteredItems.count == 2)

        // Remove source; badge hides (nil) when count is 0.
        lib.store.removeFolder(mediaDir.standardizedFileURL)
        for _ in 0..<20 where !lib.store.items.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        let emptySections = manager.sidebarSections
        #expect(emptySections[0].items[0].badgeCount == nil)
    }

    @Test("ScenaEngine format routing, LibMPVLoader probe, and session clamps")
    @MainActor
    func engineAndLoader() {
        #expect(PlaybackFormatSupport.preferredBackend(for: URL(fileURLWithPath: "/tmp/a.mp4")) == .avFoundation)
        #expect(PlaybackFormatSupport.preferredBackend(for: URL(fileURLWithPath: "/tmp/a.mov")) == .avFoundation)
        #expect(PlaybackFormatSupport.preferredBackend(for: URL(fileURLWithPath: "/tmp/a.mkv")) == .libmpv)
        #expect(PlaybackFormatSupport.preferredBackend(for: URL(fileURLWithPath: "/tmp/a.webm")) == .libmpv)

        let missing = LibMPVLoader.probe(searchPaths: ["/nonexistent/libmpv.2.dylib"])
        #expect(missing.available == false)
        #expect(missing.loadedPath == nil)

        let session = PlaybackSession(mpvSearchPaths: ["/nonexistent/libmpv.2.dylib"])
        session.setRate(9.0)
        #expect(session.rate == 4.0)
        session.setRate(0.1)
        #expect(session.rate == 0.25)
        session.setVolume(2.0)
        #expect(session.volume == 2.0)
        session.setVolume(3.5)
        #expect(session.volume == 2.0)
        session.setVolume(-1.0)
        #expect(session.volume == 0.0)
        session.toggleMute()
        #expect(session.isMuted == true)
        session.toggleLoop()
        #expect(session.loopEnabled == true)

        #expect(TimeFormatter.clockString(65) == "1:05")
        #expect(TimeFormatter.clockString(3661) == "1:01:01")
        #expect(PlaybackRatePreset.label(for: 1.0) == "1×")
        #expect(PlaybackRatePreset.label(for: 1.25) == "1.25×")

        let remoteURL = URL(string: "https://cdn.example.com/media/videoplayback?id=42")!
        session.open(
            url: remoteURL,
            autoPlay: false,
            displayTitle: "Blender Open Movie",
            httpHeaders: ["User-Agent": "ScenaTest/1.0", "Referer": "https://example.com/"]
        )
        #expect(session.title == "Blender Open Movie")
        #expect(session.mediaInfo?.title == "Blender Open Movie")
        #expect(session.mediaInfo?.container == "STREAM")
        session.close()
        #expect(session.title == "No Media")
    }

    @Test("ExternalStdioPlugin supports grouped inspector sections, url.resolve, and cache reuse without duplicate media.inspect")
    @MainActor
    func externalSectionsAndURLResolver() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("up2-res-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let inspectMarker = tmp.appendingPathComponent("inspect-called.txt")
        let pluginDir = tmp.appendingPathComponent("Plugins/mock-resolver", isDirectory: true)
        let manifestJSON = """
        {
          "id": "com.example.plugin.resolver",
          "name": "Mock Resolver",
          "version": "1.0.0",
          "summary": "Tests grouped sections and url.resolve.",
          "kind": "external-stdio",
          "capabilities": ["playerOverlay", "inspectorPane", "urlResolver"],
          "permissions": ["files.read", "network.outbound"],
          "author": "Test",
          "executablePath": "bin/mock-resolver"
        }
        """
        _ = try writeExternalManifest(manifestJSON, in: pluginDir)
        let script = """
        #!/usr/bin/env python3
        import json, sys
        from pathlib import Path
        req = json.loads(sys.stdin.read())
        method = req["method"]
        if method == "media.inspect":
            Path(\(String(reflecting: inspectMarker.path))).write_text("called")
            print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": {}}))
        elif method == "url.resolve":
            url = req["params"]["url"]
            if "bad-scheme" in url:
                print(json.dumps({
                    "jsonrpc": "2.0",
                    "id": req["id"],
                    "result": {"streamURL": "file:///etc/passwd"}
                }))
            else:
                print(json.dumps({
                    "jsonrpc": "2.0",
                    "id": req["id"],
                    "result": {
                        "streamURL": "https://cdn.example.com/stream.mp4?token=abc",
                        "title": "Sample Stream",
                        "duration": 120.0,
                        "httpHeaders": {
                            "User-Agent": "TestAgent/1.0",
                            "Bad\\r\\nHeader": "nope",
                            "Referer": "https://example.com/"
                        },
                        "overlay": {
                            "kind": "timelineCurve",
                            "points": [0.1, 0.8, 0.2, 0.9, 0.3],
                            "markers": [{"time": 30.0, "normalizedX": 0.25, "intensity": 0.8, "label": "0:30"}]
                        },
                        "inspector": {
                            "title": "Mock Resolver",
                            "systemImage": "play.square.stack",
                            "sections": [
                                {
                                    "title": "Source",
                                    "kind": "metadata",
                                    "rows": [
                                        {"label": "Channel", "value": "Open Studio"},
                                        {"label": "Webpage", "value": "example.com", "openURL": "https://example.com/watch"},
                                        {"label": "Unsafe", "value": "blocked", "openURL": "javascript:alert(1)"}
                                    ]
                                },
                                {
                                    "title": "Chapters",
                                    "kind": "timelineList",
                                    "items": [
                                        {"label": "0:00", "title": "Intro", "seekTo": 0.0},
                                        {"label": "0:45", "title": "Demo", "seekTo": 45.0}
                                    ]
                                },
                                {
                                    "title": "Most Replayed",
                                    "kind": "intensityList",
                                    "caption": "Intro spike clamped",
                                    "items": [
                                        {"label": "0:30", "detail": "80%", "intensity": 0.8, "seekTo": 30.0}
                                    ]
                                }
                            ]
                        }
                    }
                }))
        """
        try writeExecutableScript(script, to: pluginDir.appendingPathComponent("bin/mock-resolver"))

        let manager = PluginManager(appSupportDir: tmp)
        manager.register(LibraryPlugin())
        manager.discoverExternalPlugins()
        #expect(manager.urlResolverPlugins.count == 1)

        // Non-http input URL is rejected without calling plugin.
        let fileURL = URL(fileURLWithPath: "/tmp/local.mp4")
        #expect(try await manager.resolveURL(fileURL) == nil)

        // Invalid streamURL returned by plugin throws cleanly.
        await #expect(throws: ExternalPluginError.self) {
            _ = try await manager.resolveURL(URL(string: "https://example.com/bad-scheme")!)
        }

        // Valid URL resolves headers (CRLF dropped), overlay, and grouped inspector sections.
        let outcome = try #require(try await manager.resolveURL(URL(string: "https://example.com/watch")!))
        #expect(outcome.plugin.manifest.id == "com.example.plugin.resolver")
        #expect(outcome.resolved.streamURL == "https://cdn.example.com/stream.mp4?token=abc")
        #expect(outcome.resolved.title == "Sample Stream")
        #expect(outcome.resolved.duration == 120.0)
        #expect(outcome.resolved.httpHeaders?["User-Agent"] == "TestAgent/1.0")
        #expect(outcome.resolved.httpHeaders?["Referer"] == "https://example.com/")
        #expect(outcome.resolved.httpHeaders?.keys.contains(where: { $0.contains("\r") || $0.contains("\n") }) == false)

        let ext = try #require(outcome.plugin as? ExternalStdioPlugin)
        let streamURL = URL(string: outcome.resolved.streamURL)!
        ext.mediaDidChange(url: streamURL)
        await ext.waitForPendingInspection()

        // Must reuse cache instead of spawning media.inspect.
        #expect(!FileManager.default.fileExists(atPath: inspectMarker.path))
        #expect(ext.state.overlay?.points.count == 5)
        #expect(ext.state.inspector?.sections?.count == 3)
        #expect(ext.state.inspector?.hasDisplayableContent == true)

        let sourceRows = ext.state.inspector?.sections?[0].rows
        #expect(sourceRows?.count == 3)
        #expect(sourceRows?[1].openURL == "https://example.com/watch")
        #expect(sourceRows?[2].openURL == nil) // non-http scheme stripped

        let chapterItems = ext.state.inspector?.sections?[1].items
        #expect(chapterItems?.count == 2)
        #expect(chapterItems?[1].title == "Demo")
        #expect(chapterItems?[1].seekTo == 45.0)

        let peakItems = ext.state.inspector?.sections?[2].items
        #expect(peakItems?.count == 1)
        #expect(peakItems?[0].intensity == 0.8)

        // Unknown remote URL clears state without spawning media.inspect.
        ext.mediaDidChange(url: URL(string: "https://other.example.com/direct.mp4")!)
        await ext.waitForPendingInspection()
        #expect(!FileManager.default.fileExists(atPath: inspectMarker.path))
        #expect(ext.state.overlay == nil)
        #expect(ext.state.inspector == nil)
    }
}
