import Foundation
import LibraryPlugin
import Testing

@Suite("NFOMetadataParser Security & Parsing Tests")
struct NFOMetadataParserTests {
    @Test("Parses movie NFO with Kodi ratings, uniqueids, genres, cast cap, and HTTPS-only thumbs")
    func movieNFO() throws {
        let actors = (1...35).map { "<actor><name>Actor \($0)</name><role>Role \($0)</role></actor>" }.joined()
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <movie>
          <title>盗梦空间</title>
          <originaltitle>Inception</originaltitle>
          <premiered>2010-07-16</premiered>
          <runtime>148</runtime>
          <plot>A thief enters dreams.</plot>
          <ratings>
            <rating name="imdb" default="true"><value>8.8</value><votes>2,500,000</votes></rating>
            <rating name="douban"><value>9.4</value><votes>2200000</votes></rating>
          </ratings>
          <uniqueid type="imdb">tt1375666</uniqueid>
          <uniqueid type="tmdb">27205</uniqueid>
          <uniqueid type="douban">3541415</uniqueid>
          <genre>Sci-Fi</genre>
          <genre>Thriller</genre>
          <thumb>http://insecure.example.com/poster.jpg</thumb>
          <thumb>https://image.tmdb.org/t/p/w500/inception.jpg</thumb>
          <fanart>
            <thumb>file:///etc/passwd</thumb>
            <thumb>https://image.tmdb.org/t/p/w1280/inception-bg.jpg</thumb>
          </fanart>
          \(actors)
        </movie>
        """
        let meta = try NFOMetadataParser.parse(data: Data(xml.utf8))
        #expect(meta.rootKind == .movie)
        #expect(meta.title == "盗梦空间")
        #expect(meta.originalTitle == "Inception")
        #expect(meta.year == 2010)
        #expect(meta.runtimeMinutes == 148)
        #expect(meta.plot == "A thief enters dreams.")
        #expect(meta.imdbID == "tt1375666")
        #expect(meta.tmdbID == 27205)
        #expect(meta.doubanID == "3541415")
        #expect(meta.genres == ["Sci-Fi", "Thriller"])
        #expect(meta.ratings.count == 2)
        #expect(meta.ratings.first(where: { $0.source == "imdb" })?.votes == 2_500_000)
        #expect(meta.ratings.first(where: { $0.source == "douban" })?.value == 9.4)
        #expect(meta.cast.count == 30)
        #expect(meta.thumbURLs.map(\.absoluteString) == ["https://image.tmdb.org/t/p/w500/inception.jpg"])
        #expect(meta.fanartURLs.map(\.absoluteString) == ["https://image.tmdb.org/t/p/w1280/inception-bg.jpg"])
    }

    @Test("Parses tvshow and episodedetails NFOs and merges show defaults cleanly")
    func tvAndEpisodeMerge() throws {
        let showXML = """
        <tvshow>
          <title>Severance</title>
          <originaltitle>Severance</originaltitle>
          <year>2022</year>
          <plot>Work-life balance taken literally.</plot>
          <uniqueid type="imdb">tt11280740</uniqueid>
          <genre>Drama</genre>
          <genre>Sci-Fi</genre>
          <rating>8.7</rating>
        </tvshow>
        """
        let epXML = """
        <episodedetails>
          <title>Good News About Hell</title>
          <season>1</season>
          <episode>1</episode>
          <aired>2022-02-18</aired>
          <plot>Mark starts a new day.</plot>
          <runtime>57</runtime>
        </episodedetails>
        """
        let show = try NFOMetadataParser.parse(data: Data(showXML.utf8))
        let ep = try NFOMetadataParser.parse(data: Data(epXML.utf8))
        let merged = ep.mergingShowDefaults(from: show)
        #expect(merged.title == "Good News About Hell")
        #expect(merged.plot == "Mark starts a new day.")
        #expect(merged.imdbID == "tt11280740")
        #expect(merged.genres == ["Drama", "Sci-Fi"])
        #expect(merged.legacyRating == 8.7)
        #expect(merged.season == 1)
        #expect(merged.episode == 1)
    }

    @Test("Rejects XXE DOCTYPE/ENTITY across UTF-8, UTF-16 LE, and UTF-16 BE")
    func xxeRejection() {
        let payload = """
        <?xml version="1.0"?>
        <!DOCTYPE movie [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <movie><title>&xxe;</title></movie>
        """
        #expect(throws: NFOParserError.forbiddenXMLDirective) {
            try NFOMetadataParser.parse(data: Data(payload.utf8))
        }

        let utf16LE = Data([0xFF, 0xFE]) + payload.data(using: .utf16LittleEndian)!
        #expect(throws: NFOParserError.forbiddenXMLDirective) {
            try NFOMetadataParser.parse(data: utf16LE)
        }

        let utf16BE = Data([0xFE, 0xFF]) + payload.data(using: .utf16BigEndian)!
        #expect(throws: NFOParserError.forbiddenXMLDirective) {
            try NFOMetadataParser.parse(data: utf16BE)
        }
    }

    @Test("Rejects NFO payloads over 2 MB")
    func sizeCap() {
        let oversized = Data(repeating: 0x20, count: NFOMetadataParser.maxNFOBytes + 1)
        #expect(throws: NFOParserError.payloadTooLarge(oversized.count)) {
            try NFOMetadataParser.parse(data: oversized)
        }
    }
}
