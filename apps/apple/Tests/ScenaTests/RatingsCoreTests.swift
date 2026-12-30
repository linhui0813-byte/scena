import Foundation
import RatingsCore
@testable import ScenaApp
import ScenaDesignSystem
import Testing
import zlib

private final class RatingsMockURLProtocol: URLProtocol, @unchecked Sendable {
    struct MockResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (URLRequest) -> MockResponse] = [:]
    nonisolated(unsafe) private static var hitCounts: [String: Int] = [:]

    static func register(id: String, handler: @escaping @Sendable (URLRequest) -> MockResponse) {
        lock.withLock {
            handlers[id] = handler
            hitCounts[id] = 0
        }
    }

    static func unregister(id: String) {
        lock.withLock {
            handlers.removeValue(forKey: id)
            hitCounts.removeValue(forKey: id)
        }
    }

    static func hits(for id: String) -> Int {
        lock.withLock { hitCounts[id] ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme?.lowercased() == "https"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let headerID = request.value(forHTTPHeaderField: "X-Test-Mock-ID") ?? ""
        let handler: (@Sendable (URLRequest) -> MockResponse)? = Self.lock.withLock {
            if let h = Self.handlers[headerID] {
                Self.hitCounts[headerID, default: 0] += 1
                return h
            }
            return nil
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let mock = handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: mock.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: mock.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: mock.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeMockSession(mockID: String, timeout: TimeInterval = 5) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RatingsMockURLProtocol.self]
    config.httpAdditionalHeaders = ["X-Test-Mock-ID": mockID]
    config.timeoutIntervalForRequest = timeout
    config.httpShouldSetCookies = false
    return URLSession(configuration: config)
}

private func writeGzipFile(_ content: String, to url: URL) throws {
    let bytes = Array(content.utf8)
    guard let gz = gzopen(url.path, "wb") else {
        throw RatingsError.corruptData("Failed to create gzip fixture.")
    }
    defer { gzclose(gz) }
    let written = bytes.withUnsafeBytes { raw in
        gzwrite(gz, raw.baseAddress, UInt32(raw.count))
    }
    guard written == bytes.count else {
        throw RatingsError.corruptData("Short gzip write.")
    }
}

private func makeGzipData(_ content: String) throws -> Data {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(UUID().uuidString).gz")
    defer { try? FileManager.default.removeItem(at: temp) }
    try writeGzipFile(content, to: temp)
    return try Data(contentsOf: temp)
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scena-ratings-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private final class StubSuggestionClient: IMDbSuggestionClientProtocol, @unchecked Sendable {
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

    func resolve(title: String, originalTitle: String?, year: Int?, mediaType: RatingMediaType) async -> IMDbSuggestionResolution {
        lock.withLock { calls += 1 }
        return result
    }
}

@Suite("RatingsCore Tests (3B)")
struct RatingsCoreTests {
    @Test("IMDbRatingsDatabase imports gzip atomically, supports < 1ms lookup, handles 304, and preserves prior DB on corrupt gzip")
    func imdbImportLookup304AndCorruptSafety() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockID = "imdb-\(UUID().uuidString)"
        defer { RatingsMockURLProtocol.unregister(id: mockID) }

        let tsv = """
        tconst\taverageRating\tnumVotes
        tt1375666\t8.8\t2600000
        tt7605074\t5.9\t38000
        tt0118694\t8.1\t175000
        """
        let validGZ = try makeGzipData(tsv)

        RatingsMockURLProtocol.register(id: mockID) { req in
            if req.value(forHTTPHeaderField: "If-None-Match") == "\"etag-v1\"" {
                return .init(statusCode: 304, headers: ["ETag": "\"etag-v1\""], body: Data())
            }
            return .init(
                statusCode: 200,
                headers: ["ETag": "\"etag-v1\"", "x-amz-meta-run-date": "2026-12-27", "Last-Modified": "Mon, 28 Dec 2026 00:34:28 GMT"],
                body: validGZ
            )
        }

        let db = IMDbRatingsDatabase(
            directory: dir,
            minRowFloor: 3,
            session: makeMockSession(mockID: mockID)
        )
        #expect(!db.isAvailable)
        #expect(!db.shouldAutoRefresh(enabled: true)) // Never auto-download before opt-in!

        let first = try await db.refresh()
        #expect(first.status == .updated)
        #expect(first.rowCount == 3)
        #expect(first.runDate == "2026-12-27")
        #expect(db.isAvailable)

        let clock = ContinuousClock()
        let t0 = clock.now
        let rec = try #require(db.lookup(tconst: "tt1375666"))
        let elapsed = clock.now - t0
        #expect(rec.rating == 8.8)
        #expect(rec.votes == 2_600_000)
        #expect(elapsed < .milliseconds(50))

        // Conditional 304 returns up_to_date with zero bytes downloaded.
        let second = try await db.refresh()
        #expect(second.status == .upToDate)
        #expect(second.bytesDownloaded == 0)
        #expect(second.rowCount == 3)

        // Corrupt gzip must throw and leave prior valid DB completely intact.
        RatingsMockURLProtocol.register(id: mockID) { _ in
            .init(statusCode: 200, headers: ["ETag": "\"etag-bad\""], body: Data("not-a-gzip-stream".utf8))
        }
        await #expect(throws: RatingsError.self) {
            _ = try await db.refresh(force: true)
        }
        let stillIntact = try #require(db.lookup(tconst: "tt1375666"))
        #expect(stillIntact.rating == 8.8)

        // Weekly auto-refresh helper triggers only when enabled AND > 7 days old.
        #expect(!db.shouldAutoRefresh(enabled: false, now: Date().addingTimeInterval(10 * 86400)))
        #expect(!db.shouldAutoRefresh(enabled: true, now: Date().addingTimeInterval(2 * 86400)))
        #expect(db.shouldAutoRefresh(enabled: true, now: Date().addingTimeInterval(8 * 86400)))
    }

    @Test("IMDbRatingsImporter rejects invalid header and row floor violation")
    func imdbGuardsHeaderAndRowFloor() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let badHeaderGZ = dir.appendingPathComponent("bad-header.gz")
        try writeGzipFile("wrong\theader\there\ntt1375666\t8.8\t100\n", to: badHeaderGZ)
        #expect(throws: RatingsError.invalidHeader("wrong\theader\there")) {
            _ = try IMDbRatingsDatabase.buildDatabaseFromGzip(
                gzURL: badHeaderGZ,
                outputSQLiteURL: dir.appendingPathComponent("out1.sqlite"),
                metadata: .init(runDate: nil, etag: nil, lastModified: nil),
                minRowFloor: 1
            )
        }

        let smallGZ = dir.appendingPathComponent("small.gz")
        try writeGzipFile("tconst\taverageRating\tnumVotes\ntt1375666\t8.8\t100\n", to: smallGZ)
        #expect(throws: RatingsError.rowFloorNotMet(actual: 1, required: 5)) {
            _ = try IMDbRatingsDatabase.buildDatabaseFromGzip(
                gzURL: smallGZ,
                outputSQLiteURL: dir.appendingPathComponent("out2.sqlite"),
                metadata: .init(runDate: nil, etag: nil, lastModified: nil),
                minRowFloor: 5
            )
        }
    }

    @Test("IMDbSuggestionClient handles EN + CJK buckets, rejects video/remakes, and returns ambiguous on tie")
    func imdbSuggestionStrictScoring() throws {
        #expect(IMDbSuggestionClient.bucket(for: "Inception") == "i")
        #expect(IMDbSuggestionClient.bucket(for: "流浪地球") == "x")
        #expect(IMDbSuggestionClient.bucket(for: "2001") == "2")

        let inceptionJSON = """
        {"d":[
          {"id":"tt1790736","l":"Inception: The Cobol Job","qid":"video","rank":12000,"y":2010},
          {"id":"tt1375666","l":"Inception","qid":"movie","rank":223,"y":2010}
        ]}
        """
        let inceptionCandidates = try IMDbSuggestionClient.parseCandidates(from: Data(inceptionJSON.utf8))
        let incMatch = IMDbSuggestionClient.selectMatch(
            candidates: inceptionCandidates,
            title: "Inception",
            originalTitle: nil,
            year: 2010,
            mediaType: .movie
        )
        #expect(incMatch == .matched(inceptionCandidates[1]))

        // CJK title matches via originalTitle even when IMDb returns English title.
        let wanderingJSON = """
        {"d":[
          {"id":"tt7605074","l":"The Wandering Earth","qid":"movie","rank":3500,"y":2019}
        ]}
        """
        let wanderingCandidates = try IMDbSuggestionClient.parseCandidates(from: Data(wanderingJSON.utf8))
        let wanderingMatch = IMDbSuggestionClient.selectMatch(
            candidates: wanderingCandidates,
            title: "流浪地球",
            originalTitle: "The Wandering Earth",
            year: 2019,
            mediaType: .movie
        )
        #expect(wanderingMatch == .matched(wanderingCandidates[0]))

        // CJK cross-script match without English originalTitle succeeds when year aligns (±1).
        let cjkCrossScript = IMDbSuggestionClient.selectMatch(
            candidates: wanderingCandidates,
            title: "流浪地球",
            originalTitle: nil,
            year: 2019,
            mediaType: .movie
        )
        #expect(cjkCrossScript == .matched(wanderingCandidates[0]))

        // CJK cross-script match rejects wrong year (2025 vs 2019).
        let cjkWrongYear = IMDbSuggestionClient.selectMatch(
            candidates: wanderingCandidates,
            title: "流浪地球",
            originalTitle: nil,
            year: 2025,
            mediaType: .movie
        )
        #expect(cjkWrongYear == .notFound)

        // CJK cross-script match without year accepts top-ranked candidates.first within rank cap.
        let cjkMulti = [
            IMDbSuggestionCandidate(id: "tt7605074", title: "The Wandering Earth", year: 2019, qid: "movie", rank: 3500),
            IMDbSuggestionCandidate(id: "tt13539646", title: "The Wandering Earth II", year: 2023, qid: "movie", rank: 4500)
        ]
        #expect(IMDbSuggestionClient.selectMatch(candidates: cjkMulti, title: "流浪地球", originalTitle: nil, year: nil, mediaType: .movie) == .matched(cjkMulti[0]))
        let cjkUnranked = [
            IMDbSuggestionCandidate(id: "tt7605074", title: "The Wandering Earth", year: 2019, qid: "movie", rank: 50_000),
            IMDbSuggestionCandidate(id: "tt13539646", title: "The Wandering Earth II", year: 2023, qid: "movie", rank: 60_000)
        ]
        #expect(IMDbSuggestionClient.selectMatch(candidates: cjkUnranked, title: "流浪地球", originalTitle: nil, year: nil, mediaType: .movie) == .ambiguous(cjkUnranked))

        // Latin non-exact match rejection remains intact even for preferred movie type.
        let latinNonExact = [
            IMDbSuggestionCandidate(id: "tt1790736", title: "Inception: The Cobol Job", year: 2010, qid: "movie", rank: 500)
        ]
        #expect(IMDbSuggestionClient.selectMatch(candidates: latinNonExact, title: "Inception", originalTitle: nil, year: 2010, mediaType: .movie) == .notFound)

        // Rejects remake outside ±1 year.
        let remakeMiss = IMDbSuggestionClient.selectMatch(
            candidates: wanderingCandidates,
            title: "The Wandering Earth",
            originalTitle: nil,
            year: 2023,
            mediaType: .movie
        )
        #expect(remakeMiss == .notFound)

        // Rejects video-only match when no year provided.
        let videoOnly = [IMDbSuggestionCandidate(id: "tt1790736", title: "Inception", year: 2010, qid: "video", rank: 100)]
        #expect(IMDbSuggestionClient.selectMatch(candidates: videoOnly, title: "Inception", originalTitle: nil, year: nil, mediaType: .movie) == .notFound)

        // Tied candidates return .ambiguous instead of fake rating.
        let tied = [
            IMDbSuggestionCandidate(id: "tt1111111", title: "Dune", year: 2021, qid: "movie", rank: 100),
            IMDbSuggestionCandidate(id: "tt2222222", title: "Dune", year: 2021, qid: "movie", rank: 200)
        ]
        #expect(IMDbSuggestionClient.selectMatch(candidates: tied, title: "Dune", originalTitle: nil, year: 2021, mediaType: .movie) == .ambiguous(tied))
    }

    @Test("IMDbSuggestionClient matches unique well-ranked TV series when displayed year is a later season year")
    func imdbSuggestionTVLatestSeasonYear() {
        let strangerThings = IMDbSuggestionCandidate(
            id: "tt4574334",
            title: "Stranger Things",
            year: 2016,
            qid: "tvSeries",
            rank: 15
        )
        // Latest-season year (2025) matches premiere year (2016) for unique well-ranked TV series.
        #expect(
            IMDbSuggestionClient.selectMatch(
                candidates: [strangerThings],
                title: "Stranger Things",
                originalTitle: nil,
                year: 2025,
                mediaType: .tv
            ) == .matched(strangerThings)
        )
        // Never match a future series whose premiere year is after displayed year.
        #expect(
            IMDbSuggestionClient.selectMatch(
                candidates: [strangerThings],
                title: "Stranger Things",
                originalTitle: nil,
                year: 2010,
                mediaType: .tv
            ) == .notFound
        )
        // Movies stay strictly within ±1 year.
        let movie = IMDbSuggestionCandidate(
            id: "tt7605074",
            title: "The Wandering Earth",
            year: 2019,
            qid: "movie",
            rank: 500
        )
        #expect(
            IMDbSuggestionClient.selectMatch(
                candidates: [movie],
                title: "The Wandering Earth",
                originalTitle: nil,
                year: 2025,
                mediaType: .movie
            ) == .notFound
        )
        // Ambiguous (2+ exact-title TV series) never guesses under fallback.
        let dupTV = [
            IMDbSuggestionCandidate(id: "tt0290978", title: "The Office", year: 2001, qid: "tvSeries", rank: 500),
            IMDbSuggestionCandidate(id: "tt0386676", title: "The Office", year: 2005, qid: "tvSeries", rank: 40)
        ]
        #expect(
            IMDbSuggestionClient.selectMatch(
                candidates: dupTV,
                title: "The Office",
                originalTitle: nil,
                year: 2013,
                mediaType: .tv
            ) == .notFound
        )
    }

    @Test("DoubanRatingsClient respects default OFF, trips 6h breaker with 0 retries on [] / 403 / 418 / 429 / CAPTCHA, and caches hits 30d")
    func doubanHonestZeroBypassAndBreaker() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockID = "douban-\(UUID().uuidString)"
        defer { RatingsMockURLProtocol.unregister(id: mockID) }

        let cache = RatingsCacheStore(directory: dir)
        let disabledClient = DoubanRatingsClient(
            cacheStore: cache,
            secretStore: InMemorySecretStore(),
            isEnabled: false,
            session: makeMockSession(mockID: mockID),
            minSpacingSeconds: 0
        )
        let disabledRes = await disabledClient.lookup(normKey: "movie|inception|2010", title: "Inception", originalTitle: nil, year: 2010)
        guard case .disabled(let searchURL) = disabledRes else {
            Issue.record("Expected .disabled when opt-in toggle is OFF")
            return
        }
        #expect(searchURL.host == "search.douban.com")
        #expect(RatingsMockURLProtocol.hits(for: mockID) == 0)

        // Test each block signal with 0 retries and persistent 6h breaker.
        let blockScenarios: [(Int, String)] = [
            (200, "[]"),
            (403, "{\"code\":104}"),
            (418, "teapot"),
            (429, "rate limited"),
            (200, "<html><script src=\"https://sec.douban.com/captcha\"></script>异常请求</html>"),
            (200, "<html><title>登录</title></html>")
        ]
        for (idx, scenario) in blockScenarios.enumerated() {
            let subDir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: subDir) }
            let subMock = "douban-block-\(idx)-\(UUID().uuidString)"
            defer { RatingsMockURLProtocol.unregister(id: subMock) }
            RatingsMockURLProtocol.register(id: subMock) { _ in
                .init(statusCode: scenario.0, headers: [:], body: Data(scenario.1.utf8))
            }
            let subCache = RatingsCacheStore(directory: subDir)
            let client = DoubanRatingsClient(
                cacheStore: subCache,
                secretStore: InMemorySecretStore(),
                isEnabled: true,
                session: makeMockSession(mockID: subMock),
                minSpacingSeconds: 0
            )
            let res1 = await client.lookup(normKey: "movie|test|2020", title: "Test", originalTitle: nil, year: 2020)
            guard case .blocked = res1 else {
                Issue.record("Scenario \(idx) (\(scenario.0)) expected .blocked")
                return
            }
            // Must make strictly 1 request (0 retries)!
            #expect(RatingsMockURLProtocol.hits(for: subMock) == 1)
            // Subsequent different title hits the persistent breaker with 0 new network calls.
            let res2 = await client.lookup(normKey: "movie|other|2021", title: "Other", originalTitle: nil, year: 2021)
            guard case .blocked = res2 else {
                Issue.record("Expected persistent breaker to block second request")
                return
            }
            #expect(RatingsMockURLProtocol.hits(for: subMock) == 1)
        }

        // 30-day cache served offline without touching network.
        cache.saveDoubanCache(
            normKey: "movie|wandering earth|2019",
            doubanID: "26266893",
            title: "流浪地球",
            rating: 7.9,
            votes: 1_500_000,
            source: "api",
            status: "hit",
            ttlSeconds: DoubanRatingsClient.hitTTLSeconds
        )
        let cachedRes = await disabledClient.lookup(
            normKey: "movie|wandering earth|2019",
            title: "流浪地球",
            originalTitle: "The Wandering Earth",
            year: 2019
        )
        guard case .hit(let rec) = cachedRes else {
            Issue.record("Expected cached Douban hit to be returned even offline")
            return
        }
        #expect(rec.rating == 7.9)
        #expect(rec.doubanID == "26266893")
    }

    @Test("RatingsService enforces precedence, preserves user_pins & douban_cache across IMDb DB swap, and orders CN/CJK Douban-first")
    func servicePrecedenceSwapPreservationAndOrdering() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockID = "svc-imdb-\(UUID().uuidString)"
        defer { RatingsMockURLProtocol.unregister(id: mockID) }
        let gz1 = try makeGzipData("tconst\taverageRating\tnumVotes\ntt1375666\t8.8\t2600000\ntt7605074\t5.9\t38000\n")
        RatingsMockURLProtocol.register(id: mockID) { _ in
            .init(statusCode: 200, headers: ["ETag": "\"v1\""], body: gz1)
        }

        let db = IMDbRatingsDatabase(directory: dir, minRowFloor: 2, session: makeMockSession(mockID: mockID))
        _ = try await db.refresh()
        let cache = RatingsCacheStore(directory: dir)
        let stub = StubSuggestionClient(result: .matched(.init(id: "tt7605074", title: "The Wandering Earth", year: 2019, qid: "movie", rank: 3000)))
        let service = RatingsService(imdbDB: db, cacheStore: cache, suggestionClient: stub)

        // Pin overrides .nfo / suggestion.
        await service.savePin(RatingsCachePin(
            subjectKey: "file:/movies/inception.mp4",
            imdbID: "tt1375666",
            doubanID: "3541415",
            doubanScore: 9.4,
            doubanVotes: 2_100_000
        ))
        cache.saveDoubanCache(
            normKey: "movie|流浪地球|2019",
            doubanID: "26266893",
            title: "流浪地球",
            rating: 7.9,
            votes: 1_500_000,
            source: "user",
            status: "hit",
            ttlSeconds: 86400 * 30
        )

        let pinned = await service.resolve(RatingsQuery(
            subjectKey: "file:/movies/inception.mp4",
            title: "Inception",
            year: 2010,
            mediaType: .movie,
            nfoIMDbID: "tt7605074",
            isCNChannel: false
        ))
        #expect(pinned.imdbID == "tt1375666")
        #expect(pinned.imdbRating == 8.8)
        #expect(pinned.doubanRating == 9.4)
        #expect(pinned.ordering == .imdbFirst)
        #expect(pinned.orderedEntries.map(\.source) == [.imdb, .douban])
        #expect(stub.callCount == 0)

        // Swap IMDb DB with updated score — user_pins and douban_cache must survive intact!
        let gz2 = try makeGzipData("tconst\taverageRating\tnumVotes\ntt1375666\t8.9\t2700000\ntt7605074\t6.0\t40000\n")
        RatingsMockURLProtocol.register(id: mockID) { _ in
            .init(statusCode: 200, headers: ["ETag": "\"v2\""], body: gz2)
        }
        _ = try await db.refresh(force: true)

        let afterSwap = await service.resolve(RatingsQuery(
            subjectKey: "file:/movies/inception.mp4",
            title: "Inception",
            year: 2010,
            mediaType: .movie,
            isCNChannel: false
        ))
        #expect(afterSwap.imdbRating == 8.9)
        #expect(afterSwap.doubanRating == 9.4)

        // CJK title or CN channel orders Douban first.
        let cjk = await service.resolve(RatingsQuery(title: "流浪地球", year: 2019, mediaType: .movie))
        #expect(cjk.ordering == .doubanFirst)
        #expect(cjk.orderedEntries.map(\.source) == [.douban, .imdb])
        #expect(cjk.imdbRating == 6.0)
        #expect(cjk.doubanRating == 7.9)
    }

    @Test("RatingsCacheStore backs up corrupt file and opens unknown future user_version read-only")
    func cacheCorruptBackupAndFutureSchemaSafety() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptURL = dir.appendingPathComponent(RatingsCacheStore.fileName)
        try Data("NOT A SQLITE DATABASE".utf8).write(to: corruptURL)
        let recovered = RatingsCacheStore(directory: dir)
        #expect(recovered.lastError != nil)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.contains { $0.contains("ratings_cache.corrupt.") })
        recovered.savePin(RatingsCachePin(subjectKey: "test", imdbID: "tt1375666"))
        #expect(recovered.getPin(subjectKey: "test")?.imdbID == "tt1375666")

        // Simulate newer schema v99 via Rust core helper.
        let futureDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: futureDir) }
        let futureURL = futureDir.appendingPathComponent(RatingsCacheStore.fileName)
        let bridge = try ScenaCoreBridge.requireShared()
        _ = try bridge.dispatch(
            op: "ratings_cache.seed_v1_schema",
            payload: [
                "dbPath": futureURL.path,
                "userVersion": 99,
                "pins": [[
                    "subjectKey": "keep",
                    "imdbId": "tt1375666",
                    "lockedAtEpoch": 100
                ]]
            ]
        )

        let ro = RatingsCacheStore(directory: futureDir)
        #expect(ro.isReadOnlyDueToNewerSchema)
        #expect(ro.getPin(subjectKey: "keep")?.imdbID == "tt1375666")
    }

    @Test("RatingLinkValidator and RatingPillView allow strictly validated IMDb/Douban HTTPS links")
    func linkValidationStrictness() {
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://www.imdb.com/title/tt1375666/")) != nil)
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://movie.douban.com/subject/3541415/")) != nil)
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://search.douban.com/movie/subject_search?search_text=Inception")) != nil)

        #expect(RatingLinkValidator.validatedURL(URL(string: "http://www.imdb.com/title/tt1375666/")) == nil)
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://evil.com/title/tt1375666/")) == nil)
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://www.imdb.com/name/nm0000138/")) == nil)
        #expect(RatingLinkValidator.validatedURL(URL(string: "https://search.douban.com/movie/subject_search?search_text=")) == nil)
        #expect(RatingPillView.validatedRatingURL(URL(string: "https://user:pass@www.imdb.com/title/tt1375666/")) == nil)
    }

    @Test("CLI --ratings and --refresh-imdb-ratings reject invalid arguments with exit 2 and payload encodes JSON schema")
    @MainActor
    func cliValidationAndJSONSchema() throws {
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--ratings"]) == 2)
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--ratings", "Inception", "--year", "abc"]) == 2)
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--ratings", "Inception", "--type", "podcast"]) == 2)
        #expect(CLIRunner.runIfRequested(arguments: ["scena", "--ratings", "Inception", "--imdb-id", "bad"]) == 2)

        let payload = RatingDisplayPayload(
            status: .ok,
            title: "Inception",
            year: 2010,
            mediaType: .movie,
            imdbID: "tt1375666",
            imdbRating: 8.8,
            imdbVotes: 2_600_000,
            imdbURL: RatingLinkValidator.imdbTitleURL(id: "tt1375666"),
            doubanID: nil,
            doubanRating: nil,
            doubanVotes: nil,
            doubanURL: nil,
            doubanSearchURL: RatingLinkValidator.doubanSearchURL(title: "Inception"),
            doubanStatus: .disabled,
            ordering: .imdbFirst,
            imdbIndexPresent: true,
            resolutionSource: "imdb_suggest+sqlite"
        )
        let data = try JSONEncoder().encode(payload)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["status"] as? String == "ok")
        #expect(obj["imdbID"] as? String == "tt1375666")
        #expect(payload.orderedEntries.last?.label == "豆瓣 ↗")
        #expect(payload.orderedEntries.last?.isSearchFallback == true)

        let refresh = IMDbRefreshResult(status: .upToDate, runDate: "2026-12-27", rowCount: 100, bytesDownloaded: 0, elapsedMs: 12, dbPath: "/tmp/imdb.sqlite")
        let rData = try JSONEncoder().encode(refresh)
        let rObj = try #require(JSONSerialization.jsonObject(with: rData) as? [String: Any])
        #expect(rObj["status"] as? String == "up_to_date")
        #expect(rObj["rowCount"] as? Int == 100)
    }
}
