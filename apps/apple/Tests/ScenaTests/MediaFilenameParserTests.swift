import Foundation
import LibraryPlugin
import Testing

@Suite("MediaFilenameParser Tests")
struct MediaFilenameParserTests {
    @Test("Parses movie titles, years, release tags, and year-as-title guards")
    func movieParsing() {
        let m1 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Inception (2010).mp4"), currentYear: 2026)
        #expect(m1.kind == .movie)
        #expect(m1.title == "Inception")
        #expect(m1.year == 2010)

        let m2 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Inception.2010.1080p.BluRay.x265-GRP.mkv"), currentYear: 2026)
        #expect(m2.kind == .movie)
        #expect(m2.title == "Inception")
        #expect(m2.year == 2010)
        #expect(m2.sourceTags.contains("1080p"))
        #expect(m2.sourceTags.contains("BluRay"))
        #expect(m2.sourceTags.contains("HEVC"))

        let m3 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/2001 A Space Odyssey (1968).mp4"), currentYear: 2026)
        #expect(m3.kind == .movie)
        #expect(m3.title == "2001 A Space Odyssey")
        #expect(m3.year == 1968)

        let m4 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/1917 (2019).mp4"), currentYear: 2026)
        #expect(m4.kind == .movie)
        #expect(m4.title == "1917")
        #expect(m4.year == 2019)

        let m5 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/1917.2019.1080p.BluRay.mkv"), currentYear: 2026)
        #expect(m5.title == "1917")
        #expect(m5.year == 2019)

        let m6 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Blade.Runner.2049.2017.2160p.UHD.BluRay.HDR.DV.Atmos.mkv"), currentYear: 2026)
        #expect(m6.title == "Blade Runner 2049")
        #expect(m6.year == 2017)
        #expect(m6.sourceTags.contains("4K"))
        #expect(m6.sourceTags.contains("HDR"))
        #expect(m6.sourceTags.contains("DV"))
        #expect(m6.sourceTags.contains("Atmos"))

        let m7 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Spider-Man.2002.1080p.mp4"), currentYear: 2026)
        #expect(m7.title == "Spider-Man")
        #expect(m7.year == 2002)
    }

    @Test("Parses CJK and bilingual movies and TV shows")
    func cjkAndBilingualParsing() {
        let c1 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/流浪地球2.2023.2160p.WEB-DL.HEVC.mkv"), currentYear: 2026)
        #expect(c1.kind == .movie)
        #expect(c1.title == "流浪地球2")
        #expect(c1.year == 2023)
        #expect(c1.sourceTags.contains("4K"))
        #expect(c1.sourceTags.contains("WEB-DL"))
        #expect(c1.sourceTags.contains("HEVC"))

        let c2 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/繁花.Blossoms.Shanghai.S01E01.mp4"), currentYear: 2026)
        #expect(c2.kind == .episode)
        #expect(c2.title == "繁花 Blossoms Shanghai")
        #expect(c2.season == 1)
        #expect(c2.episode == 1)

        let c3 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/三体.第01季第05集.2023.4K.mp4"), currentYear: 2026)
        #expect(c3.kind == .episode)
        #expect(c3.title == "三体")
        #expect(c3.season == 1)
        #expect(c3.episode == 5)
        #expect(c3.year == 2023)

        let c4 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/权力的游戏.第一季第三话.mp4"), currentYear: 2026)
        #expect(c4.kind == .episode)
        #expect(c4.title == "权力的游戏")
        #expect(c4.season == 1)
        #expect(c4.episode == 3)

        let c5 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/漫长的季节.第十二集.mp4"), currentYear: 2026)
        #expect(c5.kind == .episode)
        #expect(c5.season == 1)
        #expect(c5.episode == 12)

        let c6 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/某综艺.第05期.mp4"), currentYear: 2026)
        #expect(c6.kind == .episode)
        #expect(c6.episode == 5)
    }

    @Test("Parses SxxEyy, multi-episode, NxNN, EPxx, and parent-folder Season patterns")
    func tvPatterns() {
        let t1 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Severance.S01E02.Half.Loop.1080p.WEB-DL.mp4"))
        #expect(t1.kind == .episode)
        #expect(t1.title == "Severance")
        #expect(t1.season == 1)
        #expect(t1.episode == 2)
        #expect(t1.episodeEnd == nil)
        #expect(t1.episodeTitle == "Half Loop")

        let t2 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.S1.E2.mp4"))
        #expect(t2.kind == .episode)
        #expect(t2.season == 1)
        #expect(t2.episode == 2)

        let t3 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.S01E02-E03.mp4"))
        #expect(t3.kind == .episode)
        #expect(t3.season == 1)
        #expect(t3.episode == 2)
        #expect(t3.episodeEnd == 3)

        let t4 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.S01E02E03.mp4"))
        #expect(t4.kind == .episode)
        #expect(t4.episode == 2)
        #expect(t4.episodeEnd == 3)

        let t5 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.1x02.mp4"))
        #expect(t5.kind == .episode)
        #expect(t5.season == 1)
        #expect(t5.episode == 2)

        let t6 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.EP05.mp4"))
        #expect(t6.kind == .episode)
        #expect(t6.episode == 5)

        let t7 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show.E03.mp4"))
        #expect(t7.kind == .episode)
        #expect(t7.episode == 3)

        let t8 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show Name (2022)/Season 02/04.mp4"))
        #expect(t8.kind == .episode)
        #expect(t8.title == "Show Name")
        #expect(t8.year == 2022)
        #expect(t8.season == 2)
        #expect(t8.episode == 4)

        let t9 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/TV/Show Name (2022)/Season 02/04 - The Storm.mp4"))
        #expect(t9.kind == .episode)
        #expect(t9.season == 2)
        #expect(t9.episode == 4)
        #expect(t9.episodeTitle == "The Storm")
    }

    @Test("Rejects codec, resolution, and ordinary words as false-positive episodes")
    func antiFalsePositives() {
        let f1 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Demo.x265.1080p.mp4"))
        #expect(f1.kind == .movie)
        #expect(f1.episode == nil)

        let f2 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Demo.1080x720.mp4"))
        #expect(f2.kind == .movie)
        #expect(f2.episode == nil)

        let f3 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Movies/Episode.Guide.mp4"))
        #expect(f3.kind == .movie)
        #expect(f3.episode == nil)

        let f4 = MediaFilenameParser.parse(fileURL: URL(fileURLWithPath: "/Music/Track_01_x265.flac"))
        #expect(f4.kind == .audio)
        #expect(f4.title == "Track 01 x265")
    }
}
