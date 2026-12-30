import Foundation
import RatingsCore
@testable import ScenaApp
import ScenaEngine
import StreamingChannelsPlugin
import Testing
import zlib

private final class PosterStubSuggestionClient: IMDbSuggestionClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let result: IMDbSuggestionResolution

    init(result: IMDbSuggestionResolution) {
        self.result = result
    }

    var callCount: Int { lock.withLock { calls } }

    func search(query: String) async throws -> [IMDbSuggestionCandidate] {
        lock.withLock { calls += 1 }
        if case .matched(let c) = result { return [c] }
        if case .ambiguous(let list) = result { return list }
        return []
    }

    func resolve(
        title: String,
        originalTitle: String?,
        year: Int?,
        mediaType: RatingMediaType
    ) async -> IMDbSuggestionResolution {
        lock.withLock { calls += 1 }
        return result
    }
}

private final class PosterMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bodies: [String: Data] = [:]

    static func register(id: String, body: Data) {
        lock.withLock { bodies[id] = body }
    }

    static func unregister(id: String) {
        lock.withLock { _ = bodies.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme?.lowercased() == "https"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Test-Poster-Mock") ?? ""
        let body = Self.lock.withLock { Self.bodies[id] }
        guard let body else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["ETag": "\"v1\""])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("scena-poster-rating-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeGzipData(_ content: String) throws -> Data {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("poster-imdb-\(UUID().uuidString).gz")
    defer { try? FileManager.default.removeItem(at: temp) }
    let bytes = Array(content.utf8)
    guard let gz = gzopen(temp.path, "wb") else {
        throw RatingsError.corruptData("gzopen failed")
    }
    let written = bytes.withUnsafeBytes { gzwrite(gz, $0.baseAddress, UInt32($0.count)) }
    gzclose(gz)
    guard written == bytes.count else {
        throw RatingsError.corruptData("short gzwrite")
    }
    return try Data(contentsOf: temp)
}

@Suite("Watch History Official Poster Backfill & Rating Badges Tests")
struct WatchHistoryPosterAndRatingTests {
    @Test("RatingsCacheStore migrates v1 to v2 idempotently, preserves user_pins/caches, and reads/writes poster_url")
    func cacheStoreV1ToV2MigrationPreservesData() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent(RatingsCacheStore.fileName)
        let nowSec = Int64(Date().timeIntervalSince1970)
        let expSec = nowSec + 86_400 * 30
        let bridge = try ScenaCoreBridge.requireShared()
        _ = try bridge.dispatch(
            op: "ratings_cache.seed_v1_schema",
            payload: [
                "dbPath": dbURL.path,
                "userVersion": 1,
                "pins": [[
                    "subjectKey": "file:/movies/ray.mkv",
                    "imdbId": "tt18270542",
                    "doubanId": "123456",
                    "doubanScore": 7.8,
                    "doubanVotes": 1000,
                    "lockedAtEpoch": nowSec
                ]],
                "idMaps": [[
                    "normKey": "movie|ray gunn|0",
                    "imdbId": "tt18270542",
                    "source": "imdb_suggest",
                    "confidence": 0.9,
                    "fetchedAtEpoch": nowSec,
                    "expiresAtEpoch": expSec
                ]],
                "douban": [[
                    "normKey": "movie|ray gunn|0",
                    "doubanId": "123456",
                    "title": "Ray Gunn",
                    "rating": 7.8,
                    "votes": 1000,
                    "source": "api",
                    "status": "hit",
                    "fetchedAtEpoch": nowSec,
                    "expiresAtEpoch": expSec
                ]],
                "tmdb": [[
                    "cacheKey": "tmdb:1",
                    "payloadJson": "{\"ok\":true}",
                    "fetchedAtEpoch": nowSec,
                    "expiresAtEpoch": expSec
                ]]
            ]
        )

        let store = RatingsCacheStore(directory: dir)
        #expect(store.lastError == nil)
        #expect(!store.isReadOnlyDueToNewerSchema)
        #expect(store.getPin(subjectKey: "file:/movies/ray.mkv")?.imdbID == "tt18270542")
        #expect(store.getDoubanCache(normKey: "movie|ray gunn|0")?.rating == 7.8)
        #expect(store.getTMDbCache(cacheKey: "tmdb:1") == "{\"ok\":true}")

        let legacyRow = try #require(store.getIDMap(normKey: "movie|ray gunn|0"))
        #expect(legacyRow.imdbID == "tt18270542")
        #expect(legacyRow.posterURL == nil)

        // Write HTTPS poster URL, verify read back and COALESCE preservation when posterURL is omitted.
        let poster = "https://m.media-amazon.com/images/M/raygunn.jpg"
        store.saveIDMap(
            normKey: "movie|ray gunn|0",
            imdbID: "tt18270542",
            tmdbID: 99,
            source: "imdb_suggest",
            confidence: 0.9,
            ttlSeconds: 3600,
            posterURL: poster
        )
        #expect(store.getIDMap(normKey: "movie|ray gunn|0")?.posterURL == poster)

        // Non-HTTPS or nil updates must not overwrite the existing cached poster URL.
        store.saveIDMap(
            normKey: "movie|ray gunn|0",
            imdbID: "tt18270542",
            tmdbID: 100,
            source: "tmdb",
            confidence: 0.95,
            ttlSeconds: 3600,
            posterURL: "http://insecure.example.com/poster.jpg"
        )
        #expect(store.getIDMap(normKey: "movie|ray gunn|0")?.posterURL == poster)
        #expect(store.getIDMap(normKey: "movie|ray gunn|0")?.tmdbID == 100)

        // Re-opening migrated v2 DB is idempotent and bumps user_version to 2.
        let reopened = RatingsCacheStore(directory: dir)
        #expect(reopened.getIDMap(normKey: "movie|ray gunn|0")?.posterURL == poster)
        let uvData = try bridge.dispatch(op: "ratings_cache.user_version", payload: ["dbPath": dbURL.path])
        #expect((uvData["userVersion"] as? NSNumber)?.intValue == 2)
    }

    @Test("RatingsService exposes posterURL from IMDbSuggestionCandidate and backfills legacy cached row once")
    func serviceExposesAndBackfillsPosterURL() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockID = "poster-svc-\(UUID().uuidString)"
        defer { PosterMockURLProtocol.unregister(id: mockID) }
        let gz = try makeGzipData("""
        tconst\taverageRating\tnumVotes
        tt18270542\t7.4\t12000
        tt36408401\t7.4\t8000
        """)
        PosterMockURLProtocol.register(id: mockID, body: gz)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PosterMockURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Test-Poster-Mock": mockID]
        let db = IMDbRatingsDatabase(directory: dir, minRowFloor: 2, session: URLSession(configuration: config))
        _ = try await db.refresh()

        let cache = RatingsCacheStore(directory: dir)
        // Fresh fetch captures and persists posterURL.
        let cliffPoster = "https://m.media-amazon.com/images/M/cliff.jpg"
        let cliffStub = PosterStubSuggestionClient(result: .matched(
            IMDbSuggestionCandidate(
                id: "tt36408401",
                title: "The Further Mis-Adventures of Cliff Booth",
                year: 2026,
                qid: "movie",
                rank: 500,
                imageURL: cliffPoster
            )
        ))
        let cliffService = RatingsService(imdbDB: db, cacheStore: cache, suggestionClient: cliffStub)
        let cliffPayload = await cliffService.resolve(
            RatingsQuery(title: "The Further Mis-Adventures of Cliff Booth", mediaType: .movie),
            includePoster: true
        )
        #expect(cliffPayload.imdbID == "tt36408401")
        #expect(cliffPayload.imdbRating == 7.4)
        #expect(cliffPayload.posterURL?.absoluteString == cliffPoster)
        #expect(cliffStub.callCount == 1)
        #expect(cache.getIDMap(normKey: "movie|further mis adventures of cliff booth|0")?.posterURL == cliffPoster)

        // Subsequent call with includePoster: true serves cached poster with zero network call.
        let cliffCached = await cliffService.resolve(
            RatingsQuery(title: "The Further Mis-Adventures of Cliff Booth", mediaType: .movie),
            includePoster: true
        )
        #expect(cliffCached.posterURL?.absoluteString == cliffPoster)
        #expect(cliffStub.callCount == 1)

        // Legacy cached v1 row with NULL poster_url does NOT hit network when includePoster is false,
        // backfills once when includePoster is true, and never re-fetches afterward.
        let rayPoster = "https://m.media-amazon.com/images/M/ray.jpg"
        cache.saveIDMap(
            normKey: "movie|ray gunn|0",
            imdbID: "tt18270542",
            tmdbID: nil,
            source: "imdb_suggest",
            confidence: 0.9,
            ttlSeconds: 86_400 * 30,
            posterURL: nil
        )
        let rayStub = PosterStubSuggestionClient(result: .matched(
            IMDbSuggestionCandidate(
                id: "tt18270542",
                title: "Ray Gunn",
                year: 2026,
                qid: "movie",
                rank: 400,
                imageURL: rayPoster
            )
        ))
        let rayService = RatingsService(imdbDB: db, cacheStore: cache, suggestionClient: rayStub)

        let noPosterCall = await rayService.resolve(RatingsQuery(title: "Ray Gunn", mediaType: .movie))
        #expect(noPosterCall.imdbRating == 7.4)
        #expect(noPosterCall.posterURL == nil)
        #expect(rayStub.callCount == 0)

        let backfilled = await rayService.resolve(RatingsQuery(title: "Ray Gunn", mediaType: .movie), includePoster: true)
        #expect(backfilled.posterURL?.absoluteString == rayPoster)
        #expect(rayStub.callCount == 1)
        #expect(cache.getIDMap(normKey: "movie|ray gunn|0")?.posterURL == rayPoster)

        let secondBackfillCheck = await rayService.resolve(RatingsQuery(title: "Ray Gunn", mediaType: .movie), includePoster: true)
        #expect(secondBackfillCheck.posterURL?.absoluteString == rayPoster)
        #expect(rayStub.callCount == 1)
    }

    @Test("isFairPlayDRMCinemaHost matches major DRM cinema hosts and excludes non-DRM/spoofed hosts")
    func fairPlayDRMCinemaHostMatching() throws {
        let drmURLs = [
            "https://netflix.com/watch/81234567",
            "https://www.netflix.com/watch/81234567",
            "https://primevideo.com/detail/abc",
            "https://www.primevideo.com/gp/video/detail/abc",
            "https://tv.apple.com/us/movie/test",
            "https://www.disneyplus.com/video/123",
            "https://www.hulu.com/watch/123",
            "https://play.max.com/video/watch/123",
            "https://play.hbomax.com/feature/123",
            "https://www.paramountplus.com/movies/video/123"
        ]
        for raw in drmURLs {
            let url = try #require(URL(string: raw))
            #expect(WebChannelSessionPool.isFairPlayDRMCinemaHost(url), "Expected DRM host for \(raw)")
        }

        let nonDRMURLs = [
            "https://www.youtube.com/watch?v=abc",
            "https://www.bilibili.com/video/BV1xx",
            "https://evilnetflix.com/watch/123",
            "https://netflix.com.evil.com/watch/123",
            "https://example.com/"
        ]
        for raw in nonDRMURLs {
            let url = try #require(URL(string: raw))
            #expect(!WebChannelSessionPool.isFairPlayDRMCinemaHost(url), "Expected non-DRM host for \(raw)")
        }
    }

    @Test("WatchHistoryStore.attachOfficialPosterPNG writes poster_<sha>.png, replaces legacy snapshot, and persists")
    @MainActor
    func attachOfficialPosterPNGReplacesLegacyFrame() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = WatchHistoryStore(appSupportDir: dir)
        let entryID = WatchHistoryStore.channelEntryID(pluginID: "com.scenaplayer.plugin.netflix", contentID: "81234567")
        _ = store.record(
            id: entryID,
            sourcePluginID: "com.scenaplayer.plugin.netflix",
            sourceKind: .webChannel,
            title: "Ray Gunn",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/watch/81234567"
        )
        let legacyName = try #require(store.saveThumbnailPNG(Data([0x89, 0x50, 0x4E, 0x47, 0x01]), forEntryID: entryID))
        let legacyURL = store.thumbsDirectoryURL.appendingPathComponent(legacyName)
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))
        let revBefore = store.thumbnailRevision

        let posterBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(store.attachOfficialPosterPNG(posterBytes, forEntryID: entryID))
        let expectedName = WatchHistoryStore.officialPosterFilename(for: entryID)
        #expect(expectedName.hasPrefix("poster_"))
        #expect(expectedName.hasSuffix(".png"))

        let updated = try #require(store.entry(id: entryID))
        #expect(updated.artworkPathOrURL == expectedName)
        #expect(store.thumbnailRevision == revBefore + 1)
        #expect(FileManager.default.fileExists(atPath: store.thumbsDirectoryURL.appendingPathComponent(expectedName).path))
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))

        let reloaded = WatchHistoryStore(appSupportDir: dir)
        #expect(reloaded.entry(id: entryID)?.artworkPathOrURL == expectedName)

        // Empty data and unknown IDs fail cleanly.
        #expect(!reloaded.attachOfficialPosterPNG(Data(), forEntryID: entryID))
        #expect(!reloaded.attachOfficialPosterPNG(posterBytes, forEntryID: "channel:missing:1"))
        reloaded.setHistoryPaused(true)
        #expect(!reloaded.attachOfficialPosterPNG(posterBytes, forEntryID: entryID))
    }

    @Test("AppModel.makeHistoryRatingsQuery cleans web titles, parses local files, and skips generic channel names")
    @MainActor
    func historyRatingsQueryConstruction() throws {
        let netflix = WatchHistoryEntry(
            id: "channel:com.scenaplayer.plugin.netflix:1",
            sourcePluginID: "com.scenaplayer.plugin.netflix",
            sourceKind: .webChannel,
            title: "Watch Ray Gunn | Netflix",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/watch/1"
        )
        let webQuery = try #require(AppModel.makeHistoryRatingsQuery(for: netflix, channelName: "Netflix", isCNChannel: false))
        #expect(webQuery.title == "Ray Gunn")
        #expect(webQuery.mediaType == .movie)
        #expect(webQuery.subjectKey == netflix.id)

        let generic = WatchHistoryEntry(
            id: "channel:com.scenaplayer.plugin.netflix:home",
            sourcePluginID: "com.scenaplayer.plugin.netflix",
            sourceKind: .webChannel,
            title: "Netflix",
            subtitle: "Netflix",
            resumeTarget: "https://www.netflix.com/browse"
        )
        #expect(AppModel.makeHistoryRatingsQuery(for: generic, channelName: "Netflix", isCNChannel: false) == nil)

        let localMovie = WatchHistoryEntry(
            id: "file:/movies/Inception.2010.1080p.BluRay.mkv",
            sourcePluginID: "com.scenaplayer.plugin.library",
            sourceKind: .local,
            title: "Inception.2010.1080p.BluRay",
            resumeTarget: "/movies/Inception.2010.1080p.BluRay.mkv"
        )
        let localQuery = try #require(AppModel.makeHistoryRatingsQuery(for: localMovie, channelName: nil, isCNChannel: false))
        #expect(localQuery.title == "Inception")
        #expect(localQuery.year == 2010)
        #expect(localQuery.mediaType == .movie)
        #expect(localQuery.subjectKey == localMovie.id)
    }
}
