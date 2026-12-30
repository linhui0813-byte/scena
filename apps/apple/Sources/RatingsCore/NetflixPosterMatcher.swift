import Foundation

struct NetflixPosterMatch: Sendable {
    let candidate: IMDbSuggestionCandidate
    let verified: Bool
}

/// Title variations expand the search, not the evidence. Only compare complete names and
/// distinct people. IMDb suggestions carry a short list of credits, not a full cast list.
enum NetflixPosterMatcher {
    private static let roman = ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X",
                                "XI", "XII", "XIII", "XIV", "XV", "XVI", "XVII", "XVIII", "XIX", "XX"]
    private static let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]

    private static func counter(_ token: String, spelledOut: Bool = false) -> Int? {
        if let i = Int(token), (1...20).contains(i), String(i) == token { return i }
        if let i = roman.firstIndex(of: token.uppercased()) { return i + 1 }
        if spelledOut, let i = words.firstIndex(of: token.lowercased()) { return i + 1 }
        return nil
    }

    private static func key(_ title: String) -> String { MediaIdentityNormalizer.normalize(title) }

    /// Names are not titles. Preserve initials and articles when comparing cast evidence.
    private static func credits(_ people: [String]) -> Set<String> {
        let locale = Locale(identifier: "en_US_POSIX")
        return Set(people.map { name in
            name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.sorted().joined(separator: " ")
        }.filter { !$0.isEmpty && $0 != "a n" && $0 != "unknown" })
    }

    /// Keep the subtitle when converting numbered parts. In particular, never turn a
    /// standalone title like "1917" or an arbitrary episode number into a sequel.
    private static func variants(_ name: String) -> [String] {
        let tokens = name.split(separator: " ").map(String.init)
        guard tokens.count > 1, tokens.dropLast().contains(where: { $0.contains(where: \.isLetter) }) else { return [] }
        let end = tokens.last!
        var result: [String] = []
        if let n = counter(end), n > 1 {
            result.append((tokens.dropLast() + [Int(end) == nil ? String(n) : roman[n - 1]]).joined(separator: " "))
        }
        if let suffix = name.firstMatch(of: #/\s*\((?:US|U\.S\.|UK|U\.K\.|USA|Australia|Japan|Korea|(?:19|20)\d\d)\)$/#.ignoresCase()) {
            result.append(String(name[..<suffix.range.lowerBound]))
        }
        if let suffix = name.firstMatch(of: #/(?:,\s*M\.D\.|\s+The Series)$/#.ignoresCase()) {
            result.append(String(name[..<suffix.range.lowerBound]))
        }
        let numbered = #/\b(part|chapter|volume|vol\.)\s+([a-z]+|[0-9]+)\b/#.ignoresCase()
        if let part = name.firstMatch(of: numbered), let n = counter(String(part.2), spelledOut: true) {
            let clean = name.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            let forms = [String(n), roman[n - 1]] + (n <= words.count ? [words[n - 1].capitalized] : [])
            for label in forms {
                result.append(clean.replacingOccurrences(of: String(part.0), with: "\(part.1) \(label)"))
            }
            if n == 1, name[part.range.upperBound...].allSatisfy({ $0 == ")" }) {
                result.append(String(name[..<part.range.lowerBound]).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
            }
        }
        if let colon = name.firstIndex(of: ":") {
            let stem = String(name[..<colon]).trimmingCharacters(in: .whitespaces)
            if !stem.isEmpty, name.firstMatch(of: numbered) == nil { result.append(stem) }
        }
        if tokens.count >= 4, let n = counter(tokens[1]), n > 1 {
            result.append(tokens.dropFirst(2).joined(separator: " "))
        }
        if end == "I", tokens.count >= 4, !["and", "or", "am", "did", "do"].contains(tokens[tokens.count - 2].lowercased()) {
            result.append(tokens.dropLast().joined(separator: " "))
        }
        return result
    }

    static func needsMetadata(for query: NetflixPosterQuery) -> Bool {
        !query.id.isEmpty && (query.episode || !query.title.utf8.allSatisfy { $0 < 128 } || !variants(query.title).isEmpty)
    }

    static func queries(for query: NetflixPosterQuery, metadata: NetflixPosterMetadata?) -> [String] {
        guard !query.episode || metadata?.type == "tv",
              query.episode || metadata?.id == nil || metadata?.id == query.id,
              query.type == nil || metadata?.type == nil || query.type == metadata?.type else { return [] }
        let canonical = metadata?.title ?? query.title
        var seen = Set<String>()
        let options = [canonical] + (metadata?.aliases ?? []) + variants(canonical)
        return Array(options.filter { value in
            let normalized = key(value)
            return !normalized.isEmpty && value.count <= 256 && seen.insert(normalized).inserted
        }.prefix(4))
    }

    static func match(_ candidates: [IMDbSuggestionCandidate], for query: NetflixPosterQuery,
                      metadata: NetflixPosterMetadata?) -> NetflixPosterMatch? {
        let searches = queries(for: query, metadata: metadata)
        guard let primary = searches.first else { return nil }
        let original = key(primary)
        let names = Set(([primary] + (metadata?.aliases ?? [])).map(key))
        let aliases = Set(variants(primary).map(key)).subtracting(names)
        let cast = credits(metadata?.cast ?? [])
        let directors = credits(metadata?.directors ?? []).subtracting(cast)
        let kind = query.episode ? "tv" : query.type ?? metadata?.type
        let explicitYear = primary.firstMatch(of: #/\(((?:19|20)\d{2})\)$/#).flatMap { Int($0.1) }
        let displayYear = metadata?.year ?? query.year
        let byID = Dictionary(grouping: candidates, by: \.id)
        var confirmed: [IMDbSuggestionCandidate] = []
        var tentative: [IMDbSuggestionCandidate] = []
        for (id, rows) in byID {
            guard MediaIdentityNormalizer.isValidIMDbID(id), let candidate = rows.first,
                  rows.allSatisfy({ $0.year == candidate.year && $0.qid == candidate.qid && key($0.title) == key(candidate.title) })
            else { continue }
            let tv: Bool
            switch candidate.qid?.lowercased() {
            case "movie", "tvmovie": tv = false
            case "tvseries", "tvminiseries": tv = true
            default: continue
            }
            guard kind == nil || kind == (tv ? "tv" : "movie") else { continue }
            let title = key(candidate.title)
            let exact = names.contains(title)
            let persons = credits((candidate.stars ?? "").split(separator: ",").map(String.init))
            let shared = cast.intersection(persons).count
            // Do not count actor/directors twice. This is additional name evidence only.
            let independentCredit = !persons.isDisjoint(with: directors)
            if tv {
                // A Netflix display date can belong to the latest season. Only a year
                // explicitly included in the series name identifies its premiere.
                guard exact || aliases.contains(title), explicitYear == nil || explicitYear == candidate.year else { continue }
                if shared >= 2 || (explicitYear != nil && shared >= 1) {
                    confirmed.append(candidate)
                } else if exact && explicitYear == nil {
                    tentative.append(candidate)
                }
                continue
            }

            if let a = metadata?.year, let b = query.year, a != b { continue }
            guard let year = displayYear else {
                if exact { tentative.append(candidate) }
                continue
            }
            guard let release = candidate.year, (1888...2200).contains(release), (1888...2200).contains(year) else { continue }
            let distance = abs(year - release)
            if exact {
                if distance == 0 || (distance == 1 && shared >= 2)
                    || (distance <= 3 && shared >= 2 && (shared >= 3 || independentCredit)) {
                    confirmed.append(candidate)
                }
            } else if distance == 0, shared >= 2 {
                // "Series: Final Chapter Part II - Dawn" and "Series: Dawn" must
                // agree on both the series and the distinguishing subtitle.
                let chapter = title.replacingOccurrences(of: #"\bfinal chapter part (?:[ivx]+|[0-9]+) "#,
                                                         with: "", options: .regularExpression)
                let sameNumber = aliases.contains(title) && title.split(separator: " ").count == original.split(separator: " ").count
                let shortened = aliases.contains(title) || chapter == original
                    || aliases.contains(where: { $0.replacingOccurrences(of: " ", with: "") == title })
                if sameNumber || (shortened && independentCredit) { confirmed.append(candidate) }
            }
        }
        if confirmed.count == 1 { return NetflixPosterMatch(candidate: confirmed[0], verified: true) }
        // Netflix can omit the title ID on a localized billboard. IMDb may
        // answer its exact query in English. Keep these matches provisional.
        if confirmed.isEmpty, tentative.isEmpty, query.id.isEmpty, metadata == nil,
           searches.count == 1, MediaIdentityNormalizer.containsCJK(query.title),
           let hit = localizedBillboard(query, candidates), byID[hit.id]?.count == 1,
           !key(hit.title).isEmpty, !MediaIdentityNormalizer.containsCJK(hit.title) {
            return NetflixPosterMatch(candidate: hit, verified: false)
        }
        guard confirmed.isEmpty, tentative.count == 1, let rank = tentative.first?.rank,
              (1...IMDbSuggestionClient.uniqueNoYearMaxRank).contains(rank) else { return nil }
        return NetflixPosterMatch(candidate: tentative[0], verified: false)
    }

    private static func localizedBillboard(_ query: NetflixPosterQuery,
                                           _ candidates: [IMDbSuggestionCandidate]) -> IMDbSuggestionCandidate? {
        if query.type == "movie", let year = query.year,
           case .matched(let hit) = IMDbSuggestionClient.selectMatch(
               candidates: candidates, title: query.title, originalTitle: nil, year: year, mediaType: .movie
           ), hit.year == year { return hit }
        // Series banners often show the latest season's year. Require the top
        // suggestion to be the only series and meet the normal no-year rank limit.
        guard query.type == "tv", !query.episode, let first = candidates.first,
              MediaIdentityNormalizer.isValidIMDbID(first.id),
              let rank = first.rank, (1...IMDbSuggestionClient.uniqueNoYearMaxRank).contains(rank) else { return nil }
        let shows = candidates.filter { ["tvseries", "tvminiseries"].contains($0.qid?.lowercased() ?? "") }
        return shows.count == 1 && shows[0].id == first.id ? first : nil
    }
}
