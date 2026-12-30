import Foundation
import RatingsCore
import Testing
import zlib

private actor PosterSuggestions: IMDbSuggestionClientProtocol {
    private(set) var queries: [String] = []
    private var nextError: Error?
    private var paused = false
    private var blockFirst = false

    func holdFirst(_ value: Bool) { blockFirst = value }

    func failOnce(_ error: Error) { nextError = error }
    func pause(_ value: Bool) { paused = value }

    func search(query: String) async throws -> [IMDbSuggestionCandidate] {
        queries.append(query)
        let first = queries.count == 1
        while paused || (first && blockFirst) { try await Task.sleep(for: .milliseconds(5)) }
        if let error = nextError {
            nextError = nil
            throw error
        }
        switch query {
        case "神秘河", "神秘河流", "Mystic River":
            return [.init(id: "tt0327056", title: "Mystic River", year: 2003, qid: "movie", rank: 201)]
        case "Example":
            return [.init(id: "tt1160419", title: "Example", year: 2021, qid: "movie", rank: 8)]
        case "Dune":
            return [
                .init(id: "tt1160419", title: "Dune", year: 2021, qid: "movie", rank: 8),
                .init(id: "tt0087182", title: "Dune", year: 1984, qid: "movie", rank: 36)
            ]
        case "Arcane":
            return [.init(id: "tt11126994", title: "Arcane", year: 2021, qid: "tvSeries", rank: 100,
                          stars: "Hailee Steinfeld, Ella Purnell")]
        case "Waiting":
            try await Task.sleep(for: .seconds(5))
            return []
        case "Wrong title":
            return [.init(id: "tt1160419", title: "Dune", year: 2021, qid: "movie", rank: 1)]
        case "Game":
            return [.init(id: "tt1160419", title: "Game", year: 2021, qid: "videoGame", rank: 1)]
        default:
            return []
        }
    }

    func resolve(title: String, originalTitle: String?, year: Int?, mediaType: RatingMediaType) async -> IMDbSuggestionResolution {
        Issue.record("Poster lookups must not use the toolbar's fuzzy matching policy")
        return .notFound
    }
}

@Suite("Netflix poster IMDb resolution")
struct NetflixPosterResolverTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let client = PosterSuggestions()

    private func makeService(withIndex: Bool = true) throws -> RatingsService {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = IMDbRatingsDatabase(directory: directory)
        if withIndex {
            let gzURL = directory.appendingPathComponent("ratings.tsv.gz")
            let gzip = try #require(gzopen(gzURL.path, "wb"))
            let rows = Array(("tconst\taverageRating\tnumVotes\ntt1160419\t8.0\t900000\ntt11126994\t9.0\t458700\n"
                + "tt0327056\t7.9\t539611\n").utf8)
            let written = rows.withUnsafeBytes { gzwrite(gzip, $0.baseAddress, UInt32($0.count)) }
            gzclose(gzip)
            try #require(written == rows.count)
            _ = try IMDbRatingsDatabase.buildDatabaseFromGzip(
                gzURL: gzURL, outputSQLiteURL: db.dbURL,
                metadata: .init(runDate: nil, etag: nil, lastModified: nil), minRowFloor: 2
            )
        }
        return RatingsService(imdbDB: db, cacheStore: RatingsCacheStore(directory: directory), suggestionClient: client)
    }

    @Test("Coalesces poster requests and caches hits and misses outside the toolbar cache")
    func coalescing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let resolver = NetflixPosterRatings(service: service)
        async let first = resolver.lookup(id: "1", title: "Arcane", year: nil, type: nil)
        async let duplicate = resolver.lookup(id: "1", title: "Arcane", year: nil, type: nil)
        let results = await [first, duplicate]
        let provisional = NetflixPosterRating(score: 9.0, votes: 458_700, verified: false,
                                              imdbID: "tt11126994", matchedTitle: "Arcane", matchedYear: 2021)
        #expect(results == [provisional, provisional])
        #expect(await resolver.lookup(id: "1", title: "Arcane", year: nil, type: nil) == provisional)
        for _ in 0..<2 {
            #expect(await resolver.lookup(id: "2", title: "Dune", year: nil, type: nil) == nil)
        }
        #expect(await client.queries == ["Arcane", "Dune"])
        let exact = await resolver.lookup(id: "2", title: "Dune", year: 2021, type: "movie")
        #expect(exact == NetflixPosterRating(score: 8.0, votes: 900_000, verified: true,
                                            imdbID: "tt1160419", matchedTitle: "Dune", matchedYear: 2021))
        let cache = await service.cacheStore
        #expect(cache.getIDMap(normKey: "movie|dune|2021") == nil)
    }

    @Test("Title-only cards never request a made-up Netflix ID")
    func titleOnly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService()) { _ in
            Issue.record("An ID-less card cannot request public Netflix metadata")
            return nil
        }
        #expect(await resolver.lookup(id: "", title: "Arcane", year: nil, type: nil)?.verified == false)
        #expect(await resolver.lookup(id: "", title: "双城之战", year: nil, type: nil) == nil)
    }

    @Test("Rejects year, category and title conflicts, games, missing rows and invalid input")
    func mismatches() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        #expect(await resolver.lookup(id: "42", title: "Dune", year: 2022, type: "movie") == nil)
        #expect(await resolver.lookup(id: "42", title: "Dune", year: 1984, type: "movie") == nil)
        #expect(await resolver.lookup(id: "42", title: "Dune", year: 2021, type: "tv") == nil)
        #expect(await resolver.lookup(id: "42", title: "Wrong title", year: 2021, type: nil) == nil)
        #expect(await resolver.lookup(id: "42", title: "Game", year: 2021, type: nil) == nil)
        #expect(await resolver.lookup(id: "/watch/1", title: "Arcane", year: nil, type: nil) == nil)
        #expect(await resolver.lookup(id: "1", title: "Arcane", year: nil, type: "video") == nil)
        #expect(await client.queries.count == 5)
    }

    @Test("A localized series needs an exact cast match for verification without a year")
    func localized() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService()) { id in
            NetflixPosterMetadata(title: "Arcane", year: nil, type: "tv",
                                  cast: id == "11" ? ["Ella Purnell", "Hailee Steinfeld"] : ["Ella Purnell"])
        }
        let confirmed = await resolver.lookup(id: "11", title: "双城之战", year: nil, type: nil)
        #expect(confirmed?.verified == true)
        let tentative = await resolver.lookup(id: "12", title: "双城之战", year: nil, type: nil)
        #expect(tentative?.verified == false)
        #expect(await resolver.lookup(id: "13", title: "双城之战", year: nil, type: "movie") == nil)
        #expect(await client.queries == ["Arcane", "Arcane"])
    }

    @Test("Only reads a reliable existing title map and local scores when available")
    func usesExistingMap() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let cache = await service.cacheStore
        cache.saveIDMap(normKey: "movie|沙丘|2021", imdbID: "tt1160419", source: "tmdb",
                        confidence: 1, ttlSeconds: 3600)
        let resolver = NetflixPosterRatings(service: service) { _ in
            Issue.record("Existing local mapping should precede metadata requests")
            return nil
        }
        let rating = await resolver.lookup(id: "1", title: "沙丘", year: 2021, type: "movie")
        #expect(rating?.score == 8)
        #expect(await client.queries.isEmpty)
    }

    @Test("Mystic River displays before Details and is verified when the same title gains a Netflix ID")
    func localizedBillboard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let resolver = NetflixPosterRatings(service: service) { id in
            #expect(id == "60031232")
            return .init(title: "Mystic River", year: 2003, type: "movie", id: id)
        }
        let banner = NetflixPosterQuery(id: "", title: "神秘河", year: 2003, type: "movie")
        let first = await resolver.result(for: banner)
        #expect(first == .ready(.init(score: 7.9, votes: 539611, verified: false, imdbID: "tt0327056",
                                      matchedTitle: "Mystic River", matchedYear: 2003)))
        let detail = await resolver.lookup(id: "60031232", title: "神秘河", year: 2003, type: "movie")
        #expect(detail?.verified == true && detail?.imdbID == "tt0327056")
        let hits = await resolver.cached([banner, .init(id: "", title: "神秘河", year: 2010, type: "movie")])
        #expect(hits[0] == detail && hits[1] == nil)
        #expect(await client.queries == ["神秘河", "Mystic River"])
    }

    @Test("A new toolbar match supersedes a cached banner miss without repeating the search")
    func newToolbarMatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let resolver = NetflixPosterRatings(service: service)
        let banner = NetflixPosterQuery(id: "", title: "沙丘", year: 2021, type: "movie")
        #expect(await resolver.result(for: banner) == .unavailable)
        let cache = await service.cacheStore
        cache.saveIDMap(normKey: "movie|沙丘|2021", imdbID: "tt1160419", source: "imdb_suggest",
                        confidence: 0.9, ttlSeconds: 3600)
        let updated = await resolver.cached([banner])
        #expect(updated[0]?.imdbID == "tt1160419")
        #expect(await client.queries == ["沙丘"])
    }

    @Test("A missing IMDb index suppresses all poster network requests")
    func missingIndex() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService(withIndex: false)) { _ in
            Issue.record("Missing local index should suppress metadata requests")
            return nil
        }
        #expect(await resolver.lookup(id: "1", title: "沙丘", year: 2021, type: nil) == nil)
        #expect(await client.queries.isEmpty)
    }

    @Test("Cancel and reset discard in-flight results without poisoning a new session")
    func cancellation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        let current = Task { await resolver.lookup(id: "1", title: "Waiting", year: nil, type: nil) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await client.queries.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await client.queries == ["Waiting"])
        let other = Task { await resolver.lookup(id: "2", title: "Arcane", year: nil, type: nil) }
        other.cancel()
        #expect(await other.value == nil)
        await resolver.reset()
        #expect(await current.value == nil)
        let result = await resolver.lookup(id: "2", title: "Arcane", year: 2021, type: "tv")
        #expect(result?.score == 9)
        #expect(await client.queries == ["Waiting", "Arcane"])
    }

    @Test("Corrections are validated, scoped to one Netflix ID and reversible across launches")
    func corrections() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let first = NetflixPosterRatings(service: service)
        let query = NetflixPosterQuery(id: "40", title: "Arcane")
        try await first.saveOverride("https://www.imdb.com/title/tt1160419/?ref_=example", for: query.id)
        let reopened = NetflixPosterRatings(service: service)
        #expect(await reopened.override(for: query.id) == "tt1160419")
        let ratings = await reopened.cached([query, .init(id: "41", title: "Arcane")])
        #expect(ratings[0]?.userConfirmed == true && ratings[0]?.score == 8)
        #expect(ratings[1] == nil)
        #expect(await client.queries.isEmpty)
        try await reopened.saveOverride(nil, for: query.id)
        let automatic = NetflixPosterRatings(service: service)
        #expect(await automatic.override(for: query.id) == nil)
        guard case .ready(let restored) = await automatic.result(for: query) else {
            Issue.record("Failed to restore the automatic match")
            return
        }
        #expect(!restored.userConfirmed && restored.imdbID == "tt11126994")
        await #expect(throws: RatingsError.invalidResponse) { try await automatic.saveOverride("tt11126994", for: "") }
        await #expect(throws: RatingsError.invalidResponse) { try await automatic.saveOverride("nm1234567", for: "40") }
    }

    @Test("Corrections accept only IMDb IDs or HTTPS title links")
    func correctionInput() {
        #expect(NetflixPosterRatings.parsedIMDbID("  TT1234567 ") == "tt1234567")
        #expect(NetflixPosterRatings.parsedIMDbID("https://m.imdb.com/title/tt1234567/") == "tt1234567")
        for text in ["tt123", "tt1234567891234", "http://imdb.com/title/tt1234567",
                     "https://imdb.com/name/tt1234567", "https://www.imdb.com.evil.test/title/tt1234567",
                     "https://user@imdb.com/title/tt1234567", "https://imdb.com:999/title/tt1234567"] {
            #expect(NetflixPosterRatings.parsedIMDbID(text) == nil)
        }
    }

    @Test("A user correction cancels a queued automatic match for the same Netflix ID")
    func editDuringLookup() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        let query = NetflixPosterQuery(id: "1", title: "Waiting")
        let old = Task { await resolver.result(for: query) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await client.queries.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await client.queries == ["Waiting"])
        try await resolver.saveOverride("tt1160419", for: query.id)
        #expect(await old.value == .retry(1))
        let hit = await resolver.cached([query])
        #expect(hit[0]?.userConfirmed == true)
    }

    @Test("A stable title identity survives a relaunch and a changed movie year cannot borrow it")
    func persistentCache() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let query = NetflixPosterQuery(id: "135", title: "Dune", year: 2021, type: "movie")
        let first = NetflixPosterRatings(service: service)
        _ = await first.result(for: query)
        let second = NetflixPosterRatings(service: service)
        let hits = await second.cached([
            .init(id: "135", title: "Dune"),
            .init(id: "", title: "Dune", year: 2021, type: "movie"),
            .init(id: "135", title: "Dune", year: 1984, type: "movie"),
            .init(id: "135", title: "Other title"),
            .init(id: "135", title: "Dune", type: "tv"),
            .init(id: "", title: "Dune")
        ])
        #expect(hits.map { $0?.imdbID } == ["tt1160419", "tt1160419", nil, nil, nil, nil])
        #expect(await client.queries == ["Dune"])
    }

    @Test("A verified canonical movie skips alias requests and survives a language change")
    func translatedMovie() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let first = NetflixPosterRatings(service: service) { id in
            .init(title: "Dune", year: 2021, type: "movie", aliases: ["Duna", "Dunas"], id: id)
        }
        _ = await first.result(for: .init(id: "44", title: "沙丘"))
        let second = NetflixPosterRatings(service: service)
        let hits = await second.cached([
            .init(id: "44", title: "Дюна"),
            .init(id: "44", title: "Дюна", year: 1984),
            .init(id: "44", title: "Дюна", type: "tv"),
            .init(id: "", title: "Дюна", year: 2021, type: "movie"),
            .init(id: "45", title: "Дюна")
        ])
        #expect(hits.map { $0?.imdbID } == ["tt1160419", nil, nil, nil, nil])
        #expect(await client.queries == ["Dune"])
    }

    @Test("Expired cached IMDb IDs still supply local scores while a refresh is offline")
    func staleCache() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let query = NetflixPosterQuery(id: "25", title: "Arcane")
        let previous = NetflixPosterRatings(service: service, now: { Date(timeIntervalSince1970: 900_000_000) })
        _ = await previous.result(for: query)
        let current = NetflixPosterRatings(service: service)
        let cache = await current.cached([query])
        #expect(cache[0]?.stale == true && cache[0]?.score == 9)
        await client.failOnce(URLError(.notConnectedToInternet))
        guard case .ready(let stale) = await current.result(for: query),
              case .ready(let fresh) = await current.result(for: query) else {
            Issue.record("The existing score should remain visible through a transient failure")
            return
        }
        #expect(stale.stale && !fresh.stale && stale.score == fresh.score)
        #expect(await client.queries.count == 3)
    }

    @Test("No match, no local score, temporary failures and provider limits remain distinct")
    func lookupOutcomes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        #expect(await resolver.result(for: .init(id: "1", title: "Wrong title")) == .unavailable)
        #expect(await resolver.result(for: .init(id: "2", title: "Dune", year: 1984, type: "movie")) == .unrated)
        let query = NetflixPosterQuery(id: "3", title: "Arcane")
        await client.failOnce(URLError(.timedOut))
        #expect(await resolver.result(for: query) == .retry(5))
        #expect(await resolver.lookup(id: "3", title: "Arcane", year: nil, type: nil)?.score == 9)
        await client.failOnce(RatingsError.httpStatus(429))
        #expect(await resolver.result(for: .init(id: "4", title: "Limit")) == .limit(60))
        #expect(await resolver.result(for: .init(id: "5", title: "Not requested")) == .limit(60))
        #expect(await client.queries.last == "Limit")
        let hit = await resolver.cached([query])
        #expect(hit[0]?.score == 9)
    }

    @Test("A canonical episode resolves to its series and ignores later season years")
    func seriesEpisodes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let first = NetflixPosterRatings(service: service, metadata: { id, episode in
            #expect(id == "303" && episode)
            return .init(title: "Arcane", year: nil, type: "tv",
                         cast: ["Ella Purnell", "Hailee Steinfeld"], id: "202")
        })
        let episode = NetflixPosterQuery(id: "303", title: "双城之战", year: 2025, episode: true)
        #expect(episode.year == nil && episode.type == "tv")
        _ = await first.result(for: episode)
        let second = NetflixPosterRatings(service: service)
        let hits = await second.cached([episode, .init(id: "202", title: "Arcane", year: 2025, type: "tv"),
                                        .init(id: "303", title: "Chapter One", episode: true),
                                        .init(id: "202", title: "アーケイン", type: "tv")])
        #expect(hits.allSatisfy { $0?.verified == true && $0?.matchedYear == 2021 })
        #expect(await client.queries == ["Arcane"])
    }

    @Test("A pending foreground lookup precedes background cards, cached scores bypass both slots")
    func priority() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        let cached = NetflixPosterQuery(id: "1", title: "Arcane")
        _ = await resolver.result(for: cached)
        await client.pause(true)
        let blocked = [2, 3].map { i in
            Task { await resolver.result(for: .init(id: String(i), title: i == 2 ? "Cloud" : "Ocean")) }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await client.queries.count < 3, ContinuousClock.now < deadline { await Task.yield() }
        let back = Task { await resolver.result(for: .init(id: "4", title: "Background"), priority: 1) }
        let front = Task { await resolver.result(for: .init(id: "5", title: "Foreground"), priority: 10) }
        let hits = await resolver.cached([cached])
        try await Task.sleep(for: .milliseconds(30))
        blocked[0].cancel()
        let queued = ContinuousClock.now + .seconds(2)
        while await client.queries.count < 4, ContinuousClock.now < queued { await Task.yield() }
        await client.pause(false)
        #expect(hits[0]?.score == 9)
        for job in blocked { _ = await job.value }
        _ = await back.value
        _ = await front.value
        let order = await client.queries
        #expect(Array(order.suffix(2)) == ["Foreground", "Background"])
    }

    @Test("A slow title-only reply cannot downgrade a previously verified hover result")
    func hoverWins() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let resolver = NetflixPosterRatings(service: service)
        let query = NetflixPosterQuery(id: "70", title: "Example")
        await client.holdFirst(true)
        let slow = Task { await resolver.result(for: query) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await client.queries.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        let detail = await resolver.result(for: .init(id: "70", title: "Example", year: 2021, type: "movie"))
        await client.holdFirst(false)
        let result = await slow.value
        #expect(result == detail)
        let reopened = NetflixPosterRatings(service: service)
        let saved = await reopened.cached([query])
        #expect(saved[0]?.verified == true)
    }

    @Test("Invalid correction data survives failed changes, and saved decisions stay in memory")
    func invalidCorrections() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = NetflixPosterRatings(service: try makeService())
        let file = directory.appendingPathComponent("netflix-poster-corrections-v1.json")
        try await resolver.saveOverride("tt1160419", for: "60")
        for original in ["not JSON", #"{"60":"tt1160419","61":"bad"}"#] {
            try Data(original.utf8).write(to: file)
            await #expect(throws: (any Error).self) { try await resolver.saveOverride("tt11126994", for: "62") }
            #expect(try String(contentsOf: file, encoding: .utf8) == original)
            #expect(await resolver.override(for: "60") == "tt1160419")
            #expect(await resolver.override(for: "62") == nil)
        }
    }

    @Test("New directories are created and failed correction writes do not report success")
    func correctionDirectory() async throws {
        let nested = directory.appendingPathComponent("new")
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try makeService()
        let custom = RatingsService(imdbDB: .init(directory: nested), cacheStore: await service.cacheStore)
        let resolver = NetflixPosterRatings(service: custom)
        try await resolver.saveOverride("tt1160419", for: "60")
        let reopened = NetflixPosterRatings(service: custom)
        #expect(await reopened.override(for: "60") == "tt1160419")
        try FileManager.default.moveItem(at: nested, to: directory.appendingPathComponent("backup"))
        try Data("not a directory".utf8).write(to: nested)
        await #expect(throws: (any Error).self) { try await resolver.saveOverride(nil, for: "60") }
        #expect(await resolver.override(for: "60") == "tt1160419")
    }
}
