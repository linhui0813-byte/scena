import Foundation
import ScenaPluginSDK
import Testing
@testable import WebChannelCore

@Suite("WebChannel Manifests & Watch URL Parser Parity")
struct WebChannelManifestParityTests {
    private static func channelsDirectory() -> URL {
        // apps/apple/Tests/ScenaTests/<this-file> -> repo root -> plugins/streaming/channels
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ScenaTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("plugins/streaming/channels", isDirectory: true)
    }

    private static func loadDescriptor(slug: String) throws -> WebChannelDescriptor {
        let manifestURL = channelsDirectory()
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("plugin.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try PluginManager.decodeExternalManifest(data: data)
        return try #require(manifest.webChannel)
    }

    @Test("All 29 streaming manifests decode cleanly, ban public CDN apexes, and enforce Crunchyroll DRM")
    func allManifestsDecodeAndExcludePublicCDNs() throws {
        let dir = Self.channelsDirectory()
        let entries = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let slugDirs = entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        #expect(slugDirs.count == 29)

        let forbiddenCDNs: Set<String> = ["cloudfront.net", "akamaized.net", "myqcloud.com"]
        for slugDir in slugDirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let slug = slugDir.lastPathComponent
            let desc = try Self.loadDescriptor(slug: slug)
            let allAllowed = desc.allowedHosts + desc.regionPresets.flatMap(\.allowedHosts)
            for host in allAllowed {
                let normalized = WebChannelNavigationPolicy.normalizeHostPattern(host) ?? host.lowercased()
                #expect(!forbiddenCDNs.contains(normalized), "Forbidden CDN apex \(normalized) in \(slug)")
            }
            if slug == "crunchyroll" {
                #expect(desc.resolvedRecentlyEnjoyed.drmProtected)
                #expect(!desc.resolvedRecentlyEnjoyed.coverStrategies.contains(.snapshot))
            }
        }
    }

    @Test("Narrowed parent apexes and broad authHosts block retail navigation while preserving SSO")
    func narrowedParentsKeepSSO() throws {
        let retailAmazonURL = URL(string: "https://www.amazon.com/dp/B012345678")!
        let amazonSignInURL = URL(string: "https://www.amazon.com/ap/signin?openid.ns=http://specs.openid.net/auth/2.0")!
        let amazonRegionalSignInURL = URL(string: "https://www.amazon.co.jp/ap/signin?openid.return_to=https://read.amazon.co.jp")!

        let imdb = try Self.loadDescriptor(slug: "imdb")
        #expect(!imdb.allowedHosts.contains("amazon.com"))
        #expect(!imdb.allowedHosts.contains("cloudfront.net"))
        #expect(!imdb.authHosts.contains("amazon.com"))
        #expect(imdb.authHosts.contains("signin.amazon.com"))
        #expect(imdb.authHosts.contains("na.account.amazon.com"))
        #expect(!imdb.primaryLinkHosts.contains("amazon.com"))
        #expect(WebChannelNavigationPolicy.decide(url: retailAmazonURL, descriptor: imdb) == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: amazonSignInURL, descriptor: imdb) == .allow)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/ap/../dp/B012345678")!, descriptor: imdb) == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/ap/%2e%2e/dp/B012345678")!, descriptor: imdb) == .openExternally)
        #expect(WebChannelNavigationPolicy.isAuthPopupRequest(url: amazonSignInURL, descriptor: imdb))

        for slug in ["audible", "kindle"] {
            let desc = try Self.loadDescriptor(slug: slug)
            let allAllowed = desc.allowedHosts + desc.regionPresets.flatMap(\.allowedHosts)
            for regionHost in ["amazon.com", "amazon.co.jp", "amazon.co.uk", "amazon.de"] {
                #expect(!allAllowed.contains(regionHost), "\(slug) must not keep \(regionHost) in allowedHosts")
                #expect(!desc.authHosts.contains(regionHost), "\(slug) must not keep bare \(regionHost) in authHosts")
            }
            #expect(desc.authHosts.contains("signin.amazon.ca"))
            #expect(desc.authHosts.contains("ap.amazon.ca"))
            #expect(desc.authHosts.contains("signin.amazon.com.au"))
            #expect(desc.authHosts.contains("ap.amazon.com.au"))
            #expect(!desc.primaryLinkHosts.contains("amazon.com"))
            #expect(WebChannelNavigationPolicy.decide(url: retailAmazonURL, descriptor: desc) == .openExternally)
            #expect(WebChannelNavigationPolicy.decide(url: amazonSignInURL, descriptor: desc) == .allow)
            #expect(WebChannelNavigationPolicy.decide(url: amazonRegionalSignInURL, descriptor: desc) == .allow)
            #expect(WebChannelNavigationPolicy.isAuthPopupRequest(url: amazonSignInURL, descriptor: desc))
        }

        let hulu = try Self.loadDescriptor(slug: "hulu")
        #expect(!hulu.authHosts.contains("go.com"))
        #expect(hulu.authHosts.contains("registerdisney.go.com"))
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://abcnews.go.com/")!, descriptor: hulu) == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://registerdisney.go.com/")!, descriptor: hulu) == .allow)

        for slug in ["apple-music", "apple-podcasts", "appletv"] {
            let desc = try Self.loadDescriptor(slug: slug)
            #expect(!desc.allowedHosts.contains("apple.com"))
            #expect(desc.authHosts.contains("appleid.apple.com"))
        }

        for slug in ["qq-music", "tencent-video", "weread"] {
            let desc = try Self.loadDescriptor(slug: slug)
            #expect(!desc.allowedHosts.contains("qq.com"))
        }

        let ytMusic = try Self.loadDescriptor(slug: "youtube-music")
        #expect(!ytMusic.allowedHosts.contains("youtube.com"))
        #expect(ytMusic.authHosts.contains("accounts.google.com"))
        #expect(WebChannelNavigationPolicy.decide(url: amazonSignInURL, descriptor: ytMusic) == .openExternally)
    }

    @Test("Prime Video excludes amazon.* from primaryLinkHosts (clearSession safety) while routing /gp/video and /detail/")
    func primeVideoCatalogAndPrimaryLinkHosts() {
        let pv = WebChannelCatalog.primeVideo
        #expect(!pv.authHosts.contains("signin.aws.amazon.com"))
        #expect(!pv.authHosts.contains("amazon.com"))
        #expect(pv.authHosts.contains("signin.amazon.com"))
        #expect(pv.authHosts.contains("na.account.amazon.com"))
        #expect(pv.authHosts.contains("eu.account.amazon.com"))
        #expect(pv.authHosts.contains("fe.account.amazon.com"))
        #expect(pv.authHosts.contains("signin.amazon.ca"))
        #expect(pv.authHosts.contains("signin.amazon.com.au"))

        // primaryLinkHosts drives WebChannelSessionPool.clearSession — MUST NOT contain shared amazon.* apexes.
        #expect(pv.primaryLinkHosts.contains("primevideo.com"))
        for sharedHost in ["amazon.com", "amazon.co.jp", "amazon.co.uk", "amazon.de", "amazon.ca", "amazon.com.au"] {
            #expect(!pv.primaryLinkHosts.contains(sharedHost), "clearSession host list must not include \(sharedHost)")
            #expect(!pv.primaryLinkHosts.contains("www.\(sharedHost)"))
        }

        // Video-path cross-plugin routing still works for regional Amazon hosts without hijacking retail or SSO URLs.
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://www.amazon.com/gp/video/detail/0ABC12345")!) == "www.amazon.com")
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://www.amazon.com/gp/video")!) == "www.amazon.com")
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://www.amazon.co.jp/detail/0ABC12345")!) == "www.amazon.co.jp")
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://www.amazon.com/dp/B012345678")!) == nil)
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://www.amazon.com/ap/signin")!) == nil)
        #expect(pv.longestMatchingPrimaryLinkHost(for: URL(string: "https://evil.amazon.com/gp/video")!) == nil)

        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/gp/video/detail/0ABC12345")!, descriptor: pv, activeRegionID: "global") == .allow)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/gp/video/detail/0ABC12345")!, descriptor: pv) == .allow)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.co.jp/detail/0ABC12345")!, descriptor: pv, activeRegionID: "global") == .allow)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/dp/B012345678")!, descriptor: pv, activeRegionID: "global") == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/dp/B012345678")!, descriptor: pv) == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://evil.amazon.com/gp/video")!, descriptor: pv, activeRegionID: "global") == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/gp/video/../../dp/B012345678")!, descriptor: pv, activeRegionID: "global") == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/gp/video/%2e%2e/%2e%2e/dp/B012345678")!, descriptor: pv, activeRegionID: "global") == .openExternally)
        #expect(WebChannelNavigationPolicy.decide(url: URL(string: "https://www.amazon.com/ap/signin")!, descriptor: pv) == .allow)

        // Subdomain of multi-tenant CDN must also be excluded from primaryLinkHosts.
        let cdnTenant = WebChannelDescriptor(
            id: "com.example.plugin.cdn",
            name: "CDN Test",
            homeURL: "https://d123456.cloudfront.net/",
            allowedHosts: ["d123456.cloudfront.net"]
        )
        #expect(cdnTenant.primaryLinkHosts.isEmpty)
    }

    @Test("Apple Music and Apple Podcasts preserve ?i= and avoid collisions")
    func appleMusicAndPodcastsPreserveQueryI() throws {
        let appleMusic = try Self.loadDescriptor(slug: "apple-music")
        let t1 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.apple.com/us/album/midnights/1649434004?i=1649434008")!,
            pageTitle: "Midnights - Apple Music",
            ogImageURL: nil,
            descriptor: appleMusic
        ))
        let t2 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.apple.com/us/album/midnights/1649434004?i=1649434009")!,
            pageTitle: "Track 2 - Apple Music",
            ogImageURL: nil,
            descriptor: appleMusic
        ))
        #expect(t1.contentID == "us_album_midnights_1649434004_1649434008")
        #expect(t1.canonicalURL.absoluteString == "https://music.apple.com/us/album/midnights/1649434004?i=1649434008")
        #expect(t2.contentID == "us_album_midnights_1649434004_1649434009")
        #expect(t1.contentID != t2.contentID)

        let applePodcasts = try Self.loadDescriptor(slug: "apple-podcasts")
        let ep1 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://podcasts.apple.com/us/podcast/acquired/id1050462261?i=100001")!,
            pageTitle: "Acquired Ep 1",
            ogImageURL: nil,
            descriptor: applePodcasts
        ))
        let ep2 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://podcasts.apple.com/us/podcast/acquired/id1050462261?i=100002")!,
            pageTitle: "Acquired Ep 2",
            ogImageURL: nil,
            descriptor: applePodcasts
        ))
        #expect(ep1.contentID == "us_podcast_acquired_id1050462261_100001")
        #expect(ep1.canonicalURL.absoluteString == "https://podcasts.apple.com/us/podcast/acquired/id1050462261?i=100001")
        #expect(ep2.contentID == "us_podcast_acquired_id1050462261_100002")
        #expect(ep1.contentID != ep2.contentID)
    }

    @Test("NetEase hash routes, Audible ASIN, YT Music playlists, regional prefixes, and Twitch/SoundCloud/Douyin routes")
    func hashRoutesQueryIDsAndExpandedPatterns() throws {
        let netease = try Self.loadDescriptor(slug: "netease-music")
        let song = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.163.com/#/song?id=186016&userid=999")!,
            pageTitle: "晴天 - 网易云音乐",
            ogImageURL: nil,
            descriptor: netease
        ))
        #expect(song.contentID == "song_186016")
        #expect(song.canonicalURL.absoluteString == "https://music.163.com/#/song?id=186016")

        let playlist = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.163.com/#/playlist?id=3778678")!,
            pageTitle: "Hot Songs - 网易云音乐",
            ogImageURL: nil,
            descriptor: netease
        ))
        #expect(playlist.contentID == "playlist_3778678")
        #expect(playlist.canonicalURL.absoluteString == "https://music.163.com/#/playlist?id=3778678")

        let album = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.163.com/#/album/?id=32311")!,
            pageTitle: "Fantasy - 网易云音乐",
            ogImageURL: nil,
            descriptor: netease
        ))
        #expect(album.contentID == "album_32311")
        #expect(album.canonicalURL.absoluteString == "https://music.163.com/#/album?id=32311")

        let direct = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.163.com/song?id=55555")!,
            pageTitle: "Direct - 网易云音乐",
            ogImageURL: nil,
            descriptor: netease
        ))
        #expect(direct.contentID == "song_55555")
        #expect(direct.canonicalURL.absoluteString == "https://music.163.com/song?id=55555")

        let audible = try Self.loadDescriptor(slug: "audible")
        let a1 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://www.audible.com/webplayer?asin=b002v5d7ru&overrideLpio=true")!,
            pageTitle: "Dune",
            ogImageURL: nil,
            descriptor: audible
        ))
        let a2 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://www.audible.com/webplayer?asin=B08G9PRS1K")!,
            pageTitle: "Project Hail Mary",
            ogImageURL: nil,
            descriptor: audible
        ))
        #expect(a1.contentID == "webplayer_B002V5D7RU")
        #expect(a1.canonicalURL.absoluteString == "https://www.audible.com/webplayer?asin=B002V5D7RU")
        #expect(a2.contentID == "webplayer_B08G9PRS1K")
        #expect(a1.contentID != a2.contentID)

        let ytm = try Self.loadDescriptor(slug: "youtube-music")
        let p1 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.youtube.com/playlist?list=PL12345_abc&si=noise")!,
            pageTitle: "Focus - YouTube Music",
            ogImageURL: nil,
            descriptor: ytm
        ))
        let p2 = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.youtube.com/playlist?list=PL99999-xyz")!,
            pageTitle: "Workout - YouTube Music",
            ogImageURL: nil,
            descriptor: ytm
        ))
        #expect(p1.contentID == "playlist_PL12345_abc")
        #expect(p1.canonicalURL.absoluteString == "https://music.youtube.com/playlist?list=PL12345_abc")
        #expect(p2.contentID == "playlist_PL99999-xyz")
        #expect(p1.contentID != p2.contentID)

        let w = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123")!,
            pageTitle: "Song - YouTube Music",
            ogImageURL: nil,
            descriptor: ytm
        ))
        #expect(w.contentID == "watch_dQw4w9WgXcQ")
        #expect(w.canonicalURL.absoluteString == "https://music.youtube.com/watch?v=dQw4w9WgXcQ")

        let appleTV = try Self.loadDescriptor(slug: "appletv")
        #expect(WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://tv.apple.com/us/show/severance/umc.cmc.1srk2goyh2q2zdxcx605w8vtx")!,
            descriptor: appleTV
        ))

        let qqMusic = try Self.loadDescriptor(slug: "qq-music")
        let qqItem = try #require(WebChannelWatchURLParser.parse(
            url: URL(string: "https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV")!,
            pageTitle: "晴天 - QQ音乐",
            ogImageURL: nil,
            descriptor: qqMusic
        ))
        #expect(qqItem.contentID == "n_ryqq_songDetail_0039MnYb0qxYhV")

        let disney = try Self.loadDescriptor(slug: "disneyplus")
        #expect(WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.disneyplus.com/en-gb/play/12345678-abcd")!,
            descriptor: disney
        ))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.disneyplus.com/display/123")!,
            descriptor: disney
        ))

        let crunchy = try Self.loadDescriptor(slug: "crunchyroll")
        #expect(WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.crunchyroll.com/es/watch/G6NQ5DWZ6/episode-1")!,
            descriptor: crunchy
        ))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.crunchyroll.com/es/watching/123")!,
            descriptor: crunchy
        ))

        let iqiyi = try Self.loadDescriptor(slug: "iqiyi")
        #expect(WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.iqiyi.com/intl/v_19rr7qhfg0.html")!,
            descriptor: iqiyi
        ))

        let imdb = try Self.loadDescriptor(slug: "imdb")
        #expect(WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.imdb.com/de/title/tt0133093/")!,
            descriptor: imdb
        ))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(
            URL(string: "https://www.imdb.com/de/title/ttfoo/")!,
            descriptor: imdb
        ))

        let twitch = try Self.loadDescriptor(slug: "twitch")
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/videos/123456789")!, descriptor: twitch))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/shroud/clip/PrettyClip")!, descriptor: twitch))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/shroud")!, descriptor: twitch))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/directory")!, descriptor: twitch))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/search")!, descriptor: twitch))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.twitch.tv/settings")!, descriptor: twitch))
        #expect(!WebChannelWatchURLParser.pathMatchesAnyPattern(url: URL(string: "https://www.twitch.tv/directory")!, descriptor: twitch))

        let soundcloud = try Self.loadDescriptor(slug: "soundcloud")
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/artist/sets/album")!, descriptor: soundcloud))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/artist/track-name")!, descriptor: soundcloud))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/tracks/12345")!, descriptor: soundcloud))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/discover/sets")!, descriptor: soundcloud))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/you/likes")!, descriptor: soundcloud))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/you/sets")!, descriptor: soundcloud))
        #expect(!WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://soundcloud.com/search/sounds")!, descriptor: soundcloud))

        let douyin = try Self.loadDescriptor(slug: "douyin")
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.douyin.com/video/7123456789")!, descriptor: douyin))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://www.douyin.com/note/7123456789")!, descriptor: douyin))
        #expect(WebChannelWatchURLParser.matchesWatchURL(URL(string: "https://live.douyin.com/12345678")!, descriptor: douyin))

        #expect(WebChannelWatchURLParser.pathMatchesAnyPattern(path: "/es/watch", patterns: ["/watch"]))
        #expect(WebChannelWatchURLParser.pathMatchesAnyPattern(path: "/es/watch/123", patterns: ["/watch"]))
        #expect(!WebChannelWatchURLParser.pathMatchesAnyPattern(path: "/es/watching/123", patterns: ["/watch"]))
        #expect(!WebChannelWatchURLParser.pathMatchesAnyPattern(path: "/display/123", patterns: ["/play/"]))
        #expect(!WebChannelWatchURLParser.pathMatchesAnyPattern(path: "/myalbum/123", patterns: ["/album/"]))
    }
}
