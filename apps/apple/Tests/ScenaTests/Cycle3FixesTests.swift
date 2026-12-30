import AppKit
import Foundation
import ImageIO
@testable import PodcastsPlugin
@testable import ScenaApp
@testable import ScenaDesignSystem
@testable import ScenaEngine
@testable import StreamingChannelsPlugin
import Testing
import UniformTypeIdentifiers
import WebChannelCore

private final class MockPodcastURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300...399).contains(response.statusCode),
               let loc = response.value(forHTTPHeaderField: "Location"),
               let redirectURL = URL(string: loc) {
                var nextReq = request
                nextReq.url = redirectURL
                client?.urlProtocol(self, wasRedirectedTo: nextReq, redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Cycle 3 Audit Regression Tests")
struct Cycle3FixesTests {
    private static let duplicateGUIDRSS = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0">
      <channel>
        <title>Dup Feed</title>
        <item>
          <guid>dup-guid-1</guid>
          <title>First Entry</title>
          <pubDate>Tue, 20 May 2025 10:00:00 +0000</pubDate>
          <enclosure url="https://cdn.example.com/first.mp3" length="100" type="audio/mpeg" />
        </item>
        <item>
          <guid>dup-guid-1</guid>
          <title>Duplicate Entry</title>
          <pubDate>Mon, 19 May 2025 10:00:00 +0000</pubDate>
          <enclosure url="https://cdn.example.com/second.mp3" length="100" type="audio/mpeg" />
        </item>
        <item>
          <guid>unique-guid-2</guid>
          <title>Unique Entry</title>
          <pubDate>Sun, 18 May 2025 10:00:00 +0000</pubDate>
          <enclosure url="https://cdn.example.com/third.mp3" length="100" type="audio/mpeg" />
        </item>
      </channel>
    </rss>
    """

    @Test("P0-1: Duplicate RSS guid is deduplicated and double-upsert never crashes")
    @MainActor
    func duplicateGUIDNoCrash() throws {
        let parsed = try PodcastFeedParser.parse(
            data: Data(Self.duplicateGUIDRSS.utf8),
            feedURL: "https://example.com/dup.xml"
        )
        #expect(parsed.episodes.count == 2)
        #expect(parsed.episodes.first(where: { $0.guid == "dup-guid-1" })?.title == "First Entry")

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-c3-dup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = PodcastStore(storageDirectory: tmp)

        // Seed corrupt pre-existing duplicate guid directly in memory/disk to test upsertShow hardening too
        let dupShow = PodcastShow(
            feedURL: "https://example.com/dup.xml",
            title: "Dup Feed",
            episodes: [
                PodcastEpisode(showID: PodcastShow.makeID(feedURL: "https://example.com/dup.xml"), guid: "dup-guid-1", title: "A", audioURL: "https://cdn.example.com/a.mp3"),
                PodcastEpisode(showID: PodcastShow.makeID(feedURL: "https://example.com/dup.xml"), guid: "dup-guid-1", title: "B", audioURL: "https://cdn.example.com/b.mp3")
            ]
        )
        _ = try store.addAndRefreshParsedShow(dupShow)
        _ = try store.addAndRefreshParsedShow(parsed)
        #expect(store.shows.count == 1)
        #expect(store.shows[0].episodes.count == 2)

        // P1-8: CLIRunner --podcasts-list --podcast-fixture does not mutate subscriptions.json
        let cliTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-c3-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cliTmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cliTmp) }
        let fixture = cliTmp.appendingPathComponent("dup.xml")
        try Data(Self.duplicateGUIDRSS.utf8).write(to: fixture)
        let prevSupport = ProcessInfo.processInfo.environment["SCENA_SUPPORT_DIR"]
        setenv("SCENA_SUPPORT_DIR", cliTmp.path, 1)
        defer {
            if let prevSupport { setenv("SCENA_SUPPORT_DIR", prevSupport, 1) } else { unsetenv("SCENA_SUPPORT_DIR") }
        }
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--podcasts-list", "--podcast-fixture", fixture.path, "--json"]) == 0)
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--podcasts-list", "--podcast-fixture", fixture.path, "--json"]) == 0)
        let subsPath = cliTmp.appendingPathComponent("podcasts/subscriptions.json")
        #expect(!FileManager.default.fileExists(atPath: subsPath.path))
    }

    @Test("P1-3 & P2-4: PodcastHTTPClient rejects 404, insecure redirect, oversize stream; UTF-16 XXE rejected")
    func podcastNetworkAndXMLHardening() async throws {
        // UTF-16 BOM DOCTYPE rejected
        let xxe = "<!DOCTYPE rss [<!ENTITY bad SYSTEM 'file:///etc/passwd'>]><rss><channel/></rss>"
        let utf16Data = Data([0xFF, 0xFE]) + Data(xxe.utf16.flatMap { [UInt8($0 & 0xFF), UInt8(($0 >> 8) & 0xFF)] })
        #expect(throws: PodcastFeedError.forbiddenXMLDirective) {
            _ = try PodcastFeedParser.parse(data: utf16Data, feedURL: "https://example.com/utf16.xml")
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockPodcastURLProtocol.self]

        // HTTP 404 rejected
        MockPodcastURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("Not Found".utf8))
        }
        do {
            _ = try await PodcastHTTPClient.fetchData(from: URL(string: "https://example.com/404.xml")!, configuration: config)
            Issue.record("Expected HTTP 404 error")
        } catch let err as PodcastHTTPError {
            #expect(err == .httpError(404))
        }

        // Insecure https -> http redirect rejected
        MockPodcastURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": "http://evil.example.com/feed.xml"])!, Data())
        }
        do {
            _ = try await PodcastHTTPClient.fetchData(from: URL(string: "https://example.com/redir.xml")!, configuration: config)
            Issue.record("Expected insecureRedirect error")
        } catch let err as PodcastHTTPError {
            #expect(err == .insecureRedirect("http://evil.example.com/feed.xml"))
        }

        // Streaming byte cap enforced
        MockPodcastURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(repeating: 0x41, count: 2048))
        }
        do {
            _ = try await PodcastHTTPClient.fetchData(from: URL(string: "https://example.com/big.xml")!, maxBytes: 512, configuration: config)
            Issue.record("Expected payloadTooLarge error")
        } catch let err as PodcastHTTPError {
            if case .payloadTooLarge = err {} else { Issue.record("Unexpected error: \(err)") }
        }
    }

    @Test("P1-3 & P2-5: Download proxy rejects HTTP 404 without writing .mp3; unsubscribe containment check")
    @MainActor
    func podcastDownload404AndContainment() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-c3-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = PodcastStore(storageDirectory: tmp)
        let outsideFile = tmp.appendingPathComponent("keep-me.txt")
        try Data("important".utf8).write(to: outsideFile)
        #expect(store.isPathInsideDownloadsDirectory(outsideFile.path) == false)
        let insideFile = store.downloadsDirectory.appendingPathComponent("ep1.mp3")
        #expect(store.isPathInsideDownloadsDirectory(insideFile.path) == true)

        let show = PodcastShow(
            feedURL: "https://example.com/dl.xml",
            title: "DL Show",
            episodes: [
                PodcastEpisode(
                    showID: PodcastShow.makeID(feedURL: "https://example.com/dl.xml"),
                    guid: "dl-1",
                    title: "Missing Audio",
                    audioURL: "https://example.com/missing.mp3",
                    localFilePath: outsideFile.path
                )
            ]
        )
        _ = try store.addAndRefreshParsedShow(show)

        // Unsubscribe must NOT delete file outside downloadsDirectory
        store.unsubscribe(showID: show.id)
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))

        // Re-add and verify HTTP 404 download fails cleanly with no .mp3 saved
        let cleanEp = PodcastEpisode(
            showID: PodcastShow.makeID(feedURL: "https://example.com/dl.xml"),
            guid: "dl-404",
            title: "404 Ep",
            audioURL: "https://example.com/404.mp3"
        )
        _ = try store.addAndRefreshParsedShow(PodcastShow(feedURL: "https://example.com/dl.xml", title: "DL Show", episodes: [cleanEp]))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockPodcastURLProtocol.self]
        MockPodcastURLProtocol.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("<html>404</html>".utf8))
        }
        let proxy = PodcastDownloadDelegateProxy(store: store)
        let dlSession = URLSession(configuration: config, delegate: proxy, delegateQueue: nil)
        let task = dlSession.downloadTask(with: URL(string: "https://example.com/404.mp3")!)
        store.activeDownloads[cleanEp.id] = task
        store.downloadEpisodeIDByTaskID[task.taskIdentifier] = cleanEp.id
        task.resume()

        for _ in 0..<60 {
            if case .failed = store.shows.first?.episodes.first?.downloadState { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        dlSession.invalidateAndCancel()

        let finalEp = try #require(store.shows.first?.episodes.first)
        if case .failed(let message) = finalEp.downloadState {
            #expect(message.contains("404"))
        } else {
            Issue.record("Expected .failed state on HTTP 404, got \(finalEp.downloadState)")
        }
        #expect(finalEp.localFilePath == nil)
        #expect(!FileManager.default.fileExists(atPath: store.safeDownloadDestination(for: cleanEp).path))
    }

    @Test("Cycle 6: safeDownloadDestination hashes >=230B GUIDs deterministically and preserves legacy localFilePath")
    @MainActor
    func safeDownloadDestinationHashesLongGUIDAndPreservesLegacyLocalFile() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-c6-pod-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = PodcastStore(storageDirectory: tmp)
        try FileManager.default.createDirectory(at: store.downloadsDirectory, withIntermediateDirectories: true)

        let longGUID = "https://cdn.example.com/episodes/" + String(repeating: "a", count: 260) + "?sig=xyz/123"
        let showID = PodcastShow.makeID(feedURL: "https://example.com/long.xml")
        let ep1 = PodcastEpisode(showID: showID, guid: longGUID, title: "Long GUID", audioURL: "https://cdn.example.com/ep.m4a")
        let ep2 = PodcastEpisode(showID: showID, guid: longGUID, title: "Long GUID", audioURL: "https://cdn.example.com/ep.m4a")
        let epOther = PodcastEpisode(showID: showID, guid: longGUID + "-other", title: "Other", audioURL: "https://cdn.example.com/ep.m4a")

        let dest1 = store.safeDownloadDestination(for: ep1)
        let dest2 = store.safeDownloadDestination(for: ep2)
        let destOther = store.safeDownloadDestination(for: epOther)

        #expect(dest1 == dest2)
        #expect(dest1 != destOther)
        #expect(dest1.lastPathComponent.hasPrefix("episode-"))
        #expect(dest1.pathExtension == "m4a")
        #expect(dest1.lastPathComponent.utf8.count == "episode-".count + 24 + ".m4a".count)
        #expect(store.isPathInsideDownloadsDirectory(dest1.path))

        // Verify the file can actually be written without ENAMETOOLONG on APFS.
        try Data([0x01, 0x02]).write(to: dest1)
        #expect(FileManager.default.fileExists(atPath: dest1.path))

        // Backward compat: an existing downloaded file at a legacy path inside downloadsDirectory is preserved.
        let legacyFile = store.downloadsDirectory.appendingPathComponent("legacy-pod-file.mp3")
        try Data([0x03]).write(to: legacyFile)
        let legacyEp = PodcastEpisode(
            showID: showID,
            guid: "legacy-guid",
            title: "Legacy",
            audioURL: "https://cdn.example.com/legacy.mp3",
            localFilePath: legacyFile.path,
            downloadState: .downloaded
        )
        #expect(store.safeDownloadDestination(for: legacyEp).standardizedFileURL == legacyFile.standardizedFileURL)
    }

    @Test("P1-1: preferredMainWindow ignores mutable title and excludes utility windows")
    @MainActor
    func stableMainWindowLookup() {
        let shortcuts = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        shortcuts.identifier = NSUserInterfaceItemIdentifier("keyboard-shortcuts")
        shortcuts.title = "Keyboard Shortcuts"

        let mini = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        mini.identifier = NSUserInterfaceItemIdentifier("mini-player")
        mini.title = "Mini-Player"

        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        main.identifier = NSUserInterfaceItemIdentifier("main-AppWindow-1")
        main.title = "Netflix" // Mutable title no longer equals "Scena"

        #expect(ScenaIconPresenceController.preferredMainWindow(in: [shortcuts, mini, main]) === main)

        main.title = "" // Lights-Down empty title
        main.identifier = NSUserInterfaceItemIdentifier("unrecognized")
        ScenaIconPresenceController.registerMainWindow(main)
        defer { ScenaIconPresenceController.unregisterMainWindow(main) }
        #expect(ScenaIconPresenceController.preferredMainWindow(in: [shortcuts, mini, main]) === main)
    }

    @Test("P1-4: scenaMedia rejects false play, protects pause, and clears stale metadata")
    @MainActor
    func scenaMediaHardening() {
        let script = WebChannelSessionPool.mediaBridgeUserScript
        #expect(script.contains("res.then(() => {"))
        #expect(script.contains("eventHint !== 'pause' && eventHint !== 'ended' && ms && ms.playbackState === 'playing'"))
        #expect(script.contains("Element.prototype.attachShadow"))
        #expect(!script.contains("lastShadowScanAt"))
        #expect(script.contains("allMediaSet(false)"))
        #expect(script.contains("pauseIfNotPiPOrExternal()"))

        let pool = WebChannelSessionPool()
        let desc = WebChannelCatalog.netflix
        let state = pool.state(for: desc)
        pool.handleMediaScriptMessage([
            "event": "play",
            "playing": true,
            "title": "Old Track",
            "artist": "Old Artist",
            "artwork": "https://cdn.example.com/art.jpg"
        ], for: desc.id)
        #expect(state.nowPlayingTitle == "Old Track")
        #expect(state.nowPlayingArtist == "Old Artist")
        #expect(state.nowPlayingArtworkURL == "https://cdn.example.com/art.jpg")

        // Empty payload fields clear stale metadata
        pool.handleMediaScriptMessage([
            "event": "pause",
            "playing": false,
            "title": "",
            "artist": "",
            "artwork": ""
        ], for: desc.id)
        #expect(state.nowPlayingTitle == nil)
        #expect(state.nowPlayingArtist == nil)
        #expect(state.nowPlayingArtworkURL == nil)
        #expect(!pool.isChannelPlaying(desc.id))
    }

    @Test("P1-5 & P2-1: Explicit cross-folder queue survives move while shuffled and playback open")
    @MainActor
    func explicitQueueAndShuffleMove() {
        let queue = PlaybackQueue(autoNextEnabled: true)
        let urls = [
            URL(fileURLWithPath: "/tmp/dirA/a.mp4"),
            URL(fileURLWithPath: "/tmp/dirB/b.mp4"),
            URL(fileURLWithPath: "/tmp/dirC/c.mp4"),
            URL(fileURLWithPath: "/tmp/dirD/d.mp4")
        ]
        queue.setExplicitItems(urls, startAt: 0)
        queue.setShuffleEnabled(true, seed: 7)
        let shuffledTitles = queue.items.map(\.title)
        let movedTitle = shuffledTitles[3]
        queue.move(fromOffsets: IndexSet(integer: 3), toOffset: 1)
        #expect(queue.items[1].title == movedTitle)
        let orderBeforeToggleOff = queue.items.map(\.title)
        queue.setShuffleEnabled(false)
        #expect(queue.items.contains(where: { $0.title == movedTitle }))
        #expect(queue.items.count == 4)
        // Moved item stays positioned before the same successor in originalOrder
        if let anchorIdx = orderBeforeToggleOff.firstIndex(of: movedTitle), anchorIdx + 1 < orderBeforeToggleOff.count {
            let successor = orderBeforeToggleOff[anchorIdx + 1]
            let origMovedIdx = queue.items.firstIndex(where: { $0.title == movedTitle })!
            let origSuccIdx = queue.items.firstIndex(where: { $0.title == successor })!
            #expect(origMovedIdx < origSuccIdx)
        }

        // Session open with preserveExplicitQueue: true keeps cross-folder queue intact
        let session = PlaybackSession(defaultAutoNext: true)
        session.queue.setExplicitItems(urls, startAt: 0)
        session.open(url: urls[1], autoPlay: false, preserveExplicitQueue: true)
        #expect(session.queue.items.count == 4)
        #expect(session.queue.items.map(\.url.path) == urls.map(\.path))
    }

    @Test("P1-6: Sleep timer fade gain never persists 0% volume and respects user volume override")
    @MainActor
    func sleepTimerNonPersistingFadeAndOverride() async {
        let session = PlaybackSession(defaultVolume: 0.8)
        session.setFadeGain(0.25)
        #expect(session.fadeGain == 0.25)
        #expect(session.volume == 0.8)
        #expect(session.audioDSPSettings.volume == 0.8)

        // Manual user volume change snaps fadeGain back to 1.0
        session.setVolume(0.6)
        #expect(session.fadeGain == 1.0)
        #expect(session.volume == 0.6)

        // SleepTimer skips fade when shouldFade() returns false
        var appliedWhenSilent: [Double] = []
        let silentTimer = SleepTimerController(fadeDurationSeconds: 4.0, fadeSteps: 4, sleep: { _ in })
        silentTimer.shouldFade = { false }
        silentTimer.onApplyFadeVolume = { appliedWhenSilent.append($0) }
        silentTimer.setPreset(.minutes(15), durationOverrideSeconds: 10.0)
        for _ in 0..<20 where silentTimer.isActive { await Task.yield() }
        #expect(appliedWhenSilent.isEmpty)

        // User volume adjustment mid-fade cancels restore overwrite
        var restored: Double?
        let overrideTimer = SleepTimerController(fadeDurationSeconds: 4.0, fadeSteps: 4, sleep: { _ in })
        overrideTimer.onReadVolume = { 1.0 }
        overrideTimer.onApplyFadeVolume = { _ in overrideTimer.noteUserAdjustedVolume() }
        overrideTimer.onRestoreVolume = { restored = $0 }
        overrideTimer.setPreset(.minutes(15), durationOverrideSeconds: 10.0)
        for _ in 0..<20 where overrideTimer.isActive { await Task.yield() }
        #expect(restored == nil)
    }

    @Test("Cycle 2: -AppleLanguages arg skip and WatchHistoryThumbnailer artwork transcode")
    @MainActor
    func cocoaArgSkipAndArtworkTranscode() {
        #expect(AppModel.shouldConsumeCocoaLaunchValue(after: "-AppleLanguages", nextArg: "(zh-Hans)") == true)
        #expect(AppModel.shouldConsumeCocoaLaunchValue(after: "-NSDocumentRevisionsDebugMode", nextArg: "YES") == true)
        #expect(AppModel.shouldConsumeCocoaLaunchValue(after: "-NSUnknownFlag", nextArg: "/tmp/video.mp4") == false)
        #expect(AppModel.shouldConsumeCocoaLaunchValue(after: "--open-library", nextArg: "foo") == false)

        // Create a real 16x16 bitmap and verify transcodeArtworkToPNG emits valid PNG bytes
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let cgImage = ctx.makeImage()!
        let encoded = NSMutableData()
        let dest = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let png = WatchHistoryThumbnailer.transcodeArtworkToPNG(encoded as Data)
        #expect(png != nil)
        #expect(png!.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    @Test("P1-7, P1-2, P2-8: Coalesced disconnect OSD, Video Wall L key, and AVFoundation stop clears artwork")
    @MainActor
    func disconnectOSDKeyMapAndStopArtwork() throws {
        // P1-2: Video Wall Favorite is L (not F)
        let lEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "l",
            charactersIgnoringModifiers: "l",
            isARepeat: false,
            keyCode: 37
        )!
        let fEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "f",
            charactersIgnoringModifiers: "f",
            isARepeat: false,
            keyCode: 3
        )!
        #expect(TheaterKeyboardMonitor.mapEvent(lEvent, scope: .tubeWall) == .wallToggleFavorite)
        #expect(TheaterKeyboardMonitor.mapEvent(fEvent, scope: .tubeWall) == nil)

        // P2-8: AVFoundationBackend.stop() leaves artworkData nil
        let backend = AVFoundationBackend()
        backend.stop()
        #expect(backend.artworkData == nil)

        // P1-7: Single coalesced disconnect OSD
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-c3-osd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-c3-osd-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        defer { model.shutdown() }
        #expect(model.osdMessage == nil)
        model.audioOutputDeviceManager.onStaleDeviceFallback?("missing-uid")
        let firstMessage = model.osdMessage?.text
        #expect(firstMessage == ScenaLocalized.audioOutputDisconnectedFallback)
        model.pauseAllForAudioRouteDisconnect()
        #expect(model.osdMessage?.text == firstMessage)
    }

    @Test("P2-10: nav.watch is title-cased Watch in English contract")
    func navWatchTitleCased() throws {
        let xcURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Generated/Localizable.xcstrings")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: xcURL)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        let navWatchLocs = (strings["nav.watch"]?["localizations"] as? [String: [String: Any]])
        let enVal = (navWatchLocs?["en"]?["stringUnit"] as? [String: Any])?["value"] as? String
        let zhVal = (navWatchLocs?["zh-Hans"]?["stringUnit"] as? [String: Any])?["value"] as? String
        #expect(enVal == "Watch")
        #expect(zhVal == "观看")
        #expect(strings.count >= 566)
    }
}
