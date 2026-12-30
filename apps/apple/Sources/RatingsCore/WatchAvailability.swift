import Foundation

public enum WatchOfferKind: String, Codable, Sendable, CaseIterable {
    case local
    case subscription
    case free
    case rent
    case buy

    var sortRank: Int {
        switch self {
        case .local: return 0
        case .subscription: return 1
        case .free: return 2
        case .rent: return 3
        case .buy: return 4
        }
    }
}

public struct WatchAvailabilityProvider: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let offerKind: WatchOfferKind
    public let scenaChannelPluginID: String?
    public let symbolKey: String?
    public let webURL: URL?
    public let localItemID: String?

    public init(
        id: String,
        name: String,
        offerKind: WatchOfferKind,
        scenaChannelPluginID: String? = nil,
        symbolKey: String? = nil,
        webURL: URL? = nil,
        localItemID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.offerKind = offerKind
        self.scenaChannelPluginID = scenaChannelPluginID
        self.symbolKey = symbolKey
        self.webURL = webURL.flatMap { MediaIdentityNormalizer.validatedHTTPSURL($0.absoluteString) }
        self.localItemID = localItemID
    }
}

public struct WatchAvailabilityResult: Codable, Sendable, Equatable {
    public let regionCode: String
    public let providers: [WatchAvailabilityProvider]
    public let source: String
    public let attribution: String?

    public init(
        regionCode: String,
        providers: [WatchAvailabilityProvider],
        source: String,
        attribution: String? = nil
    ) {
        self.regionCode = regionCode
        self.providers = providers
        self.source = source
        self.attribution = attribution
    }

    public static func empty(regionCode: String = StreamingProviderMapper.defaultRegionCode()) -> WatchAvailabilityResult {
        WatchAvailabilityResult(regionCode: regionCode, providers: [], source: "none", attribution: nil)
    }
}

public enum StreamingProviderMapper {
    public struct Mapping: Sendable, Equatable {
        public let canonicalID: String
        public let displayName: String
        public let scenaChannelPluginID: String
        public let symbolKey: String
        public let hostSuffixes: [String]
        let searchHost: String
        let searchPath: String
        let searchQueryKey: String?
        let pathQueryAppend: Bool
    }

    public static let knownMappings: [Mapping] = [
        Mapping(
            canonicalID: "netflix",
            displayName: "Netflix",
            scenaChannelPluginID: "com.scenaplayer.plugin.netflix",
            symbolKey: "netflix",
            hostSuffixes: ["netflix.com"],
            searchHost: "www.netflix.com",
            searchPath: "/search",
            searchQueryKey: "q",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "appletv",
            displayName: "Apple TV+",
            scenaChannelPluginID: "com.scenaplayer.plugin.appletv",
            symbolKey: "appletv",
            hostSuffixes: ["tv.apple.com"],
            searchHost: "tv.apple.com",
            searchPath: "/search",
            searchQueryKey: "term",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "disneyplus",
            displayName: "Disney+",
            scenaChannelPluginID: "com.scenaplayer.plugin.disneyplus",
            symbolKey: "disneyplus",
            hostSuffixes: ["disneyplus.com"],
            searchHost: "www.disneyplus.com",
            searchPath: "/search",
            searchQueryKey: nil,
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "paramountplus",
            displayName: "Paramount+",
            scenaChannelPluginID: "com.scenaplayer.plugin.paramountplus",
            symbolKey: "paramountplus",
            hostSuffixes: ["paramountplus.com"],
            searchHost: "www.paramountplus.com",
            searchPath: "/search/",
            searchQueryKey: nil,
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "crunchyroll",
            displayName: "Crunchyroll",
            scenaChannelPluginID: "com.scenaplayer.plugin.crunchyroll",
            symbolKey: "crunchyroll",
            hostSuffixes: ["crunchyroll.com"],
            searchHost: "www.crunchyroll.com",
            searchPath: "/search",
            searchQueryKey: "q",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "hulu",
            displayName: "Hulu",
            scenaChannelPluginID: "com.scenaplayer.plugin.hulu",
            symbolKey: "hulu",
            hostSuffixes: ["hulu.com"],
            searchHost: "www.hulu.com",
            searchPath: "/search",
            searchQueryKey: "q",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "max",
            displayName: "Max",
            scenaChannelPluginID: "com.scenaplayer.plugin.max",
            symbolKey: "max",
            hostSuffixes: ["max.com", "hbomax.com"],
            searchHost: "play.max.com",
            searchPath: "/search",
            searchQueryKey: nil,
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "primevideo",
            displayName: "Prime Video",
            scenaChannelPluginID: "com.scenaplayer.plugin.primevideo",
            symbolKey: "primevideo",
            hostSuffixes: ["primevideo.com", "amazonvideo.com", "amazon.com"],
            searchHost: "www.primevideo.com",
            searchPath: "/search/ref=atv_nb_sr",
            searchQueryKey: "phrase",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "youtube",
            displayName: "YouTube",
            scenaChannelPluginID: "com.scenaplayer.plugin.youtube",
            symbolKey: "youtube",
            hostSuffixes: ["youtube.com", "youtu.be"],
            searchHost: "www.youtube.com",
            searchPath: "/results",
            searchQueryKey: "search_query",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "bilibili",
            displayName: "Bilibili",
            scenaChannelPluginID: "com.scenaplayer.plugin.bilibili",
            symbolKey: "bilibili",
            hostSuffixes: ["bilibili.com"],
            searchHost: "search.bilibili.com",
            searchPath: "/all",
            searchQueryKey: "keyword",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "iqiyi",
            displayName: "iQIYI",
            scenaChannelPluginID: "com.scenaplayer.plugin.iqiyi",
            symbolKey: "iqiyi",
            hostSuffixes: ["iqiyi.com"],
            searchHost: "so.iqiyi.com",
            searchPath: "/so/q_",
            searchQueryKey: nil,
            pathQueryAppend: true
        ),
        Mapping(
            canonicalID: "tencent-video",
            displayName: "Tencent Video",
            scenaChannelPluginID: "com.scenaplayer.plugin.tencentvideo",
            symbolKey: "tencent-video",
            hostSuffixes: ["v.qq.com", "wetv.vip"],
            searchHost: "v.qq.com",
            searchPath: "/x/search/",
            searchQueryKey: "q",
            pathQueryAppend: false
        ),
        Mapping(
            canonicalID: "youku",
            displayName: "Youku",
            scenaChannelPluginID: "com.scenaplayer.plugin.youku",
            symbolKey: "youku",
            hostSuffixes: ["youku.com"],
            searchHost: "so.youku.com",
            searchPath: "/search_video/q_",
            searchQueryKey: nil,
            pathQueryAppend: true
        ),
        Mapping(
            canonicalID: "mgtv",
            displayName: "Mango TV",
            scenaChannelPluginID: "com.scenaplayer.plugin.mgtv",
            symbolKey: "mgtv",
            hostSuffixes: ["mgtv.com"],
            searchHost: "so.mgtv.com",
            searchPath: "/so",
            searchQueryKey: "k",
            pathQueryAppend: false
        )
    ]

    private static let aliases: [(pattern: String, canonicalID: String, requireWordBoundary: Bool)] = [
        ("netflix", "netflix", false),
        ("apple tv+", "appletv", false),
        ("apple tv plus", "appletv", false),
        ("apple tv", "appletv", false),
        ("disney+", "disneyplus", false),
        ("disney plus", "disneyplus", false),
        ("paramount+", "paramountplus", false),
        ("paramount plus", "paramountplus", false),
        ("crunchyroll", "crunchyroll", false),
        ("hulu", "hulu", false),
        ("hbo max", "max", false),
        ("max", "max", true),
        ("amazon prime video", "primevideo", false),
        ("prime video", "primevideo", false),
        ("amazon video", "primevideo", false),
        ("youtube", "youtube", false),
        ("bilibili", "bilibili", false),
        ("哔哩哔哩", "bilibili", false),
        ("iqiyi", "iqiyi", false),
        ("爱奇艺", "iqiyi", false),
        ("tencent video", "tencent-video", false),
        ("wetv", "tencent-video", false),
        ("腾讯视频", "tencent-video", false),
        ("youku", "youku", false),
        ("优酷", "youku", false),
        ("mango tv", "mgtv", false),
        ("mgtv", "mgtv", false),
        ("芒果tv", "mgtv", false),
        ("芒果 tv", "mgtv", false)
    ]

    public static func defaultRegionCode() -> String {
        let code = (Locale.current.region?.identifier ?? "US").uppercased()
        return sanitizedRegionCode(code)
    }

    public static func sanitizedRegionCode(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard upper.count == 2, upper.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return "US"
        }
        return upper
    }

    public static func mapping(forProviderName rawName: String) -> Mapping? {
        let lowered = rawName
            .precomposedStringWithCompatibilityMapping
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !lowered.isEmpty else { return nil }
        for alias in aliases {
            let hit: Bool
            if alias.requireWordBoundary {
                hit = matchesWordBoundary(lowered, token: alias.pattern)
            } else {
                hit = lowered.contains(alias.pattern)
            }
            if hit {
                return knownMappings.first(where: { $0.canonicalID == alias.canonicalID })
            }
        }
        return nil
    }

    public static func searchURL(for mapping: Mapping, title: String?) -> URL? {
        let cleanedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents()
        components.scheme = "https"
        components.host = mapping.searchHost
        if mapping.pathQueryAppend, !cleanedTitle.isEmpty {
            let encoded = cleanedTitle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanedTitle
            components.percentEncodedPath = mapping.searchPath + encoded
        } else {
            components.path = mapping.searchPath
        }
        if let queryKey = mapping.searchQueryKey, !cleanedTitle.isEmpty {
            components.queryItems = [URLQueryItem(name: queryKey, value: cleanedTitle)]
        }
        return components.url.flatMap { MediaIdentityNormalizer.validatedHTTPSURL($0.absoluteString) }
    }

    public static func searchURL(forChannelPluginID pluginID: String, title: String?) -> URL? {
        guard let mapping = knownMappings.first(where: { $0.scenaChannelPluginID == pluginID }) else { return nil }
        return searchURL(for: mapping, title: title)
    }

    public static func mapRawProvider(
        name rawName: String,
        offerKind: WatchOfferKind,
        title: String?,
        rawURL: URL? = nil
    ) -> WatchAvailabilityProvider {
        let cleanedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeRawURL = rawURL.flatMap { MediaIdentityNormalizer.validatedHTTPSURL($0.absoluteString) }
        if let mapping = mapping(forProviderName: cleanedName) {
            let directMatchesHost = safeRawURL.map { url in
                guard let host = url.host?.lowercased() else { return false }
                return mapping.hostSuffixes.contains { host == $0 || host.hasSuffix(".\($0)") }
            } ?? false
            let resolvedURL = directMatchesHost ? safeRawURL : (searchURL(for: mapping, title: title) ?? safeRawURL)
            return WatchAvailabilityProvider(
                id: "\(mapping.canonicalID)-\(offerKind.rawValue)",
                name: mapping.displayName,
                offerKind: offerKind,
                scenaChannelPluginID: mapping.scenaChannelPluginID,
                symbolKey: mapping.symbolKey,
                webURL: resolvedURL
            )
        }
        let fallbackID = MediaIdentityNormalizer.normalize(cleanedName).replacingOccurrences(of: " ", with: "-")
        return WatchAvailabilityProvider(
            id: "\(fallbackID.isEmpty ? "provider" : fallbackID)-\(offerKind.rawValue)",
            name: cleanedName,
            offerKind: offerKind,
            scenaChannelPluginID: nil,
            symbolKey: nil,
            webURL: safeRawURL
        )
    }

    public static func deduplicateAndSort(_ providers: [WatchAvailabilityProvider]) -> [WatchAvailabilityProvider] {
        var bestByKey: [String: WatchAvailabilityProvider] = [:]
        var orderedKeys: [String] = []
        for provider in providers {
            let key = provider.offerKind == .local
                ? "local:\(provider.localItemID ?? provider.id)"
                : (provider.symbolKey ?? MediaIdentityNormalizer.normalize(provider.name))
            if let existing = bestByKey[key] {
                if provider.offerKind.sortRank < existing.offerKind.sortRank {
                    bestByKey[key] = provider
                }
            } else {
                bestByKey[key] = provider
                orderedKeys.append(key)
            }
        }
        return orderedKeys
            .compactMap { bestByKey[$0] }
            .sorted { lhs, rhs in
                if lhs.offerKind.sortRank != rhs.offerKind.sortRank {
                    return lhs.offerKind.sortRank < rhs.offerKind.sortRank
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private static func matchesWordBoundary(_ text: String, token: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0 == token }
    }
}
