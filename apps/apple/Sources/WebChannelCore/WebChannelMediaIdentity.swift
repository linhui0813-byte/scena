import Foundation

public struct WebChannelWatchProvider: Codable, Sendable, Equatable {
    public let name: String
    public let offer: String // "subscription" | "free" | "rent" | "buy"
    public let href: String?

    public init(name: String, offer: String, href: String? = nil) {
        self.name = name
        self.offer = offer
        self.href = href
    }
}

public struct WebChannelMediaIdentity: Codable, Sendable, Equatable {
    public let kind: String // "movie" | "tv"
    public let title: String
    public let originalTitle: String?
    public let showTitle: String?
    public let year: Int?
    public let imdbID: String?
    public let doubanID: String?
    public let canonicalURL: URL
    public let isCNChannel: Bool
    public let source: String // "json-ld" | "og" | "title"
    public let watchProviders: [WebChannelWatchProvider]

    public init(
        kind: String,
        title: String,
        originalTitle: String? = nil,
        showTitle: String? = nil,
        year: Int? = nil,
        imdbID: String? = nil,
        doubanID: String? = nil,
        canonicalURL: URL,
        isCNChannel: Bool,
        source: String,
        watchProviders: [WebChannelWatchProvider] = []
    ) {
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.showTitle = showTitle
        self.year = year
        self.imdbID = imdbID
        self.doubanID = doubanID
        self.canonicalURL = canonicalURL
        self.isCNChannel = isCNChannel
        self.source = source
        self.watchProviders = watchProviders
    }
}

/// Pure, side-effect-free parser turning read-only page metadata (`application/ld+json`,
/// `og:*`, `document.title`, `mediaSession`) into a canonical `WebChannelMediaIdentity`.
public enum WebChannelMediaIdentityParser {
    public static let maxPayloadBytes = 64 * 1024
    public static let maxJSONLDBlockBytes = 16 * 1024
    public static let maxJSONLDBlocks = 8

    private static let detailPathMarkers: [String] = [
        "/title/",
        "/detail/",
        "/movies/",
        "/series/",
        "/show/"
    ]

    private static let genericTitles: Set<String> = [
        "netflix",
        "home",
        "browse",
        "sign in",
        "prime video",
        "amazon prime video",
        "home - netflix",
        "browse - netflix"
    ]

    private static let streamingSiteSuffixes: [String] = [
        "Netflix Official Site",
        "Netflix",
        "Prime Video",
        "Amazon Prime Video",
        "iQIYI",
        "爱奇艺",
        "bilibili",
        "哔哩哔哩"
    ]

    private struct RawWatchProvider: Decodable {
        let name: String?
        let offer: String?
        let href: String?
    }

    private struct RawPayload: Decodable {
        let jsonLDBlocks: [String]?
        let ogTitle: String?
        let ogType: String?
        let ogImage: String?
        let metaTitle: String?
        let documentTitle: String?
        let href: String?
        let mediaSessionTitle: String?
        let mediaSessionArtist: String?
        let domTitle: String?
        let domYear: Int?
        let domMediaTypeHint: String?
        let domWatchProviders: [RawWatchProvider]?
    }

    public static func isMediaDetailOrWatchRoute(url: URL, descriptor: WebChannelDescriptor) -> Bool {
        guard descriptor.resolvedCategory != .music,
              descriptor.resolvedCategory != .reading,
              url.scheme?.lowercased() == "https" else {
            return false
        }
        if WebChannelWatchURLParser.pathMatchesAnyPattern(url: url, descriptor: descriptor) {
            return true
        }
        let host = (url.host ?? "").lowercased()
        let isNetflixHost = host == "netflix.com" || host.hasSuffix(".netflix.com")
        if isNetflixHost,
           let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           items.contains(where: { item in
               guard item.name.lowercased() == "jbv", let value = item.value, !value.isEmpty else {
                   return false
               }
               return value.allSatisfy { $0.isASCII && $0.isNumber }
           }) {
            return true
        }
        let lowerPath = url.path.lowercased()
        return detailPathMarkers.contains { lowerPath.contains($0) }
    }

    private struct JSONLDHit {
        var kind: String
        var title: String
        var originalTitle: String?
        var showTitle: String?
        var year: Int?
        var imdbID: String?
        var doubanID: String?
    }

    public static func parse(
        rawJSON: String,
        descriptor: WebChannelDescriptor,
        currentURL: URL
    ) -> WebChannelMediaIdentity? {
        guard descriptor.resolvedCategory != .music,
              descriptor.resolvedCategory != .reading else { return nil }
        guard rawJSON.utf8.count <= maxPayloadBytes,
              let data = rawJSON.data(using: .utf8),
              let payload = try? JSONDecoder().decode(RawPayload.self, from: data) else {
            return nil
        }
        let pageURL = payload.href.flatMap { WebChannelNavigationPolicy.validatedHTTPSURL($0) } ?? currentURL
        guard pageURL.scheme?.lowercased() == "https" else { return nil }

        let isEligibleRoute = isMediaDetailOrWatchRoute(url: pageURL, descriptor: descriptor)
        let isCN = descriptor.resolvedCategory == .cn
        let urlIMDbID = extractIMDbIDFromPageURL(pageURL)
        let domProviders = parseWatchProviders(payload.domWatchProviders, pageURL: pageURL)

        // 1. Inspect up to 8 JSON-LD blocks (<= 16 KB each).
        if let blocks = payload.jsonLDBlocks {
            for rawBlock in blocks.prefix(maxJSONLDBlocks) {
                guard rawBlock.utf8.count <= maxJSONLDBlockBytes,
                      let blockData = rawBlock.data(using: .utf8),
                      let jsonObj = try? JSONSerialization.jsonObject(with: blockData) else {
                    continue
                }
                if let hit = findMediaHit(in: jsonObj, depth: 0) {
                    return WebChannelMediaIdentity(
                        kind: hit.kind,
                        title: hit.title,
                        originalTitle: hit.originalTitle,
                        showTitle: hit.showTitle,
                        year: hit.year,
                        imdbID: hit.imdbID ?? urlIMDbID,
                        doubanID: hit.doubanID,
                        canonicalURL: pageURL,
                        isCNChannel: isCN,
                        source: "json-ld",
                        watchProviders: domProviders
                    )
                }
            }
        }

        // 2. Without JSON-LD Movie/TVSeries/TVEpisode, require a verified watch/detail route.
        guard isEligibleRoute else { return nil }

        let domTitle = cleanedCandidate(payload.domTitle, descriptor: descriptor)
        let ogTitle = cleanedCandidate(payload.ogTitle, descriptor: descriptor)
        let metaTitle = cleanedCandidate(payload.metaTitle, descriptor: descriptor)
        let docTitle = cleanedCandidate(payload.documentTitle, descriptor: descriptor)
        let msTitle = cleanedCandidate(payload.mediaSessionTitle, descriptor: descriptor)

        let rawChosen = domTitle ?? ogTitle ?? metaTitle ?? docTitle ?? msTitle
        guard let rawChosen else { return nil }
        let (strippedTitle, extractedYear) = extractTrailingYear(from: rawChosen)
        guard !strippedTitle.isEmpty,
              strippedTitle.lowercased() != descriptor.name.lowercased(),
              !genericTitles.contains(strippedTitle.lowercased()) else {
            return nil
        }
        let validDOMYear = payload.domYear.flatMap { (1888...2035).contains($0) ? $0 : nil }
        let lowerHint = (payload.domMediaTypeHint ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerOGType = (payload.ogType ?? "").lowercased()
        let kind = (lowerHint == "tv" || lowerOGType.contains("tv") || lowerOGType.contains("episode") || lowerOGType.contains("series"))
            ? "tv"
            : "movie"
        let source = (domTitle == nil && ogTitle != nil) ? "og" : "title"
        return WebChannelMediaIdentity(
            kind: kind,
            title: strippedTitle,
            originalTitle: nil,
            showTitle: kind == "tv" ? strippedTitle : nil,
            year: validDOMYear ?? extractedYear,
            imdbID: urlIMDbID,
            doubanID: nil,
            canonicalURL: pageURL,
            isCNChannel: isCN,
            source: source,
            watchProviders: domProviders
        )
    }

    private static func extractIMDbIDFromPageURL(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              host == "imdb.com" || host == "www.imdb.com" || host == "m.imdb.com" else {
            return nil
        }
        let parts = url.pathComponents
        guard let idx = parts.firstIndex(of: "title"), idx + 1 < parts.count else {
            return nil
        }
        let candidate = parts[idx + 1].lowercased()
        let digits = candidate.dropFirst(2)
        guard candidate.hasPrefix("tt"),
              (5...12).contains(digits.count),
              digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return candidate
    }

    private static let deniedWatchProviderSubstrings: [String] = [
        "watchlist", "added by", "sign in", "create account",
        "see all", "more options", "add to list", "episodes", "trailer"
    ]

    private static let deniedWatchProviderPrefixes: [String] = [
        "add ", "added ", "remove ", "sign ", "log in", "create ", "watch options", "watch now"
    ]

    private static func isValidWatchProviderName(raw: String, cleaned: String) -> Bool {
        guard !raw.contains("\n"), !raw.contains("\r"),
              !cleaned.isEmpty, cleaned.count <= 48 else {
            return false
        }
        let lower = cleaned.lowercased()
        if deniedWatchProviderSubstrings.contains(where: { lower.contains($0) }) { return false }
        if deniedWatchProviderPrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return !words.contains("rate") && !words.contains("rated")
    }

    private static func parseWatchProviders(_ raw: [RawWatchProvider]?, pageURL: URL) -> [WebChannelWatchProvider] {
        guard let raw, !raw.isEmpty else { return [] }
        let allowedOffers: Set<String> = ["subscription", "free", "rent", "buy"]
        let isIMDbHost = ["imdb.com", "www.imdb.com", "m.imdb.com"].contains((pageURL.host ?? "").lowercased())
        var seen = Set<String>()
        var result: [WebChannelWatchProvider] = []
        for item in raw.prefix(20) {
            guard let rawName = item.name, let name = cleanString(rawName),
                  isValidWatchProviderName(raw: rawName, cleaned: name) else { continue }
            let rawOffer = (item.offer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let offer = allowedOffers.contains(rawOffer) ? rawOffer : "subscription"
            guard seen.insert("\(name.lowercased())|\(offer)").inserted else { continue }
            var safeHref: String?
            if let rawHref = item.href?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHref.isEmpty {
                let lowerHref = rawHref.lowercased()
                if lowerHref.contains("watchlist") || lowerHref.contains("registration/signin") || lowerHref.contains("ap/signin") {
                    continue
                }
                if rawHref.hasPrefix("/"), isIMDbHost,
                   let resolved = URL(string: rawHref, relativeTo: pageURL)?.absoluteURL {
                    safeHref = WebChannelNavigationPolicy.validatedHTTPSURL(resolved.absoluteString)?.absoluteString
                } else {
                    safeHref = WebChannelNavigationPolicy.validatedHTTPSURL(rawHref)?.absoluteString
                }
            }
            result.append(WebChannelWatchProvider(name: name, offer: offer, href: safeHref))
        }
        return result
    }

    private static func findMediaHit(in node: Any, depth: Int) -> JSONLDHit? {
        guard depth <= 4 else { return nil }
        if let array = node as? [Any] {
            for item in array {
                if let hit = findMediaHit(in: item, depth: depth + 1) { return hit }
            }
            return nil
        }
        guard let dict = node as? [String: Any] else { return nil }

        let types = extractTypes(from: dict["@type"])
        if let matchedType = types.first(where: {
            $0 == "movie" || $0 == "tvseries" || $0 == "tvseason" || $0 == "tvepisode"
        }) {
            let ids = extractExternalIDs(from: dict["sameAs"])
            if matchedType == "tvepisode" {
                let series = dict["partOfSeries"] as? [String: Any]
                let seriesName = cleanString(series?["name"] as? String)
                    .map { stripStreamingTitleNoise($0, channelName: "") }
                let epName = cleanString(dict["name"] as? String)
                    .map { stripStreamingTitleNoise($0, channelName: "") }
                let seriesIDs = extractExternalIDs(from: series?["sameAs"])
                let titleSource = seriesName ?? epName
                guard let rawTitle = titleSource else { return nil }
                let (cleanTitle, yearFromTitle) = extractTrailingYear(from: rawTitle)
                let year = extractYear(from: series ?? dict) ?? yearFromTitle
                return JSONLDHit(
                    kind: "tv",
                    title: cleanTitle,
                    originalTitle: cleanString(series?["alternateName"] as? String)
                        ?? cleanString(dict["alternateName"] as? String),
                    showTitle: seriesName.map { extractTrailingYear(from: $0).title },
                    year: year,
                    imdbID: seriesIDs.imdb ?? ids.imdb,
                    doubanID: seriesIDs.douban ?? ids.douban
                )
            }
            guard let rawTitle = cleanString(dict["name"] as? String) else { return nil }
            let normalizedTitle = stripStreamingTitleNoise(rawTitle, channelName: "")
            let (cleanTitle, yearFromTitle) = extractTrailingYear(from: normalizedTitle)
            let isTV = matchedType == "tvseries" || matchedType == "tvseason"
            return JSONLDHit(
                kind: isTV ? "tv" : "movie",
                title: cleanTitle,
                originalTitle: cleanString(dict["alternateName"] as? String),
                showTitle: isTV ? cleanTitle : nil,
                year: extractYear(from: dict) ?? yearFromTitle,
                imdbID: ids.imdb,
                doubanID: ids.douban
            )
        }

        if let graph = dict["@graph"] {
            return findMediaHit(in: graph, depth: depth + 1)
        }
        return nil
    }

    private static func extractTypes(from value: Any?) -> [String] {
        if let str = value as? String {
            return [str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        }
        if let arr = value as? [Any] {
            return arr.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        }
        return []
    }

    private static func extractExternalIDs(from sameAs: Any?) -> (imdb: String?, douban: String?) {
        var candidates: [String] = []
        if let single = sameAs as? String {
            candidates.append(single)
        } else if let list = sameAs as? [Any] {
            candidates = list.compactMap { $0 as? String }
        }
        var imdb: String?
        var douban: String?
        for raw in candidates {
            guard let url = WebChannelNavigationPolicy.validatedHTTPSURL(raw),
                  let host = url.host?.lowercased() else {
                continue
            }
            let parts = url.pathComponents
            if imdb == nil && (host == "imdb.com" || host == "www.imdb.com" || host == "m.imdb.com"),
               let idx = parts.firstIndex(of: "title"), idx + 1 < parts.count {
                let candidate = parts[idx + 1].lowercased()
                let digits = candidate.dropFirst(2)
                if candidate.hasPrefix("tt"), (5...12).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    imdb = candidate
                }
            }
            if douban == nil && host == "movie.douban.com",
               let idx = parts.firstIndex(of: "subject"), idx + 1 < parts.count {
                let candidate = parts[idx + 1]
                if (5...12).contains(candidate.count), candidate.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    douban = candidate
                }
            }
        }
        return (imdb, douban)
    }

    private static func extractYear(from dict: [String: Any]) -> Int? {
        for key in ["datePublished", "startDate", "copyrightYear", "releasedEvent"] {
            if let num = dict[key] as? Int, (1888...2200).contains(num) {
                return num
            }
            if let str = dict[key] as? String, let year = parseFourDigitYear(str) {
                return year
            }
        }
        return nil
    }

    private static func parseFourDigitYear(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, let year = Int(trimmed.prefix(4)), (1888...2200).contains(year) else {
            return nil
        }
        return year
    }

    private static func stripLeadingWatchPrefix(_ text: String) -> String {
        guard text.count > 6, text.lowercased().hasPrefix("watch ") else {
            return text
        }
        let rest = text.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? text : rest
    }

    public static func stripStreamingTitleNoise(_ text: String, channelName: String) -> String {
        let stripped = WebChannelWatchURLParser.cleanTitle(
            text,
            channelName: channelName,
            extraSuffixes: streamingSiteSuffixes
        )
        let withoutWatch = stripLeadingWatchPrefix(stripped)
        return withoutWatch.isEmpty ? text : withoutWatch
    }

    private static func cleanedCandidate(_ raw: String?, descriptor: WebChannelDescriptor) -> String? {
        guard let text = cleanString(raw),
              !genericTitles.contains(text.lowercased()) else { return nil }
        let cleaned = stripStreamingTitleNoise(text, channelName: descriptor.name)
        guard !cleaned.isEmpty,
              cleaned.lowercased() != descriptor.name.lowercased(),
              !genericTitles.contains(cleaned.lowercased()) else { return nil }
        return cleaned
    }

    private static func cleanString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    public static func extractTrailingYear(from raw: String) -> (title: String, year: Int?) {
        let pattern = #"\s*[\(（]((?:18|19|20)\d{2})[\)）]\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let fullRange = Range(match.range, in: raw),
              let yearRange = Range(match.range(at: 1), in: raw),
              let year = Int(raw[yearRange]),
              (1888...2200).contains(year) else {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let stripped = raw[..<fullRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (stripped.isEmpty ? raw : stripped, year)
    }
}
