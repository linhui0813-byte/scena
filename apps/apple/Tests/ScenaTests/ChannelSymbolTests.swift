import AppKit
import CoreGraphics
import Foundation
import ScenaDesignSystem
import Testing

@Suite("SF Symbol–Style Monochrome Channel SVG Suite")
struct ChannelSymbolTests {
    @Test("All 32 canonical bundled SVGs load from Bundle resource and fit within [0, 24] with balanced spans")
    func allCanonicalBundledSVGsLoadAndParse() throws {
        #expect(ChannelSymbolLoader.canonicalSlugs.count == 32)

        for slug in ChannelSymbolLoader.canonicalSlugs {
            let url = try #require(
                ChannelSymbolLoader.bundledSymbolURL(slug: slug),
                "Missing bundled SVG for slug '\(slug)'"
            )
            let raw = try String(contentsOf: url, encoding: .utf8)
            #expect(!raw.contains("linearGradient"), "Unexpected gradient in \(slug).svg")
            #expect(!raw.contains("radialGradient"), "Unexpected gradient in \(slug).svg")
            #expect(!raw.contains("<filter"), "Unexpected filter in \(slug).svg")
            #expect(!raw.contains("<text"), "Unexpected text element in \(slug).svg")

            let doc = try #require(
                ChannelSymbolLoader.bundledSymbol(slug: slug),
                "Failed to parse bundled SVG for slug '\(slug)'"
            )
            #expect(doc.viewBox == CGRect(x: 0, y: 0, width: 24, height: 24))
            #expect(!doc.primitives.isEmpty)

            let bbox = doc.boundingBox()
            #expect(!bbox.isNull)
            #expect(bbox.minX >= 0 && bbox.maxX <= 24, "\(slug) X out of bounds: \(bbox)")
            #expect(bbox.minY >= 0 && bbox.maxY <= 24, "\(slug) Y out of bounds: \(bbox)")

            let span = max(bbox.width, bbox.height)
            #expect(span >= 14.5 && span <= 18.5, "\(slug) span \(span) outside [14.5, 18.5]")
            #expect(abs(bbox.midX - 12.0) <= 1.0, "\(slug) midX \(bbox.midX) too far from 12")
            #expect(abs(bbox.midY - 12.0) <= 1.0, "\(slug) midY \(bbox.midY) too far from 12")
        }
    }

    @Test("Slug resolver maps all 30 built-in and plugin IDs including audio/podcast and reading host precedence")
    func slugResolverMapsAllChannels() {
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.netflix") == "netflix")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.primevideo") == "primevideo")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.appletv") == "appletv")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.applemusic") == "apple-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.applepodcasts") == "apple-podcasts")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.audible") == "audible")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.bilibili") == "bilibili")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.crunchyroll") == "crunchyroll")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.disneyplus") == "disneyplus")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.douyin") == "douyin")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.hulu") == "hulu")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.imdb") == "imdb")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.imdb.com/title/tt0133093/") == "imdb")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://movie.douban.com/subject/1291546/") == "douban")
        #expect(ChannelSymbolLoader.slug(forChannelID: "imdb") == "imdb")
        #expect(ChannelSymbolLoader.slug(forChannelID: "douban") == "douban")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.iqiyi") == "iqiyi")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.max") == "max")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.mgtv") == "mgtv")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.migu") == "migu")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.mini4k") == "mini4k")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.neteasemusic") == "netease-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.paramountplus") == "paramountplus")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.qqmusic") == "qq-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.soundcloud") == "soundcloud")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.spotify") == "spotify")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.tencentvideo") == "tencent-video")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.twitch") == "twitch")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.xigua") == "xigua")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.ximalaya") == "ximalaya")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.youku") == "youku")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.youtube") == "youtube")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.youtubemusic") == "youtube-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.weread") == "weread")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.kindle") == "kindle")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://v.qq.com/") == "tencent-video")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://weread.qq.com/") == "weread")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://read.amazon.com/") == "kindle")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://read.amazon.co.jp/") == "kindle")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://read.amazon.co.uk/") == "kindle")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://read.amazon.de/") == "kindle")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.audible.com/library/titles") == "audible")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.audible.co.jp/library/titles") == "audible")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.audible.co.uk/library/titles") == "audible")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.audible.de/library/titles") == "audible")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://y.qq.com/") == "qq-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://music.apple.com/") == "apple-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://podcasts.apple.com/") == "apple-podcasts")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://music.163.com/") == "netease-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://music.youtube.com/") == "youtube-music")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.youtube.com/") == "youtube")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://www.ximalaya.com/") == "ximalaya")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.custom", homeURL: "https://soundcloud.com/") == "soundcloud")
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.scenaplayer.plugin.xiaoyuzhou", homeURL: "https://www.xiaoyuzhoufm.com/") == nil)
        #expect(!ChannelSymbolLoader.canonicalSlugs.contains("xiaoyuzhou"))
        #expect(ChannelSymbolLoader.slug(forChannelID: "com.example.unknown", homeURL: "https://stream.example.org/") == nil)
    }

    @Test("SVG parser handles elliptical arcs (A/a), cubic (C/c/S/s), quadratic (Q/q/T/t), packed flags, and transforms")
    func pathCurvesAndArcsBoundingBoxes() throws {
        // Full circle via two relative elliptical arcs with packed flags `01`
        let arcSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">
          <path d="M12 4a8 8 0 100 16 8 8 0 000-16Z" stroke="currentColor" stroke-width="2"/>
        </svg>
        """
        let arcDoc = try #require(ChannelSVGParser.parse(data: Data(arcSVG.utf8)))
        let arcBox = arcDoc.boundingBox()
        #expect(abs(arcBox.minX - 3.0) < 0.2)
        #expect(abs(arcBox.maxX - 21.0) < 0.2)
        #expect(abs(arcBox.minY - 3.0) < 0.2)
        #expect(abs(arcBox.maxY - 21.0) < 0.2)

        // Quadratic + smooth quadratic (Q/T) and Cubic + smooth cubic (C/S)
        let curveSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">
          <path d="M4 12Q8 4 12 12T20 12" stroke="currentColor" stroke-width="1"/>
          <path d="M4 18C7 14 9 14 12 18S17 22 20 18" stroke="currentColor" stroke-width="1"/>
        </svg>
        """
        let curveDoc = try #require(ChannelSVGParser.parse(data: Data(curveSVG.utf8)))
        let curveBox = curveDoc.boundingBox()
        #expect(curveDoc.primitives.count == 2)
        #expect(curveBox.minX >= 3.0 && curveBox.maxX <= 21.0)
        #expect(curveBox.minY >= 5.0 && curveBox.maxY <= 23.0)

        // Group transform translate + scale
        let xformSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">
          <g transform="translate(2 4) scale(0.5)">
            <rect x="4" y="4" width="16" height="16" fill="currentColor"/>
          </g>
        </svg>
        """
        let xformDoc = try #require(ChannelSVGParser.parse(data: Data(xformSVG.utf8)))
        let xformBox = xformDoc.boundingBox()
        #expect(abs(xformBox.minX - 4.0) < 0.1)
        #expect(abs(xformBox.minY - 6.0) < 0.1)
        #expect(abs(xformBox.width - 8.0) < 0.1)
        #expect(abs(xformBox.height - 8.0) < 0.1)
    }

    @Test("External plugin icon.svg enforces 64 KB cap, rejects corrupt XML, rejects DOCTYPE, and blocks escaping symlinks")
    func externalPluginIconValidation() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-svg-ext-\(UUID().uuidString)", isDirectory: true)
        let pluginDir = tmp.appendingPathComponent("demo", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let validSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">
          <circle cx="12" cy="12" r="8" stroke="currentColor" stroke-width="1.7"/>
        </svg>
        """
        let iconURL = pluginDir.appendingPathComponent("icon.svg")
        try Data(validSVG.utf8).write(to: iconURL)
        let loaded = try #require(ChannelSymbolLoader.loadExternalSymbol(in: pluginDir))
        #expect(loaded.primitives.count == 1)

        // Oversized (> 64 KB) rejected
        let hugeSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><!-- "
            + String(repeating: "x", count: 70 * 1024)
            + " --><circle cx=\"12\" cy=\"12\" r=\"6\"/></svg>"
        try Data(hugeSVG.utf8).write(to: iconURL)
        #expect(ChannelSymbolLoader.loadExternalSymbol(in: pluginDir) == nil)

        // Corrupt XML rejected
        try Data("<svg><path d=\"M1 2\"></svg".utf8).write(to: iconURL)
        #expect(ChannelSymbolLoader.loadExternalSymbol(in: pluginDir) == nil)

        // DOCTYPE / entity injection rejected
        let xxeSVG = "<!DOCTYPE svg [<!ENTITY xxe 'bad'>]><svg viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"5\"/></svg>"
        try Data(xxeSVG.utf8).write(to: iconURL)
        #expect(ChannelSymbolLoader.loadExternalSymbol(in: pluginDir) == nil)

        // Symlink escaping plugin directory rejected
        let outsideSVG = tmp.appendingPathComponent("outside.svg")
        try Data(validSVG.utf8).write(to: outsideSVG)
        try FileManager.default.removeItem(at: iconURL)
        try FileManager.default.createSymbolicLink(at: iconURL, withDestinationURL: outsideSVG)
        #expect(ChannelSymbolLoader.loadExternalSymbol(in: pluginDir) == nil)
    }

    @Test("templateImage(named:side:) returns cached monochrome template NSImage for imdb and douban")
    @MainActor
    func templateImageHelperCachesIMDbAndDouban() throws {
        let imdbImg = try #require(ChannelSymbolLoader.shared.templateImage(named: "imdb", side: 16))
        #expect(imdbImg.isTemplate)
        #expect(imdbImg.size == NSSize(width: 16, height: 16))
        let imdbCached = try #require(ChannelSymbolLoader.shared.templateImage(named: "com.scenaplayer.plugin.imdb", side: 16))
        #expect(imdbImg === imdbCached)

        let doubanImg = try #require(ChannelSymbolLoader.shared.templateImage(named: "douban", side: 16))
        #expect(doubanImg.isTemplate)
        #expect(doubanImg.size == NSSize(width: 16, height: 16))
        #expect(ChannelSymbolLoader.shared.templateImage(named: "nonexistent-symbol-xyz", side: 16) == nil)
    }

    @Test("All 29 mirrored plugin icon.svg files exist and match canonical bundled SVGs byte-for-byte")
    func mirroredPluginSVGsMatchCanonical() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // ScenaTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // worktree root
        let channelsDir = repoRoot.appendingPathComponent("plugins/streaming/channels", isDirectory: true)
        let bundledOnly: Set<String> = ["netflix", "primevideo", "douban"]
        let pluginSlugs = ChannelSymbolLoader.canonicalSlugs.filter { !bundledOnly.contains($0) }
        #expect(pluginSlugs.count == 29)

        for slug in pluginSlugs {
            let mirrorURL = channelsDir.appendingPathComponent("\(slug)/icon.svg")
            let canonicalURL = try #require(ChannelSymbolLoader.bundledSymbolURL(slug: slug))
            let mirrorData = try Data(contentsOf: mirrorURL)
            let canonicalData = try Data(contentsOf: canonicalURL)
            #expect(mirrorData == canonicalData, "Mirror mismatch for \(slug)")
        }
    }
}
