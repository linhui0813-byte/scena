import Foundation
import Testing
import WebChannelCore

@Suite("WebChannelMediaIdentityParser Tests (3B)")
struct WebChannelMediaIdentityParserTests {
    private let netflix = WebChannelDescriptor(
        id: WebChannelCatalog.netflixID,
        name: "Netflix",
        homeURL: "https://www.netflix.com/browse",
        allowedHosts: ["netflix.com", "*.netflix.com"],
        historyPatterns: ["/watch/"],
        category: "international"
    )

    private let bilibili = WebChannelDescriptor(
        id: "com.example.bilibili",
        name: "Bilibili",
        homeURL: "https://www.bilibili.com/",
        allowedHosts: ["bilibili.com", "*.bilibili.com"],
        historyPatterns: ["/video/", "/bangumi/play/"],
        category: "cn"
    )

    private let spotify = WebChannelDescriptor(
        id: "com.example.spotify",
        name: "Spotify",
        homeURL: "https://open.spotify.com/",
        allowedHosts: ["open.spotify.com"],
        historyPatterns: ["/track/"],
        category: "music"
    )

    private let weread = WebChannelDescriptor(
        id: "com.scenaplayer.plugin.weread",
        name: "WeRead",
        homeURL: "https://weread.qq.com/",
        allowedHosts: ["weread.qq.com"],
        historyPatterns: ["/web/reader/", "/web/bookDetail/"],
        category: "reading"
    )

    private let kindle = WebChannelDescriptor(
        id: "com.scenaplayer.plugin.kindle",
        name: "Kindle",
        homeURL: "https://read.amazon.com/",
        allowedHosts: ["read.amazon.com"],
        historyPatterns: ["/kp/kshare", "/reader"],
        category: "reading"
    )

    private func encodeRaw(
        blocks: [String] = [],
        ogTitle: String = "",
        ogType: String = "",
        documentTitle: String = "",
        href: String,
        domTitle: String? = nil,
        domYear: Int? = nil,
        domMediaTypeHint: String? = nil
    ) throws -> String {
        var dict: [String: Any] = [
            "jsonLDBlocks": blocks,
            "ogTitle": ogTitle,
            "ogType": ogType,
            "documentTitle": documentTitle,
            "href": href
        ]
        if let domTitle { dict["domTitle"] = domTitle }
        if let domYear { dict["domYear"] = domYear }
        if let domMediaTypeHint { dict["domMediaTypeHint"] = domMediaTypeHint }
        let data = try JSONSerialization.data(withJSONObject: dict)
        return String(decoding: data, as: UTF8.self)
    }

    @Test("Parses JSON-LD Movie with sameAs IMDb and Douban IDs")
    func parsesJSONLDMovieWithSameAs() throws {
        let ld = """
        {
          "@context": "https://schema.org",
          "@type": "Movie",
          "name": "Inception",
          "alternateName": "盗梦空间",
          "datePublished": "2010-07-16",
          "sameAs": [
            "https://www.imdb.com/title/tt1375666/",
            "https://movie.douban.com/subject/3541415/"
          ]
        }
        """
        let raw = try encodeRaw(blocks: [ld], href: "https://www.netflix.com/watch/70131314")
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: netflix,
            currentURL: URL(string: "https://www.netflix.com/watch/70131314")!
        ))
        #expect(identity.kind == "movie")
        #expect(identity.title == "Inception")
        #expect(identity.originalTitle == "盗梦空间")
        #expect(identity.year == 2010)
        #expect(identity.imdbID == "tt1375666")
        #expect(identity.doubanID == "3541415")
        #expect(identity.isCNChannel == false)
        #expect(identity.source == "json-ld")
    }

    @Test("Parses JSON-LD @graph containing TVEpisode and extracts partOfSeries.name")
    func parsesGraphTVEpisodePartOfSeries() throws {
        let ld = """
        {
          "@context": "https://schema.org",
          "@graph": [
            { "@type": "BreadcrumbList", "name": "Ignored" },
            {
              "@type": "TVEpisode",
              "name": "Ozymandias",
              "partOfSeries": {
                "@type": "TVSeries",
                "name": "Breaking Bad",
                "startDate": "2008-01-20",
                "sameAs": "https://www.imdb.com/title/tt0903747/"
              }
            }
          ]
        }
        """
        let raw = try encodeRaw(blocks: [ld], href: "https://www.netflix.com/watch/70236426")
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: netflix,
            currentURL: URL(string: "https://www.netflix.com/watch/70236426")!
        ))
        #expect(identity.kind == "tv")
        #expect(identity.title == "Breaking Bad")
        #expect(identity.showTitle == "Breaking Bad")
        #expect(identity.year == 2008)
        #expect(identity.imdbID == "tt0903747")
    }

    @Test("Falls back to cleaned CJK title and trailing year on watch route")
    func fallbackCJKWatchRoute() throws {
        let raw = try encodeRaw(
            documentTitle: "流浪地球2 (2023) - 哔哩哔哩",
            href: "https://www.bilibili.com/video/BV1xx411c7mD"
        )
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: bilibili,
            currentURL: URL(string: "https://www.bilibili.com/video/BV1xx411c7mD")!
        ))
        #expect(identity.title == "流浪地球2")
        #expect(identity.year == 2023)
        #expect(identity.isCNChannel == true)
        #expect(identity.source == "title")
    }

    @Test("Skips homepages/feeds without JSON-LD and always skips .music and .reading channels")
    func skipsHomepagesAndNonVideoChannels() throws {
        let homepage = try encodeRaw(
            documentTitle: "Home - Netflix",
            href: "https://www.netflix.com/browse"
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: homepage,
            descriptor: netflix,
            currentURL: URL(string: "https://www.netflix.com/browse")!
        ) == nil)

        let musicLD = """
        {"@type": "Movie", "name": "Ignored Music Movie", "datePublished": "2024"}
        """
        let musicRaw = try encodeRaw(
            blocks: [musicLD],
            href: "https://open.spotify.com/track/123"
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: musicRaw,
            descriptor: spotify,
            currentURL: URL(string: "https://open.spotify.com/track/123")!
        ) == nil)

        let wereadRaw = try encodeRaw(
            blocks: [musicLD],
            documentTitle: "Some Book - 微信读书",
            href: "https://weread.qq.com/web/reader/12345"
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: wereadRaw,
            descriptor: weread,
            currentURL: URL(string: "https://weread.qq.com/web/reader/12345")!
        ) == nil)

        let kindleRaw = try encodeRaw(
            blocks: [musicLD],
            documentTitle: "Some Book - Kindle",
            href: "https://read.amazon.com/kp/kshare12345"
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: kindleRaw,
            descriptor: kindle,
            currentURL: URL(string: "https://read.amazon.com/kp/kshare12345")!
        ) == nil)
    }

    @Test("Rejects oversized JSON payloads cleanly")
    func rejectsOversizedPayload() {
        let huge = String(repeating: "a", count: WebChannelMediaIdentityParser.maxPayloadBytes + 128)
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: huge,
            descriptor: netflix,
            currentURL: URL(string: "https://www.netflix.com/watch/123")!
        ) == nil)
    }

    @Test("Parses Netflix SPA modal ?jbv= DOM metadata without matching watch history")
    func parsesNetflixModalJBVWithoutPollutingHistory() throws {
        let modalURL = URL(string: "https://www.netflix.com/browse?jbv=80057281")!
        #expect(WebChannelMediaIdentityParser.isMediaDetailOrWatchRoute(url: modalURL, descriptor: netflix) == true)
        #expect(WebChannelWatchURLParser.pathMatchesAnyPattern(url: modalURL, descriptor: netflix) == false)

        let raw = try encodeRaw(
            documentTitle: "Home - Netflix",
            href: modalURL.absoluteString,
            domTitle: "Stranger Things",
            domYear: 2016,
            domMediaTypeHint: "tv"
        )
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: netflix,
            currentURL: modalURL
        ))
        #expect(identity.kind == "tv")
        #expect(identity.title == "Stranger Things")
        #expect(identity.showTitle == "Stranger Things")
        #expect(identity.year == 2016)
        #expect(identity.canonicalURL == modalURL)
    }

    @Test("Parses Netflix /watch/ DOM title and tv hint when documentTitle is generic")
    func parsesNetflixWatchGenericDocTitle() throws {
        let watchURL = URL(string: "https://www.netflix.com/watch/80057281")!
        let raw = try encodeRaw(
            documentTitle: "Netflix",
            href: watchURL.absoluteString,
            domTitle: "Breaking Bad",
            domMediaTypeHint: "tv"
        )
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: netflix,
            currentURL: watchURL
        ))
        #expect(identity.kind == "tv")
        #expect(identity.title == "Breaking Bad")
        #expect(identity.showTitle == "Breaking Bad")
    }

    @Test("Returns nil on Netflix /browse homepage and skips generic modal titles")
    func skipsNetflixBrowseAndGenericModalTitles() throws {
        let browseURL = URL(string: "https://www.netflix.com/browse")!
        #expect(WebChannelMediaIdentityParser.isMediaDetailOrWatchRoute(url: browseURL, descriptor: netflix) == false)
        let browseRaw = try encodeRaw(
            documentTitle: "Home - Netflix",
            href: browseURL.absoluteString,
            domTitle: "Stranger Things",
            domYear: 2016,
            domMediaTypeHint: "tv"
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: browseRaw,
            descriptor: netflix,
            currentURL: browseURL
        ) == nil)

        let modalURL = URL(string: "https://www.netflix.com/browse?jbv=80057281")!
        let unhydratedModal = try encodeRaw(
            documentTitle: "Home - Netflix",
            href: modalURL.absoluteString
        )
        #expect(WebChannelMediaIdentityParser.parse(
            rawJSON: unhydratedModal,
            descriptor: netflix,
            currentURL: modalURL
        ) == nil)

        let nonDigitJBV = URL(string: "https://www.netflix.com/browse?jbv=abc")!
        #expect(WebChannelMediaIdentityParser.isMediaDetailOrWatchRoute(url: nonDigitJBV, descriptor: netflix) == false)
        let titleRoute = URL(string: "https://www.netflix.com/title/80057281")!
        #expect(WebChannelMediaIdentityParser.isMediaDetailOrWatchRoute(url: titleRoute, descriptor: netflix) == true)
    }

    @Test("Strips Watch prefix and Netflix Official Site suffix in og/document/JSON-LD titles")
    func stripsWatchPrefixAndNetflixOfficialSiteSuffix() throws {
        let titleURL = URL(string: "https://www.netflix.com/title/80057281")!
        let ogRaw = try encodeRaw(
            ogTitle: "Watch Stranger Things | Netflix Official Site",
            documentTitle: "Watch Stranger Things | Netflix Official Site",
            href: titleURL.absoluteString
        )
        let ogIdentity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: ogRaw,
            descriptor: netflix,
            currentURL: titleURL
        ))
        #expect(ogIdentity.title == "Stranger Things")
        #expect(ogIdentity.source == "og")

        let docRaw = try encodeRaw(
            documentTitle: "Watch Stranger Things | Netflix Official Site",
            href: titleURL.absoluteString
        )
        let docIdentity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: docRaw,
            descriptor: netflix,
            currentURL: titleURL
        ))
        #expect(docIdentity.title == "Stranger Things")
        #expect(docIdentity.source == "title")

        let ld = """
        {
          "@context": "https://schema.org",
          "@type": "TVSeries",
          "name": "Watch Stranger Things | Netflix Official Site",
          "startDate": "2016"
        }
        """
        let ldRaw = try encodeRaw(blocks: [ld], href: titleURL.absoluteString)
        let ldIdentity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: ldRaw,
            descriptor: netflix,
            currentURL: titleURL
        ))
        #expect(ldIdentity.kind == "tv")
        #expect(ldIdentity.title == "Stranger Things")
        #expect(ldIdentity.showTitle == "Stranger Things")
        #expect(ldIdentity.year == 2016)
        #expect(ldIdentity.source == "json-ld")
    }

    @Test("Netflix /title/80057281 without JSON-LD uses domMediaTypeHint tv to resolve Stranger Things as TV")
    func netflixTitleUsesDOMMediaTypeHintWithoutJSONLD() throws {
        let titleURL = URL(string: "https://www.netflix.com/title/80057281")!
        let raw = try encodeRaw(
            ogTitle: "Watch Stranger Things | Netflix Official Site",
            documentTitle: "Watch Stranger Things | Netflix Official Site",
            href: titleURL.absoluteString,
            domTitle: "Stranger Things",
            domYear: 2016,
            domMediaTypeHint: "tv"
        )
        let identity = try #require(WebChannelMediaIdentityParser.parse(
            rawJSON: raw,
            descriptor: netflix,
            currentURL: titleURL
        ))
        #expect(identity.kind == "tv")
        #expect(identity.title == "Stranger Things")
        #expect(identity.showTitle == "Stranger Things")
        #expect(identity.year == 2016)
        #expect(identity.source != "json-ld")
    }
}
