import Foundation
@testable import LibraryPlugin
@testable import PodcastsPlugin
@testable import RatingsCore
@testable import ScenaApp
@testable import ScenaEngine
@testable import ScenaPluginSDK
@testable import StreamingChannelsPlugin
import Testing
@testable import TubeWallCore
@testable import TubeWallPlugin
import WebChannelCore
import WebKit

private final class ForgeMockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        let statusCode: Int
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (URLRequest) -> Response] = [:]

    static func register(id: String, handler: @escaping @Sendable (URLRequest) -> Response) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        _ = lock.withLock { handlers.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Forge-Mock-ID") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let res = handler(request)
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: res.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: res.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class ForgeInMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: String?
    init(_ value: String?) { self.storage = value }
    func get(account: String) -> String? { lock.withLock { storage } }
    func set(_ secret: String, account: String) throws { lock.withLock { storage = secret } }
    func delete(account: String) throws { lock.withLock { storage = nil } }
}

private actor ForgeSequencedSuggestionClient: IMDbSuggestionClientProtocol {
    private var startedFirst: Bool = false
    private var firstContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func waitForFirstStart() async {
        if startedFirst { return }
        await withCheckedContinuation { firstContinuation = $0 }
    }

    func releaseFirst() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func search(query: String) async throws -> [IMDbSuggestionCandidate] { [] }

    func resolve(
        title: String,
        originalTitle: String?,
        year: Int?,
        mediaType: RatingMediaType
    ) async -> IMDbSuggestionResolution {
        if !startedFirst {
            startedFirst = true
            firstContinuation?.resume()
            firstContinuation = nil
            await withCheckedContinuation { releaseContinuation = $0 }
            return .matched(IMDbSuggestionCandidate(id: "tt1111111", title: title, year: year ?? 1999, qid: "movie", rank: 10))
        }
        return .matched(IMDbSuggestionCandidate(id: "tt2222222", title: title, year: year, qid: "movie", rank: 10))
    }
}

private func makeForgeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeForgeMockSession(id: String) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ForgeMockURLProtocol.self]
    config.httpAdditionalHeaders = ["X-Forge-Mock-ID": id]
    config.httpShouldSetCookies = false
    return URLSession(configuration: config)
}

@Suite("Forge Unforged Codebase Regression Suite (#3567)")
struct ForgeUnforgedRegressionTests {
    @Test("RatingsCacheStore hits SQLITE_BUSY during quick_check on DELETE-journal DB, preserves pins, and backs up WAL/SHM atomically")
    func ratingsCacheLockVsCorrupt() throws {
        let dir = try makeForgeTempDir("forge-cache-lock")
        defer { try? FileManager.default.removeItem(at: dir) }

        var dbPath = ""
        do {
            let initial = RatingsCacheStore(directory: dir)
            dbPath = initial.dbURL.path
            initial.savePin(RatingsCachePin(subjectKey: "file:/keep.mp4", imdbID: "tt1375666"))
            #expect(initial.getPin(subjectKey: "file:/keep.mp4")?.imdbID == "tt1375666")
            initial.close()
        }

        // Switch to rollback-journal DELETE mode so BEGIN EXCLUSIVE blocks PRAGMA quick_check itself with SQLITE_BUSY.
        let bridge = try ScenaCoreBridge.requireShared()
        let lockData = try bridge.dispatch(op: "ratings_cache.hold_exclusive_lock", payload: ["dbPath": dbPath])
        let lockID = try #require(lockData["lockId"] as? String)

        let busyStore = RatingsCacheStore(directory: dir)
        #expect(busyStore.lastError?.contains("non-corruption error (5)") == true)
        #expect(busyStore.getPin(subjectKey: "file:/keep.mp4") == nil)
        let entriesWhileBusy = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!entriesWhileBusy.contains { $0.contains("ratings_cache.corrupt.") })

        _ = try bridge.dispatch(op: "ratings_cache.release_lock", payload: ["lockId": lockID])

        let reopened = RatingsCacheStore(directory: dir)
        #expect(reopened.lastError == nil)
        #expect(reopened.getPin(subjectKey: "file:/keep.mp4")?.imdbID == "tt1375666")

        // Corrupt main DB + sidecar WAL/SHM must all be backed up.
        let corruptDir = try makeForgeTempDir("forge-cache-corrupt")
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let base = corruptDir.appendingPathComponent(RatingsCacheStore.fileName)
        try Data("NOT SQLITE".utf8).write(to: base)
        try Data("WAL".utf8).write(to: URL(fileURLWithPath: base.path + "-wal"))
        try Data("SHM".utf8).write(to: URL(fileURLWithPath: base.path + "-shm"))

        let recovered = RatingsCacheStore(directory: corruptDir)
        #expect(recovered.lastError != nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: corruptDir.path)
        #expect(files.contains { $0.contains("ratings_cache.corrupt.") && $0.hasSuffix(".sqlite") })
        #expect(files.contains { $0.contains("ratings_cache.corrupt.") && $0.hasSuffix(".sqlite-wal") })
        #expect(files.contains { $0.contains("ratings_cache.corrupt.") && $0.hasSuffix(".sqlite-shm") })

        // Verify partial backup failure throws, cleans up partial copy, and leaves originals intact.
        let failDir = try makeForgeTempDir("forge-cache-backup-fail")
        defer { try? FileManager.default.removeItem(at: failDir) }
        let origDB = failDir.appendingPathComponent(RatingsCacheStore.fileName)
        let origWAL = URL(fileURLWithPath: origDB.path + "-wal")
        try Data("ORIG_DB".utf8).write(to: origDB)
        try Data("ORIG_WAL".utf8).write(to: origWAL)
        let backupBase = failDir.appendingPathComponent("ratings_cache.corrupt.collision.sqlite")
        // Pre-create a conflicting -wal destination so main DB copies then -wal copy fails.
        try Data("BLOCKER".utf8).write(to: URL(fileURLWithPath: backupBase.path + "-wal"))

        #expect(throws: (any Error).self) {
            _ = try RatingsCacheStore.backupCorruptFiles(dbURL: origDB, backupBase: backupBase)
        }
        #expect(!FileManager.default.fileExists(atPath: backupBase.path))
        #expect(try Data(contentsOf: origDB) == Data("ORIG_DB".utf8))
        #expect(try Data(contentsOf: origWAL) == Data("ORIG_WAL".utf8))
    }

    @Test("IMDbSuggestionClient checks CJK on current query only, defers cross-script, and returns error on exact-query failure")
    func imdbBilingualExactTitlePriority() async throws {
        // Direct selectMatch with Latin currentQuery must NOT trigger CJK fallback even if originalTitle is CJK.
        let crossScript = IMDbSuggestionCandidate(id: "tt9999999", title: "Random Guess", year: 2023, qid: "tvSeries", rank: 100)
        let latinDecision = IMDbSuggestionClient.selectMatch(
            candidates: [crossScript],
            title: "3 Body Problem",
            originalTitle: "三体",
            year: 2024,
            mediaType: .tv,
            currentQuery: "3 Body Problem"
        )
        #expect(latinDecision == .notFound)

        let mockID = "imdb-bilingual-\(UUID().uuidString)"
        ForgeMockURLProtocol.register(id: mockID) { request in
            let urlText = (request.url?.absoluteString ?? "").lowercased()
            if urlText.contains("body") {
                return .init(
                    statusCode: 200,
                    body: Data(#"{"d":[{"id":"tt13016388","l":"3 Body Problem","qid":"tvSeries","rank":50,"y":2024}]}"#.utf8)
                )
            }
            return .init(
                statusCode: 200,
                body: Data(#"{"d":[{"id":"tt20242042","l":"Three-Body","qid":"tvSeries","rank":120,"y":2023}]}"#.utf8)
            )
        }
        defer { ForgeMockURLProtocol.unregister(id: mockID) }

        let client = IMDbSuggestionClient(
            session: makeForgeMockSession(id: mockID),
            minSpacingSeconds: 0,
            sleepHandler: { _ in }
        )
        let resolution = await client.resolve(
            title: "三体",
            originalTitle: "3 Body Problem",
            year: 2024,
            mediaType: .tv
        )
        if case .matched(let cand) = resolution {
            #expect(cand.id == "tt13016388")
        } else {
            Issue.record("Expected exact-title match tt13016388, got \(resolution)")
        }

        // If the exact-title query errors (HTTP 500), return .error instead of fuzzy CJK cross-script guess.
        let errMockID = "imdb-err-\(UUID().uuidString)"
        ForgeMockURLProtocol.register(id: errMockID) { request in
            let urlText = (request.url?.absoluteString ?? "").lowercased()
            if urlText.contains("body") {
                return .init(statusCode: 500, body: Data())
            }
            return .init(
                statusCode: 200,
                body: Data(#"{"d":[{"id":"tt20242042","l":"Three-Body","qid":"tvSeries","rank":120,"y":2024}]}"#.utf8)
            )
        }
        defer { ForgeMockURLProtocol.unregister(id: errMockID) }

        let errClient = IMDbSuggestionClient(
            session: makeForgeMockSession(id: errMockID),
            minSpacingSeconds: 0,
            sleepHandler: { _ in }
        )
        let errResolution = await errClient.resolve(
            title: "三体",
            originalTitle: "3 Body Problem",
            year: 2024,
            mediaType: .tv
        )
        if case .error = errResolution {
            // Expected transient error instead of caching fuzzy guess.
        } else {
            Issue.record("Expected transient .error on failed exact-title lookup, got \(errResolution)")
        }
    }

    @Test("RatingsService keeps concurrent title-only and year-bearing reprobes distinct in inFlight dedup")
    func ratingsServiceInFlightDedupIncludesYear() async throws {
        let dir = try makeForgeTempDir("forge-inflight-dedup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = RatingsCacheStore(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let db = IMDbRatingsDatabase(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let stub = ForgeSequencedSuggestionClient()
        let service = RatingsService(imdbDB: db, cacheStore: cache, suggestionClient: stub)

        let titleOnlyQuery = RatingsQuery(
            subjectKey: "web:ch:dune",
            title: "Dune",
            year: nil,
            mediaType: .movie
        )
        let yearQuery = RatingsQuery(
            subjectKey: "web:ch:dune",
            title: "Dune",
            year: 2021,
            mediaType: .movie
        )

        let firstTask = Task { await service.resolve(titleOnlyQuery) }
        await stub.waitForFirstStart()
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(2))
            await stub.releaseFirst()
        }
        let yearResult = await service.resolve(yearQuery)
        watchdog.cancel()
        await stub.releaseFirst()
        let firstResult = await firstTask.value

        #expect(firstResult.imdbID == "tt1111111")
        #expect(yearResult.imdbID == "tt2222222")
    }

    @Test("RatingsService includes NFO rating and vote fields in inFlight dedup key")
    func ratingsServiceInFlightDedupIncludesNFOFields() async throws {
        let dir = try makeForgeTempDir("forge-inflight-nfo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = RatingsCacheStore(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let db = IMDbRatingsDatabase(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let stub = ForgeSequencedSuggestionClient()
        let service = RatingsService(imdbDB: db, cacheStore: cache, suggestionClient: stub)

        let q1 = RatingsQuery(
            subjectKey: "file:/movie.mkv",
            title: "Arrival",
            year: 2016,
            mediaType: .movie,
            nfoIMDbRating: 6.5,
            nfoIMDbVotes: 100,
            nfoDoubanRating: 7.0,
            nfoDoubanVotes: 200
        )
        let q2 = RatingsQuery(
            subjectKey: "file:/movie.mkv",
            title: "Arrival",
            year: 2016,
            mediaType: .movie,
            nfoIMDbRating: 8.9,
            nfoIMDbVotes: 50_000,
            nfoDoubanRating: 9.1,
            nfoDoubanVotes: 40_000
        )

        let firstTask = Task { await service.resolve(q1) }
        await stub.waitForFirstStart()
        let watchdog = Task {
            try? await Task.sleep(for: .seconds(2))
            await stub.releaseFirst()
        }
        let secondResult = await service.resolve(q2)
        watchdog.cancel()
        await stub.releaseFirst()
        let firstResult = await firstTask.value

        #expect(firstResult.imdbRating == 6.5)
        #expect(firstResult.imdbVotes == 100)
        #expect(firstResult.doubanRating == 7.0)
        #expect(secondResult.imdbRating == 8.9)
        #expect(secondResult.imdbVotes == 50_000)
        #expect(secondResult.doubanRating == 9.1)
    }

    @Test("RatingsService.resolveWatchAvailability preserves negative IMDb TTL instead of inflating to 30 days")
    func resolveWatchAvailabilityPreservesNegativeTTL() async throws {
        let dir = try makeForgeTempDir("forge-neg-ttl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockID = "tmdb-neg-ttl-\(UUID().uuidString)"
        ForgeMockURLProtocol.register(id: mockID) { request in
            let path = request.url?.path ?? ""
            if path.contains("/search/movie") {
                return .init(
                    statusCode: 200,
                    body: Data(#"{"results":[{"id":603,"title":"The Matrix","release_date":"1999-03-31"}]}"#.utf8)
                )
            }
            return .init(statusCode: 200, body: Data(#"{"id":603,"results":{}}"#.utf8))
        }
        defer { ForgeMockURLProtocol.unregister(id: mockID) }

        let cache = RatingsCacheStore(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let db = IMDbRatingsDatabase(directory: dir.appendingPathComponent("ratings", isDirectory: true))
        let tmdb = TMDbClient(
            appSupportDir: dir,
            secretStore: ForgeInMemorySecretStore("test-key"),
            session: makeForgeMockSession(id: mockID),
            ratingsCacheStore: cache
        )
        let service = RatingsService(imdbDB: db, cacheStore: cache, tmdbClient: tmdb)

        let normKey = MediaIdentityNormalizer.normalizedKey(kind: "movie", title: "The Matrix", year: 1999)
        let now = Date()
        cache.saveIDMap(
            normKey: normKey,
            imdbID: nil,
            tmdbID: nil,
            source: "imdb_suggest",
            confidence: 0.0,
            ttlSeconds: 3600,
            now: now
        )
        let before = try #require(cache.getIDMap(normKey: normKey, now: now))

        _ = await service.resolveWatchAvailability(
            title: "The Matrix",
            year: 1999,
            mediaType: .movie,
            region: "US"
        )

        let after = try #require(cache.getIDMap(normKey: normKey, now: now))
        #expect(after.imdbID == nil)
        #expect(after.tmdbID == 603)
        #expect(abs(after.expiresAt.timeIntervalSince(before.expiresAt)) < 10)
        #expect(after.expiresAt.timeIntervalSince(now) < RatingsService.missTTLSeconds)
    }

    @Test("PlaybackSession clears embedded subtitle track when secondary switches away from .embedded")
    @MainActor
    func secondarySubtitleClearsEmbeddedTrack() {
        let session = PlaybackSession(mpvSearchPaths: ["/nonexistent/libmpv.2.dylib"])
        let emb = EmbeddedSubtitleOption(id: "e1", displayName: "English")
        let ext = ExternalSubtitleTrack(
            id: "ext-zh",
            url: URL(fileURLWithPath: "/tmp/zh.srt"),
            displayName: "Chinese",
            format: .srt,
            cues: [SubtitleCue(id: 1, startTime: 0, endTime: 10, text: "你好")]
        )
        session.seedExternalSubtitlesForTesting([ext])
        session.setSecondaryEmbeddedSubtitleForTesting(
            embedded: [emb],
            primary: .off,
            secondary: .embedded("e1")
        )
        #expect(session.avBackend.lastRequestedEmbeddedSubtitleID == "e1")

        session.selectSecondarySubtitle(.off)
        #expect(session.avBackend.lastRequestedEmbeddedSubtitleID == nil)

        session.selectSecondarySubtitle(.embedded("e1"))
        #expect(session.avBackend.lastRequestedEmbeddedSubtitleID == "e1")

        session.selectSecondarySubtitle(.external("ext-zh"))
        #expect(session.avBackend.lastRequestedEmbeddedSubtitleID == nil)
    }

    @Test("WebChannelSessionPool clears blocked host on region switch and ignores subframe metadata spoofing")
    @MainActor
    func webChannelBlockedHostAndIframeGuard() throws {
        let dir = try makeForgeTempDir("forge-webchannel-prefs")
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefs = WebChannelPreferencesStore(fileURL: dir.appendingPathComponent("web-channels.json"))
        let pool = WebChannelSessionPool(preferencesStore: prefs, observeSystemLifecycle: false)
        let desc = WebChannelDescriptor(
            id: "com.test.channel",
            name: "Test Channel",
            systemImage: "tv",
            homeURL: "https://example.com/",
            allowedHosts: ["example.com"],
            authHosts: ["example.com"],
            regionPresets: [
                WebChannelRegionPreset(id: "us", label: "US", homeURL: "https://example.com/us", allowedHosts: ["example.com"]),
                WebChannelRegionPreset(id: "jp", label: "JP", homeURL: "https://example.com/jp", allowedHosts: ["example.com"])
            ]
        )

        let state = pool.state(for: desc)
        state.lastError = "Blocked"
        state.lastBlockedHost = "evil.example.net"
        state.lastBlockedURL = URL(string: "https://evil.example.net/")
        pool.selectRegion("jp", for: desc)
        #expect(state.lastBlockedHost == nil)
        #expect(state.lastBlockedURL == nil)

        state.nowPlayingTitle = "Legit Main Title"
        state.nowPlayingArtist = "Legit Artist"
        state.mediaCurrentTime = 42
        state.mediaDuration = 120
        pool.markChannelActive(desc.id)
        pool.handleMediaScriptMessage([
            "event": "playing",
            "playing": true,
            "audible": true,
            "title": "Spoofed Iframe Title",
            "artist": "Spoofed Artist",
            "currentTime": 999,
            "duration": 1000
        ], for: desc.id, isMainFrame: false)
        #expect(state.nowPlayingTitle == "Legit Main Title")
        #expect(state.nowPlayingArtist == "Legit Artist")
        #expect(state.mediaCurrentTime == 42)
        #expect(state.mediaDuration == 120)
        #expect(pool.isAnyChannelPlaying)
        pool.releaseAllSessions()
    }

    @Test("ExternalStdioPlugin skips media.inspect for resolver-only plugins")
    @MainActor
    func externalStdioResolverOnlySkipsInspect() async throws {
        let dir = try makeForgeTempDir("forge-stdio-cap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = dir.appendingPathComponent("inspected")
        let exec = dir.appendingPathComponent("bin/resolver")
        try FileManager.default.createDirectory(at: exec.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = "#!/bin/sh\ntouch '\(marker.path)'\nexit 0\n"
        try Data(script.utf8).write(to: exec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)

        let manifest = PluginManifest(
            id: "com.test.resolveronly",
            name: "Resolver Only",
            version: "1.0.0",
            summary: "No overlay or inspector capability.",
            kind: .externalStdio,
            capabilities: [.urlResolver],
            executablePath: "bin/resolver"
        )
        let plugin = ExternalStdioPlugin(
            manifest: manifest,
            manifestURL: dir.appendingPathComponent("plugin.json"),
            pluginDirectoryURL: dir
        )
        plugin.state.errorMessage = "stale"
        plugin.mediaDidChange(url: URL(fileURLWithPath: "/tmp/video.mp4"))
        await plugin.waitForPendingInspection()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(plugin.state.errorMessage == nil)
        #expect(!plugin.state.isInspecting)
    }

    @Test("PodcastStore resets .downloading on load and excludes previewFixtureFeed from saveToDisk")
    @MainActor
    func podcastStoreResetsDownloadingAndExcludesPreviewFixtures() throws {
        let dir = try makeForgeTempDir("forge-podcast-load")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ep = PodcastEpisode(
            showID: "s1",
            guid: "g1",
            title: "Ep 1",
            audioURL: "https://example.com/ep1.mp3",
            downloadState: .downloading(progress: 0.45)
        )
        let show = PodcastShow(
            id: "s1",
            feedURL: "https://example.com/feed.xml",
            title: "Show 1",
            episodes: [ep]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode([show])
        try data.write(to: dir.appendingPathComponent("subscriptions.json"))

        let store = PodcastStore(storageDirectory: dir)
        #expect(store.shows.first?.episodes.first?.downloadState == .notDownloaded)

        let fixtureURL = dir.appendingPathComponent("preview.rss")
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Preview Fixture</title><link>https://example.com</link><description>Test</description>
        <item><guid>p1</guid><title>Ep Preview</title><enclosure url="https://example.com/p1.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """
        try Data(rss.utf8).write(to: fixtureURL)
        let previewShow = try store.previewFixtureFeed(from: fixtureURL)
        store.setPreferredPlaybackRate(1.5, forShowID: previewShow.id)

        let reloaded = PodcastStore(storageDirectory: dir)
        #expect(reloaded.shows.map(\.id) == ["s1"])
    }

    @Test("PodcastStore.previewFixtureFeed leaves existing non-preview subscription untouched and persisted")
    @MainActor
    func podcastPreviewFixturePreservesExistingSubscription() throws {
        let dir = try makeForgeTempDir("forge-podcast-preserve")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixtureURL = dir.appendingPathComponent("same.rss")
        let rss = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Fixture Title</title><link>https://example.com</link><description>Fixture</description>
        <item><guid>p1</guid><title>Ep Fixture</title><enclosure url="https://example.com/p1.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """
        try Data(rss.utf8).write(to: fixtureURL)
        let parsed = try PodcastFeedParser.parseLocalFixture(fileURL: fixtureURL)

        let existing = PodcastShow(
            id: parsed.id,
            feedURL: parsed.feedURL,
            title: "Original Subscribed Title",
            episodes: [
                PodcastEpisode(showID: parsed.id, guid: "real-1", title: "Real Episode", audioURL: "https://example.com/real.mp3")
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([existing]).write(to: dir.appendingPathComponent("subscriptions.json"))

        let store = PodcastStore(storageDirectory: dir)
        let returned = try store.previewFixtureFeed(from: fixtureURL)
        #expect(returned.title == "Original Subscribed Title")
        #expect(returned.episodes.map(\.guid) == ["real-1"])
        #expect(store.selectedShowID == existing.id)

        store.saveToDisk()
        let reloaded = PodcastStore(storageDirectory: dir)
        #expect(reloaded.shows.first?.title == "Original Subscribed Title")
        #expect(reloaded.shows.first?.episodes.map(\.guid) == ["real-1"])
    }

    @Test("WallStageController.updateFavoritesDirectory clears pending undo and resyncs launchd plist")
    @MainActor
    func wallFavoritesDirChangeClearsUndoAndResyncsLaunchd() throws {
        let dirA = try makeForgeTempDir("forge-wall-a")
        let dirB = try makeForgeTempDir("forge-wall-b")
        let supportDir = try makeForgeTempDir("forge-wall-sup")
        let plistURL = supportDir.appendingPathComponent("com.scenaplayer.tubewall.plist")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: supportDir)
        }

        let controller = WallStageController(
            favoritesRootDirectory: dirA,
            tasteProfileURL: supportDir.appendingPathComponent("taste.json"),
            feedSupportDirectory: supportDir,
            hasInjectedFavoritesRoot: true,
            launchdPlistURL: plistURL,
            allowLaunchctl: false
        )
        controller.feedsDoc.scheduleEnabled = true
        controller.feedsDoc.feeds = [
            FeedItemConfig(name: "Daily", queryOrURL: "https://example.com/list", dailyCount: 9, maxHeight: 1080, enabled: true)
        ]
        var launchctlCalls: [[String]] = []
        controller.launchctlRunner = { args in
            launchctlCalls.append(args)
            return 0
        }

        let videoA = dirA.appendingPathComponent("clip.mp4")
        try Data("video".utf8).write(to: videoA)
        let tile = WallTileController(id: "t1", url: videoA)
        defer { tile.teardown() }
        controller.moveTileToTrash(tile: tile)
        #expect(controller.undoRecord != nil)

        controller.updateFavoritesDirectory(dirB.appendingPathComponent("Favorites", isDirectory: true))
        #expect(controller.undoRecord == nil)
        #expect(controller.favoritesStore.rootDirectory.standardizedFileURL == dirB.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: plistURL.path))
        let plistText = try String(contentsOf: plistURL, encoding: .utf8)
        #expect(plistText.contains(dirB.appendingPathComponent("Feeds").path))
    }

    @Test("WallStageController.updateFavoritesDirectory rolls back store and path when launchd sync fails")
    @MainActor
    func wallFavoritesDirChangeRollsBackOnLaunchdFailure() throws {
        let dirA = try makeForgeTempDir("forge-wall-rb-a")
        let dirB = try makeForgeTempDir("forge-wall-rb-b")
        let supportDir = try makeForgeTempDir("forge-wall-rb-sup")
        let plistURL = supportDir.appendingPathComponent("com.scenaplayer.tubewall.plist")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: supportDir)
        }

        let controller = WallStageController(
            favoritesRootDirectory: dirA,
            tasteProfileURL: supportDir.appendingPathComponent("taste.json"),
            feedSupportDirectory: supportDir,
            hasInjectedFavoritesRoot: true,
            launchdPlistURL: plistURL,
            allowLaunchctl: false
        )
        controller.feedsDoc.scheduleEnabled = true
        controller.feedsDoc.feeds = [
            FeedItemConfig(name: "Daily", queryOrURL: "https://example.com/list", dailyCount: 9, maxHeight: 1080, enabled: true)
        ]
        controller.launchctlRunner = { args in
            args.first == "bootstrap" ? 1 : 0
        }
        let originalPath = controller.favoritesDirPath

        controller.updateFavoritesDirectory(dirB.appendingPathComponent("Favorites", isDirectory: true))
        #expect(controller.favoritesStore.rootDirectory.standardizedFileURL == dirA.standardizedFileURL)
        #expect(controller.favoritesDirPath == originalPath)
    }

    @Test("AppModel shares TMDbClient with LibraryStore, keys ratings by showTitle, and clears stale ratings")
    @MainActor
    func appModelSharedTMDbAndRatingsReset() async throws {
        let dir = try makeForgeTempDir("forge-appmodel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaultsName = "scena.forge.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: dir, userDefaults: defaults)
        #expect(model.libraryPlugin.store.tmdbClient === model.ratingsService.tmdbClient)

        let url = URL(string: "https://www.netflix.com/watch/1")!
        let ep1 = WebChannelMediaIdentity(kind: "tv", title: "Pilot", showTitle: "Show A", year: 2024, canonicalURL: url, isCNChannel: false, source: "title")
        let ep2 = WebChannelMediaIdentity(kind: "tv", title: "Pilot", showTitle: "Show B", year: 2024, canonicalURL: url, isCNChannel: false, source: "title")
        #expect(AppModel.ratingLookupKey(for: ep1) != AppModel.ratingLookupKey(for: ep2))

        let chID = "com.scenaplayer.plugin.netflix"
        model.webChannelRatingsByChannelID[chID] = RatingDisplayPayload(
            status: .ok,
            title: "Stale",
            year: 2020,
            mediaType: .tv,
            imdbID: "tt0000001",
            imdbRating: 7.5,
            imdbVotes: 100,
            imdbURL: URL(string: "https://www.imdb.com/title/tt0000001/"),
            doubanID: nil,
            doubanRating: nil,
            doubanVotes: nil,
            doubanURL: nil,
            doubanSearchURL: RatingLinkValidator.doubanSearchURL(title: "Stale"),
            doubanStatus: .disabled,
            ordering: .imdbFirst,
            imdbIndexPresent: false,
            resolutionSource: "test"
        )
        model.handleWebChannelMediaIdentity(channelID: chID, identity: ep1)
        #expect(model.webChannelRatingsByChannelID[chID] == nil)
        model.webChannelRatingTasksByChannelID[chID]?.cancel()
    }

    @Test("LibraryStore audioExtensions matches PlaybackFormatSupport.audioOnlyExtensions exactly")
    func libraryStoreAudioExtensionParity() {
        #expect(LibraryStore.audioExtensions == PlaybackFormatSupport.audioOnlyExtensions)
        #expect(LibraryStore.audioExtensions.contains("aac"))
        #expect(!LibraryStore.audioExtensions.contains("ogg"))
        #expect(!LibraryStore.audioExtensions.contains("opus"))
        #expect(LibraryStore.mediaKind(forExtension: "aac") == .audio)
    }
}
