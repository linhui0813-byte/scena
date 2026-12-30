import Foundation
@testable import RatingsCore
import Testing

@Suite("Netflix poster title and credit evidence")
struct NetflixPosterMatcherTests {
    private let people = ["Marta Díaz", "Lian Cheng", "Lucas Reyes"]
    private let two = "Marta Diaz, Lian Cheng"
    private let directed = "Marta Diaz, Lian Cheng, Nora Fischer"

    private func row(_ name: String, year: Int = 2020, tv: Bool = false, people: String? = nil,
                     id: String = "tt8111222", rank: Int = 42) -> IMDbSuggestionCandidate {
        .init(id: id, title: name, year: year, qid: tv ? "tvSeries" : "movie", rank: rank, stars: people)
    }

    private func resolve(_ name: String, _ rows: [IMDbSuggestionCandidate], tv: Bool = false,
                         directors: [String] = ["Nora Fischer"]) -> NetflixPosterMatch? {
        let query = NetflixPosterQuery(id: "123", title: "本地译名", year: tv ? 2025 : 2020, type: tv ? "tv" : "movie")
        let metadata = NetflixPosterMetadata(title: name, year: query.year, type: query.type,
                                             cast: people, directors: directors, id: "123")
        return NetflixPosterMatcher.match(rows, for: query, metadata: metadata)
    }

    @Test("The latest season year never overrides the premiere year")
    func laterSeason() {
        let query = NetflixPosterQuery(id: "101", title: "Lighthouse", year: 2025, type: "tv")
        let result = NetflixPosterMatcher.match([row("Lighthouse", year: 2016, tv: true)], for: query, metadata: nil)
        #expect(query.year == nil)
        #expect(result?.candidate.year == 2016)
        #expect(result?.verified == false)
        #expect(resolve("Lighthouse", [row("Lighthouse", year: 2016, tv: true, people: two)], tv: true)?.verified == true)
    }

    @Test("A title hit alone cannot confirm an ambiguous series or a repeated name")
    func seriesCast() {
        let one = row("Signal", tv: true, people: "Marta Diaz, Marta Diaz")
        #expect(resolve("Signal", [one], tv: true)?.verified == false)
        let other = row("Signal", tv: true, people: "Other", id: "tt3222211")
        #expect(resolve("Signal", [one, other], tv: true) == nil)
        let hit = row("Signal", tv: true, people: two)
        #expect(resolve("Signal", [hit, other], tv: true)?.candidate.id == hit.id)
        #expect(resolve("Signal", [row("Signal", tv: true, rank: 500_000)], tv: true) == nil)
    }

    @Test("Casts and an explicit premiere annotation identify the correct regional series")
    func regional() {
        let premiere = row("North End", year: 2012, tv: true, people: "Marta Díaz")
        let regional = row("North End", year: 2012, tv: true, people: two)
        #expect(resolve("North End (2012)", [premiere], tv: true)?.verified == true)
        #expect(resolve("North End (2011)", [regional], tv: true) == nil)
        #expect(resolve("North End (U.K.)", [premiere], tv: true) == nil)
        #expect(resolve("North End (U.K.)", [regional], tv: true)?.verified == true)
        #expect(resolve("North End: A Series", [regional], tv: true)?.verified == true)
        #expect(resolve("North End (UK)", [row("North End", people: two)], tv: true) == nil)
    }

    @Test("Chinese billboards without an ID accept only a unique movie in the exact year across scripts")
    func localizedBillboard() {
        let film = row("Mystic River", year: 2003, id: "tt0327056")
        let query = NetflixPosterQuery(id: "", title: "神秘河流", year: 2003, type: "movie")
        let match = NetflixPosterMatcher.match([film], for: query, metadata: nil)
        #expect(match?.candidate.id == "tt0327056" && match?.verified == false)
        let other = row("Different", year: 2003)
        #expect(NetflixPosterMatcher.match([film, other], for: query, metadata: nil) == nil)
        #expect(NetflixPosterMatcher.match([row("Different", year: 2004)], for: query, metadata: nil) == nil)
        #expect(NetflixPosterMatcher.match([row("Different", year: 2003, tv: true)], for: query, metadata: nil) == nil)
        #expect(NetflixPosterMatcher.match([row("其他电影", year: 2003)], for: query, metadata: nil) == nil)
        for missing in [
            NetflixPosterQuery(id: "", title: "神秘河", type: "movie"),
            .init(id: "", title: "神秘河", year: 2003),
            .init(id: "", title: "Other title", year: 2003, type: "movie")
        ] {
            #expect(NetflixPosterMatcher.match([film], for: missing, metadata: nil) == nil)
        }
    }

    @Test("A localized series without an ID needs one top-ranked series result, independent of the season year")
    func localizedSeriesBanner() {
        let query = NetflixPosterQuery(id: "", title: "进击的巨人", year: 2025, type: "tv")
        let show = row("Attack on Titan", year: 2013, tv: true, id: "tt2560140")
        let film = row("Attack on Titan Part 1", year: 2015)
        let result = NetflixPosterMatcher.match([show, film], for: query, metadata: nil)
        #expect(result?.candidate.id == show.id && result?.verified == false)
        #expect(NetflixPosterMatcher.match([film, show], for: query, metadata: nil) == nil)
        #expect(NetflixPosterMatcher.match([show, row("Another show", tv: true)], for: query, metadata: nil) == nil)
        #expect(NetflixPosterMatcher.match([row("Unknown", tv: true, rank: 90000)], for: query, metadata: nil) == nil)
    }

    @Test("A page for another title cannot lend a name or credits")
    func conflictingID() {
        let query = NetflixPosterQuery(id: "765", title: "海")
        let other = NetflixPosterMetadata(title: "Ocean", year: 2020, type: "movie", id: "999")
        #expect(NetflixPosterMatcher.queries(for: query, metadata: other).isEmpty)
        #expect(NetflixPosterMatcher.match([row("Ocean")], for: query, metadata: other) == nil)
    }

    @Test("A confirmed public alternate name can identify a localized film")
    func alternateName() {
        let query = NetflixPosterQuery(id: "765", title: "海")
        let page = NetflixPosterMetadata(title: "Ocean", year: 2020, type: "movie", aliases: ["L'Océan"], id: "765")
        #expect(NetflixPosterMatcher.queries(for: query, metadata: page) == ["Ocean", "L'Océan"])
        #expect(NetflixPosterMatcher.match([row("L'Ocean")], for: query, metadata: page)?.verified == true)
        #expect(NetflixPosterMatcher.match([row("Different")], for: query, metadata: page) == nil)
    }

    @Test("Episode lookups require series identity and reject standalone film matches")
    func episode() {
        let q = NetflixPosterQuery(id: "888", title: "Episode Four", year: 2025, episode: true)
        let series = NetflixPosterMetadata(title: "Shadows", year: 2025, type: "tv", cast: people, id: "333")
        let matches = [row("Shadows", year: 2015, tv: true, people: two), row("Shadows", id: "tt1111166")]
        #expect(NetflixPosterMatcher.queries(for: q, metadata: nil).isEmpty)
        #expect(NetflixPosterMatcher.match(matches, for: q, metadata: series)?.candidate.year == 2015)
        #expect(NetflixPosterMatcher.match([row("Shadows")], for: q, metadata: series) == nil)
    }

    @Test("Alternate release dates require independent corroboration")
    func releaseYear() {
        #expect(resolve("Current", [row("Current", year: 2019, people: two)])?.verified == true)
        #expect(resolve("Current", [row("Current", year: 2021, people: "Marta Diaz")]) == nil)
        #expect(resolve("Current", [row("Current", year: 2022, people: two)]) == nil)
        #expect(resolve("Current", [row("Current", year: 2022, people: directed)])?.verified == true)
        #expect(resolve("Current", [row("Current", year: 2022, people: two + ", Lucas Reyes")])?.verified == true)
        #expect(resolve("Current", [row("Current", year: 2022, people: two)], directors: ["Lian Cheng"]) == nil)
        #expect(resolve("Current", [row("Current", year: 2032, people: directed)]) == nil)
    }

    @Test("Conflicting IDs and inconsistent duplicate rows never break a tie by rank")
    func ambiguity() {
        let first = row("Current", year: 2019, people: two)
        let second = row("Current", year: 2021, people: two, id: "tt9888888", rank: 100)
        #expect(resolve("Current", [first, second]) == nil)
        #expect(resolve("Current", [first, row("Current", year: 2021, people: two)]) == nil)
        #expect(resolve("Current", [first, first])?.candidate.id == first.id)
        #expect(resolve("Current", [row("Current", id: "not-an-id")]) == nil)
    }

    @Test("Series suffixes and reversed billing names still need two distinct cast matches")
    func seriesSuffixes() {
        for (title, short) in [("House, M.D.", "House"), ("Cloud The Series", "Cloud")] {
            let q = NetflixPosterQuery(id: "1", title: title, type: "tv")
            #expect(NetflixPosterMatcher.queries(for: q, metadata: nil).contains(short))
            #expect(resolve(title, [row(short, tv: true, people: "Cheng Lian, Diaz Marta")], tv: true)?.verified == true)
            #expect(resolve(title, [row(short, tv: true, people: "Cheng Lian, Lian Cheng")], tv: true) == nil)
        }
    }

    @Test("Sequel numbers can change representation but not identity")
    func numerals() {
        for (title, alias) in [("Voyage 2", "Voyage II"), ("Voyage IV", "Voyage 4"), ("Voyage 12", "Voyage XII")] {
            let q = NetflixPosterQuery(id: "1", title: title)
            #expect(NetflixPosterMatcher.queries(for: q, metadata: nil).contains(alias))
            #expect(resolve(title, [row(alias, people: two)])?.verified == true)
            #expect(resolve(title, [row(alias, people: "Marta Diaz")]) == nil)
            #expect(resolve(title, [row(alias, year: 2021, people: directed)]) == nil)
            #expect(resolve(title, [row("Voyage III", people: directed)]) == nil)
        }
    }

    @Test("Unrelated numbers and pronouns are not rewritten as sequels")
    func invalidNumerals() {
        for title in ["1917", "Voyage 02", "Voyage 21", "Voyage 1", "VoyageII", "Just You and I"] {
            let q = NetflixPosterQuery(id: "1", title: title)
            #expect(NetflixPosterMatcher.queries(for: q, metadata: nil) == [title])
        }
    }

    @Test("Chapter and part titles must keep the distinguishing subtitle")
    func chapters() {
        let query = "Atlas Part Two: Sunrise"
        #expect(resolve(query, [row("Atlas: Part II - Sunrise", people: directed)])?.verified == true)
        #expect(resolve(query, [row("Atlas: Part I - Sunrise", people: directed)]) == nil)
        #expect(resolve(query, [row("Atlas: Part II - Cast Reacts", people: directed)]) == nil)
        #expect(resolve("Atlas: Sunrise", [row("Atlas: Final Chapter Part II - Sunrise", people: directed)])?.verified == true)
        #expect(resolve("Atlas: Sunrise", [row("Atlas: Final Chapter Part I - Sunset", people: directed)]) == nil)
    }

    @Test("Short movies need an exact date and an extra credit from the director list")
    func shortened() {
        for (full, short) in [("Atlas: Home", "Atlas"), ("Atlas (Part I)", "Atlas"), ("Atlas 3 Open Road", "OpenRoad")] {
            #expect(resolve(full, [row(short, people: directed)])?.verified == true)
            #expect(resolve(full, [row(short, people: two)]) == nil)
            #expect(resolve(full, [row(short, year: 2021, people: directed)]) == nil)
            #expect(resolve(full, [row("Making Of " + short, people: directed)]) == nil)
        }
    }

    @Test("Movie years come from release metadata, including nested labels and bidirectional text")
    func releaseLabels() {
        let schema = #"<script type="application/ld+json">{"@type":"Movie","name":"Sky","url":"https://www.netflix.com/title/123"}</script>"#
        let unrelated = "<ul><li>2017</li><li>Privacy</li></ul>"
        let duration = "<ul><li><span>2020</span></li><li>1h 34m</li></ul>"
        let rating = "<ul><li>2022</li><li>\u{2068}13+\u{2069}</li></ul>"
        #expect(NetflixPosterMetadata.parse(schema + unrelated, id: "123")?.year == nil)
        #expect(NetflixPosterMetadata.parse(schema + unrelated + duration, id: "123")?.year == 2020)
        #expect(NetflixPosterMetadata.parse(schema + rating, id: "123")?.year == 2022)
    }

    @Test("Only a matching episode schema may identify its parent series")
    func metadata() throws {
        let body = #"""
            <script type="application/ld+json">
            {"@type":"TVEpisode","url":"https://www.netflix.com/title/567","partOfSeries":{
              "@type":"TVSeries","name":"Pearl","url":"https://www.netflix.com/us/title/789",
              "alternateName":"Perle","actors":[{"name":"West"}],"director":{"name":"North"}}}
            </script>
            """#
        let info = try #require(NetflixPosterMetadata.parse(body, id: "567", episode: true))
        #expect(info.id == "789" && info.title == "Pearl" && info.type == "tv" && info.year == nil)
        #expect(info.cast == ["West"] && info.directors == ["North"] && info.aliases == ["Perle"])
        #expect(NetflixPosterMetadata.parse(body, id: "567") == nil)
        #expect(NetflixPosterMetadata.parse(body, id: "222", episode: true) == nil)
        #expect(NetflixPosterMetadata.parse(body.replacingOccurrences(of: ".com/us/", with: ".com.example/us/"),
                                            id: "567", episode: true) == nil)
    }
}
