import Foundation
import RatingsCore
import Testing
import zlib

private actor PosterSuggestions: IMDbSuggestionClientProtocol {
    private(set) var queries: [String] = []

    func search(query: String) async throws -> [IMDbSuggestionCandidate] {
        queries.append(query)
        switch query {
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
            let rows = Array("tconst\taverageRating\tnumVotes\ntt1160419\t8.0\t900000\ntt11126994\t9.0\t458700\n".utf8)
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
        let provisional = NetflixPosterRating(score: 9.0, votes: 458_700, verified: false)
        #expect(results == [provisional, provisional])
        #expect(await resolver.lookup(id: "1", title: "Arcane", year: nil, type: nil) == provisional)
        for _ in 0..<2 {
            #expect(await resolver.lookup(id: "2", title: "Dune", year: nil, type: nil) == nil)
        }
        #expect(await client.queries == ["Arcane", "Dune"])
        let exact = await resolver.lookup(id: "2", title: "Dune", year: 2021, type: "movie")
        #expect(exact == NetflixPosterRating(score: 8.0, votes: 900_000, verified: true))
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
            NetflixPosterMetadata(title: "Arcane", year: nil, type: "tv", cast: [id == "11" ? "Ella Purnell" : "Ella"])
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
        #expect(result?.verified == true)
        #expect(await client.queries == ["Waiting", "Arcane"])
    }
}
