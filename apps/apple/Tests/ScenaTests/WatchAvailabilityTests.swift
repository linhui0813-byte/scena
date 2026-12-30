import Foundation
@testable import LibraryPlugin
@testable import RatingsCore
@testable import ScenaApp
import ScenaDesignSystem
@testable import StreamingChannelsPlugin
import Testing
import WebChannelCore

private final class MockTMDbWatchURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responseJSON: String = "{}"
    nonisolated(unsafe) static var statusCode: Int = 200
    nonisolated(unsafe) static var requestCount: Int = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        let url = request.url ?? URL(string: "https://api.themoviedb.org/3/movie/603/watch/providers")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.responseJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    var value: String?
    init(_ value: String?) { self.value = value }
    func get(account: String) -> String? { value }
    func set(_ secret: String, account: String) throws { value = secret }
    func delete(account: String) throws { value = nil }
}

@Suite("Watch Availability, IMDb DOM Parsing, TMDb Providers & Toolbar Defaults")
struct WatchAvailabilityTests {
    @Test("StreamingProviderMapper maps known services, enforces word boundary for Max, and builds HTTPS search URLs")
    func providerMappingAndSafeURLs() {
        let netflix = StreamingProviderMapper.mapRawProvider(
            name: "Netflix standard with Ads",
            offerKind: .subscription,
            title: "The Matrix",
            rawURL: URL(string: "https://www.imdb.com/offsite/?page-action=offsite-netflix")
        )
        #expect(netflix.scenaChannelPluginID == "com.scenaplayer.plugin.netflix")
        #expect(netflix.symbolKey == "netflix")
        #expect(netflix.webURL?.host == "www.netflix.com")
        #expect(netflix.webURL?.scheme == "https")

        let prime = StreamingProviderMapper.mapRawProvider(name: "Amazon Prime Video", offerKind: .subscription, title: "Dune")
        #expect(prime.scenaChannelPluginID == "com.scenaplayer.plugin.primevideo")
        #expect(prime.symbolKey == "primevideo")

        let apple = StreamingProviderMapper.mapRawProvider(name: "Apple TV+", offerKind: .rent, title: "Severance")
        #expect(apple.scenaChannelPluginID == "com.scenaplayer.plugin.appletv")

        let hbo = StreamingProviderMapper.mapRawProvider(name: "HBO Max", offerKind: .subscription, title: "The Wire")
        #expect(hbo.scenaChannelPluginID == "com.scenaplayer.plugin.max")

        let cinemax = StreamingProviderMapper.mapRawProvider(name: "Cinemax", offerKind: .subscription, title: "Banshee")
        #expect(cinemax.scenaChannelPluginID == nil)

        let tencent = StreamingProviderMapper.mapRawProvider(name: "腾讯视频", offerKind: .subscription, title: "三体")
        #expect(tencent.scenaChannelPluginID == "com.scenaplayer.plugin.tencentvideo")
        #expect(tencent.symbolKey == "tencent-video")

        let insecure = WatchAvailabilityProvider(
            id: "bad",
            name: "Bad",
            offerKind: .subscription,
            webURL: URL(string: "http://example.com/watch")
        )
        #expect(insecure.webURL == nil)

        let deduped = StreamingProviderMapper.deduplicateAndSort([
            WatchAvailabilityProvider(id: "n-buy", name: "Netflix", offerKind: .buy, symbolKey: "netflix"),
            WatchAvailabilityProvider(id: "local-1", name: "Local Media", offerKind: .local, localItemID: "1"),
            WatchAvailabilityProvider(id: "n-sub", name: "Netflix", offerKind: .subscription, symbolKey: "netflix")
        ])
        #expect(deduped.count == 2)
        #expect(deduped[0].offerKind == .local)
        #expect(deduped[1].offerKind == .subscription)
    }

    @Test("WebChannelMediaIdentityParser extracts IMDb ID from URL path and sanitizes domWatchProviders")
    func imdbURLAndDOMWatchProvidersExtraction() throws {
        let imdbDesc = WebChannelDescriptor(
            id: "com.scenaplayer.plugin.imdb",
            name: "IMDb",
            homeURL: "https://www.imdb.com/",
            allowedHosts: ["imdb.com", "www.imdb.com"],
            historyPatterns: ["/title/tt"],
            category: "international"
        )
        let pageURL = URL(string: "https://www.imdb.com/title/tt0133093/")!
        let payload = """
        {
          "jsonLDBlocks": ["{\\"@context\\":\\"https://schema.org\\",\\"@type\\":\\"Movie\\",\\"name\\":\\"The Matrix\\",\\"datePublished\\":\\"1999-03-31\\"}"],
          "href": "https://www.imdb.com/title/tt0133093/",
          "domWatchProviders": [
            { "name": "Netflix", "offer": "subscription", "href": "/offsite/?page-action=offsite-netflix" },
            { "name": "Prime Video", "offer": "rent", "href": "javascript:alert(1)" },
            { "name": "Tubi", "offer": "free", "href": "http://insecure.example.com/x" },
            { "name": "Hulu", "offer": "subscription", "href": "https://www.hulu.com/movie/the-matrix" }
          ]
        }
        """
        let identity = try #require(WebChannelMediaIdentityParser.parse(rawJSON: payload, descriptor: imdbDesc, currentURL: pageURL))
        #expect(identity.imdbID == "tt0133093")
        #expect(identity.title == "The Matrix")
        #expect(identity.year == 1999)
        #expect(identity.watchProviders.count == 4)
        #expect(identity.watchProviders[0].href == "https://www.imdb.com/offsite/?page-action=offsite-netflix")
        #expect(identity.watchProviders[1].href == nil)
        #expect(identity.watchProviders[2].href == nil)
        #expect(identity.watchProviders[3].href == "https://www.hulu.com/movie/the-matrix")

        let js = WebChannelMediaIdentityJS.extractionScript()
        #expect(js.contains("domWatchProviders"))
        #expect(js.contains("[data-testid*=\"watch-option\"]"))
        #expect(!js.contains("'[data-testid*=\"tm-box-wl\"]'"))
        #expect(js.utf8.count <= WebChannelMediaIdentityJS.maxPayloadBytes)
    }

    @Test("WebChannelMediaIdentityParser rejects Watchlist, Added by, Sign in, newline, and >48 char garbage providers")
    func rejectsWatchlistAndUIActionProviders() throws {
        let imdbDesc = WebChannelDescriptor(
            id: "com.scenaplayer.plugin.imdb",
            name: "IMDb",
            homeURL: "https://www.imdb.com/",
            allowedHosts: ["imdb.com", "www.imdb.com"],
            historyPatterns: ["/title/tt"],
            category: "international"
        )
        let pageURL = URL(string: "https://www.imdb.com/title/tt4574334/")!
        let payload = """
        {
          "jsonLDBlocks": ["{\\"@context\\":\\"https://schema.org\\",\\"@type\\":\\"TVSeries\\",\\"name\\":\\"Stranger Things\\",\\"datePublished\\":\\"2016-07-15\\"}"],
          "href": "https://www.imdb.com/title/tt4574334/",
          "domWatchProviders": [
            { "name": "Add to WatchlistAdded", "offer": "subscription", "href": "/registration/signin" },
            { "name": "Added by 1.2M users", "offer": "subscription", "href": "/title/tt4574334/" },
            { "name": "Sign in", "offer": "subscription", "href": "/ap/signin" },
            { "name": "Rate this show", "offer": "subscription", "href": "" },
            { "name": "See all watch options", "offer": "subscription", "href": "" },
            { "name": "Netflix\\nWatch now", "offer": "subscription", "href": "" },
            { "name": "This is an overly long garbage button description exceeding forty eight characters", "offer": "subscription", "href": "" },
            { "name": "Netflix", "offer": "subscription", "href": "/offsite/?page-action=offsite-netflix" },
            { "name": "Prime Video", "offer": "rent", "href": "/offsite/?page-action=offsite-prime" },
            { "name": "Apple TV+", "offer": "buy", "href": "/offsite/?page-action=offsite-appletv" }
          ]
        }
        """
        let identity = try #require(WebChannelMediaIdentityParser.parse(rawJSON: payload, descriptor: imdbDesc, currentURL: pageURL))
        #expect(identity.watchProviders.map(\.name) == ["Netflix", "Prime Video", "Apple TV+"])
    }

    @Test("AppModel.ratingLookupKey differentiates movie vs tv kind, originalTitle, and doubanID on the same URL")
    @MainActor
    func ratingLookupKeyIncludesKindAndIDs() {
        let url = URL(string: "https://www.netflix.com/browse?jbv=80057281")!
        let movie = WebChannelMediaIdentity(kind: "movie", title: "Stranger Things", year: 2016, canonicalURL: url, isCNChannel: false, source: "title")
        let tv = WebChannelMediaIdentity(kind: "tv", title: "Stranger Things", year: 2016, canonicalURL: url, isCNChannel: false, source: "title")
        let withOrig = WebChannelMediaIdentity(kind: "tv", title: "Stranger Things", originalTitle: "怪奇物语", year: 2016, canonicalURL: url, isCNChannel: false, source: "title")
        let withDouban = WebChannelMediaIdentity(kind: "tv", title: "Stranger Things", originalTitle: "怪奇物语", year: 2016, doubanID: "26359270", canonicalURL: url, isCNChannel: false, source: "title")

        #expect(AppModel.ratingLookupKey(for: movie) != AppModel.ratingLookupKey(for: tv))
        #expect(AppModel.ratingLookupKey(for: tv) != AppModel.ratingLookupKey(for: withOrig))
        #expect(AppModel.ratingLookupKey(for: withOrig) != AppModel.ratingLookupKey(for: withDouban))
        #expect(AppModel.ratingLookupKey(for: tv).contains("|tv|"))
    }

    @Test("TMDbClient fetchWatchProviders parses fixture, falls back to US, and caches 7 days in ratings_cache.sqlite")
    func tmdbWatchProvidersFixtureAndCache() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-tmdb-wp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTMDbWatchURLProtocol.self]
        let session = URLSession(configuration: config)
        let cacheStore = RatingsCacheStore(directory: tmp.appendingPathComponent("ratings", isDirectory: true))
        let client = TMDbClient(
            appSupportDir: tmp,
            secretStore: InMemorySecretStore("test-key-123"),
            session: session,
            ratingsCacheStore: cacheStore
        )

        MockTMDbWatchURLProtocol.requestCount = 0
        MockTMDbWatchURLProtocol.statusCode = 200
        MockTMDbWatchURLProtocol.responseJSON = """
        {
          "id": 603,
          "results": {
            "US": {
              "link": "https://www.themoviedb.org/movie/603-the-matrix/watch?locale=US",
              "flatrate": [{ "provider_id": 8, "provider_name": "Netflix", "logo_path": "/netflix.png" }],
              "free": [{ "provider_id": 73, "provider_name": "Tubi TV", "logo_path": "/tubi.png" }],
              "rent": [{ "provider_id": 9, "provider_name": "Amazon Prime Video", "logo_path": "/prime.png" }],
              "buy": [{ "provider_id": 2, "provider_name": "Apple TV", "logo_path": "/apple.png" }]
            }
          }
        }
        """

        let first = try #require(await client.fetchWatchProviders(tmdbID: 603, mediaType: .movie, region: "CN"))
        #expect(first.regionCode == "US")
        #expect(first.flatrate.map(\.providerName) == ["Netflix"])
        #expect(first.free.map(\.providerName) == ["Tubi TV"])
        #expect(first.rent.map(\.providerName) == ["Amazon Prime Video"])
        #expect(first.buy.map(\.providerName) == ["Apple TV"])
        #expect(MockTMDbWatchURLProtocol.requestCount == 1)

        // Second call hits ratings_cache.sqlite without making another network request.
        let second = try #require(await client.fetchWatchProviders(tmdbID: 603, mediaType: .movie, region: "US"))
        #expect(second.regionCode == "US")
        #expect(MockTMDbWatchURLProtocol.requestCount == 1)

        let availability = second.toAvailabilityResult(title: "The Matrix")
        #expect(availability.source == "tmdb")
        #expect(availability.providers.count == 4)
        #expect(availability.providers[0].scenaChannelPluginID == "com.scenaplayer.plugin.netflix")
    }

    @Test("showDoubanInToolbar defaults to false and persists; matchingLocalMediaItem matches imdbID and title+year")
    @MainActor
    func doubanDefaultHiddenAndLocalMediaMatch() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-avail-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let suiteName = "scena-avail-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(model.showDoubanInToolbar == false)
        model.setShowDoubanInToolbar(true)
        #expect(model.showDoubanInToolbar == true)
        #expect(defaults.bool(forKey: AppModel.showDoubanInToolbarDefaultsKey) == true)

        let reloaded = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        #expect(reloaded.showDoubanInToolbar == true)

        let movieURL = tmp.appendingPathComponent("The.Matrix.1999.mp4")
        try Data("video".utf8).write(to: movieURL)
        let localItem = LibraryVideoItem(
            id: movieURL.path,
            url: movieURL,
            title: "The Matrix",
            fileExtension: "mp4",
            folderURL: tmp,
            duration: 8160,
            lastPosition: 0,
            fileSizeBytes: 1024,
            modifiedAt: Date(),
            displayTitle: "The Matrix",
            year: 1999,
            imdbID: "tt0133093"
        )
        model.libraryPlugin.store.replaceItems([localItem])

        let byIMDb = WebChannelMediaIdentity(
            kind: "movie",
            title: "Matrix",
            imdbID: "tt0133093",
            canonicalURL: URL(string: "https://www.imdb.com/title/tt0133093/")!,
            isCNChannel: false,
            source: "json-ld"
        )
        #expect(model.matchingLocalMediaItem(for: byIMDb)?.id == localItem.id)

        let byTitleYear = WebChannelMediaIdentity(
            kind: "movie",
            title: "The Matrix",
            year: 1999,
            canonicalURL: URL(string: "https://www.netflix.com/title/20557937")!,
            isCNChannel: false,
            source: "json-ld"
        )
        #expect(model.matchingLocalMediaItem(for: byTitleYear)?.id == localItem.id)

        // Navigation helper rejects insecure HTTP URLs and mismatched channel IDs.
        let pool = WebChannelSessionPool(observeSystemLifecycle: false)
        let imdbDesc = WebChannelDescriptor(
            id: "com.scenaplayer.plugin.imdb",
            name: "IMDb",
            homeURL: "https://www.imdb.com/",
            allowedHosts: ["imdb.com", "www.imdb.com"]
        )
        #expect(pool.navigate(channelID: imdbDesc.id, to: URL(string: "http://www.imdb.com/title/tt0133093/")!, descriptor: imdbDesc) == false)
        #expect(pool.navigate(channelID: "com.other.channel", to: URL(string: "https://www.imdb.com/title/tt0133093/")!, descriptor: imdbDesc) == false)
        #expect(pool.navigate(channelID: imdbDesc.id, to: URL(string: "https://evil.example.com/")!, descriptor: imdbDesc) == false)
    }

    @Test("RatingPillItem infers imdb and douban symbolKey from entry ids")
    func ratingPillSymbolKeyInference() {
        let imdb = RatingPillItem(id: "imdb-score", badgeText: "IMDb 8.7", url: URL(string: "https://www.imdb.com/title/tt0133093/"))
        let douban = RatingPillItem(id: "douban-search", badgeText: "豆瓣 ↗", url: URL(string: "https://search.douban.com/movie/subject_search?search_text=Matrix"), isFallback: true)
        #expect(imdb.resolvedSymbolKey == "imdb")
        #expect(douban.resolvedSymbolKey == "douban")
    }

    @Test("Track B audit: resolveWatchAvailability does not poison 24h IMDb negative cache")
    func watchAvailabilityDoesNotPoisonIMDbNegativeCache() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-wp-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        final class RaceURLProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                let body: String
                if path.contains("/search/movie") {
                    body = #"{"results":[{"id":603,"title":"The Matrix","original_title":"The Matrix","release_date":"1999-03-31"}]}"#
                } else if path.contains("/watch/providers") {
                    body = #"{"id":603,"results":{"US":{"link":"https://www.themoviedb.org/movie/603/watch","flatrate":[{"provider_id":8,"provider_name":"Netflix","logo_path":"/n.png"}]}}}"#
                } else if path.contains("/movie/603") {
                    body = #"{"id":603,"title":"The Matrix","external_ids":{"imdb_id":"tt0133093"}}"#
                } else {
                    body = #"{}"#
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RaceURLProtocol.self]
        let session = URLSession(configuration: config)
        let cache = RatingsCacheStore(directory: tmp.appendingPathComponent("ratings", isDirectory: true))
        let tmdb = TMDbClient(appSupportDir: tmp, secretStore: InMemorySecretStore("test-key"), session: session, ratingsCacheStore: cache)
        let imdbDB = IMDbRatingsDatabase(directory: tmp.appendingPathComponent("ratings", isDirectory: true))
        let service = RatingsService(imdbDB: imdbDB, cacheStore: cache, tmdbClient: tmdb)

        let availability = await service.resolveWatchAvailability(title: "The Matrix", year: 1999, mediaType: .movie, region: "US")
        #expect(availability != nil)

        let normKey = MediaIdentityNormalizer.normalizedKey(kind: RatingMediaType.movie.rawValue, title: "The Matrix", year: 1999)
        let cachedAfterAvail = cache.getIDMap(normKey: normKey)
        #expect(cachedAfterAvail?.tmdbID == 603)
        #expect(cachedAfterAvail?.source == "tmdb_only")

        let resolved = await service.resolve(RatingsQuery(title: "The Matrix", year: 1999, mediaType: .movie))
        #expect(resolved.imdbID == "tt0133093")
    }
}
