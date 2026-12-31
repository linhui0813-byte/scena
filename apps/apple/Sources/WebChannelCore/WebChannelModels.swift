import Foundation
import RatingsCore

public enum WebChannelValidationError: Error, LocalizedError, Equatable, Sendable {
    case emptyChannelID
    case emptyChannelName
    case invalidHomeURL(String)
    case emptyAllowedHosts
    case invalidHostPattern(String)
    case invalidRegionPreset(String)
    case invalidAssetPath(String)
    case assetOutsidePluginDirectory(String)
    case assetNotFound(String)
    case invalidHistoryPattern(String)
    case invalidRecentlyEnjoyed(String)
    case invalidDarkTheme(String)
    case reservedDataStoreID(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyChannelID:
            return "Web channel descriptor requires a non-empty id."
        case .emptyChannelName:
            return "Web channel descriptor requires a non-empty name."
        case .invalidHomeURL(let raw):
            return "Web channel homeURL '\(raw)' must be a valid https:// URL with a host."
        case .emptyAllowedHosts:
            return "Web channel descriptor must declare at least one allowedHosts entry."
        case .invalidHostPattern(let raw):
            return "Invalid host pattern '\(raw)' in web channel descriptor."
        case .invalidRegionPreset(let detail):
            return "Invalid web channel region preset: \(detail)"
        case .invalidAssetPath(let path):
            return "Invalid web channel asset path '\(path)'."
        case .assetOutsidePluginDirectory(let path):
            return "Web channel asset path '\(path)' escapes the plugin directory."
        case .assetNotFound(let path):
            return "Web channel asset not found at '\(path)'."
        case .invalidHistoryPattern(let detail):
            return "Invalid web channel historyPatterns entry: \(detail)"
        case .invalidRecentlyEnjoyed(let detail):
            return "Invalid web channel recentlyEnjoyed config: \(detail)"
        case .invalidDarkTheme(let detail):
            return "Invalid web channel darkTheme config: \(detail)"
        case .reservedDataStoreID(let uuid):
            return "isolatedDataStoreID '\(uuid.uuidString)' is reserved for Scena shared profiles."
        }
    }
}

public struct WebChannelDarkThemeCookieHint: Codable, Sendable, Equatable {
    public let name: String
    public let value: String
    public let mergeSeparator: String?
    public let skipIfContains: [String]

    enum CodingKeys: String, CodingKey {
        case name
        case value
        case mergeSeparator
        case skipIfContains
    }

    public init(name: String, value: String, mergeSeparator: String? = nil, skipIfContains: [String] = []) {
        self.name = name
        self.value = value
        self.mergeSeparator = mergeSeparator
        self.skipIfContains = skipIfContains
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.value = try container.decode(String.self, forKey: .value)
        self.mergeSeparator = try container.decodeIfPresent(String.self, forKey: .mergeSeparator)
        self.skipIfContains = try container.decodeIfPresent([String].self, forKey: .skipIfContains) ?? []
    }
}

public struct WebChannelDarkThemeConfig: Codable, Sendable, Equatable {
    public static let maxCookies = 4
    public static let maxLocalStorageEntries = 4
    public static let maxValueLength = 128

    public let colorScheme: String?
    public let cookies: [WebChannelDarkThemeCookieHint]
    public let localStorage: [String: String]

    enum CodingKeys: String, CodingKey {
        case colorScheme
        case cookies
        case localStorage
    }

    public init(
        colorScheme: String? = "dark",
        cookies: [WebChannelDarkThemeCookieHint] = [],
        localStorage: [String: String] = [:]
    ) {
        self.colorScheme = colorScheme
        self.cookies = cookies
        self.localStorage = localStorage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.colorScheme = try container.decodeIfPresent(String.self, forKey: .colorScheme)
        self.cookies = try container.decodeIfPresent([WebChannelDarkThemeCookieHint].self, forKey: .cookies) ?? []
        self.localStorage = try container.decodeIfPresent([String: String].self, forKey: .localStorage) ?? [:]
    }
}

public enum WebChannelMediaKind: String, Codable, Sendable, CaseIterable, Equatable {
    case movieOrTV = "movie_or_tv"
    case video
    case music
    case podcast
    case audiobook
    case book

    public var isAudioOrBook: Bool {
        switch self {
        case .music, .podcast, .audiobook, .book:
            return true
        case .movieOrTV, .video:
            return false
        }
    }
}

public enum WebChannelCoverAspect: String, Codable, Sendable, CaseIterable, Equatable {
    case landscape
    case poster
    case square
}

public enum WebChannelCoverStrategy: String, Codable, Sendable, CaseIterable, Equatable {
    case mediaSession
    case urlTemplate
    case jsonLD
    case ogImage
    case domSelector
    case catalogEnrich
    case snapshot
}

public enum WebChannelCoverRefererPolicy: String, Codable, Sendable, CaseIterable, Equatable {
    case none
    case channelOrigin
}

public enum WebChannelCoverEnrichment: String, Codable, Sendable, CaseIterable, Equatable {
    case imdb
    case book
    case none
}

public struct WebChannelCoverURLTemplate: Codable, Sendable, Equatable {
    public let urlRegex: String
    public let template: String

    public init(urlRegex: String, template: String) {
        self.urlRegex = urlRegex
        self.template = template
    }
}

public struct WebChannelDOMSelectors: Codable, Sendable, Equatable {
    public static let empty = WebChannelDOMSelectors()

    public let title: [String]
    public let subtitle: [String]
    public let coverImage: [String]

    enum CodingKeys: String, CodingKey {
        case title
        case subtitle
        case coverImage
    }

    public init(title: [String] = [], subtitle: [String] = [], coverImage: [String] = []) {
        self.title = title
        self.subtitle = subtitle
        self.coverImage = coverImage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decodeIfPresent([String].self, forKey: .title) ?? []
        self.subtitle = try container.decodeIfPresent([String].self, forKey: .subtitle) ?? []
        self.coverImage = try container.decodeIfPresent([String].self, forKey: .coverImage) ?? []
    }
}

public struct WebChannelRecentlyEnjoyedConfig: Codable, Sendable, Equatable {
    public static let maxStrategies = 8
    public static let maxURLTemplates = 4
    public static let maxSelectorsPerList = 8
    public static let maxSelectorLength = 160

    public let mediaKind: WebChannelMediaKind
    public let coverAspect: WebChannelCoverAspect
    public let drmProtected: Bool
    public let coverStrategies: [WebChannelCoverStrategy]
    public let coverURLTemplates: [WebChannelCoverURLTemplate]
    public let domSelectors: WebChannelDOMSelectors
    public let carryCoverAcrossRoutes: Bool
    public let refererPolicy: WebChannelCoverRefererPolicy
    public let enrichment: WebChannelCoverEnrichment

    enum CodingKeys: String, CodingKey {
        case mediaKind
        case coverAspect
        case drmProtected
        case coverStrategies
        case coverURLTemplates
        case domSelectors
        case carryCoverAcrossRoutes
        case refererPolicy
        case enrichment
    }

    public init(
        mediaKind: WebChannelMediaKind,
        coverAspect: WebChannelCoverAspect,
        drmProtected: Bool,
        coverStrategies: [WebChannelCoverStrategy],
        coverURLTemplates: [WebChannelCoverURLTemplate] = [],
        domSelectors: WebChannelDOMSelectors = .empty,
        carryCoverAcrossRoutes: Bool = false,
        refererPolicy: WebChannelCoverRefererPolicy = .none,
        enrichment: WebChannelCoverEnrichment = .none
    ) {
        self.mediaKind = mediaKind
        self.coverAspect = coverAspect
        self.drmProtected = drmProtected
        self.coverStrategies = coverStrategies
        self.coverURLTemplates = coverURLTemplates
        self.domSelectors = domSelectors
        self.carryCoverAcrossRoutes = carryCoverAcrossRoutes
        self.refererPolicy = refererPolicy
        self.enrichment = enrichment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.mediaKind = try container.decode(WebChannelMediaKind.self, forKey: .mediaKind)
        self.coverAspect = try container.decode(WebChannelCoverAspect.self, forKey: .coverAspect)
        self.drmProtected = try container.decode(Bool.self, forKey: .drmProtected)
        self.coverStrategies = try container.decode([WebChannelCoverStrategy].self, forKey: .coverStrategies)
        self.coverURLTemplates = try container.decodeIfPresent([WebChannelCoverURLTemplate].self, forKey: .coverURLTemplates) ?? []
        self.domSelectors = try container.decodeIfPresent(WebChannelDOMSelectors.self, forKey: .domSelectors) ?? .empty
        self.carryCoverAcrossRoutes = try container.decodeIfPresent(Bool.self, forKey: .carryCoverAcrossRoutes) ?? false
        self.refererPolicy = try container.decodeIfPresent(WebChannelCoverRefererPolicy.self, forKey: .refererPolicy) ?? .none
        self.enrichment = try container.decodeIfPresent(WebChannelCoverEnrichment.self, forKey: .enrichment) ?? .none
    }

    public var allowsGenericImageFallback: Bool {
        !mediaKind.isAudioOrBook && (coverStrategies.contains(.ogImage) || coverStrategies.contains(.domSelector))
    }

    public static func defaultConfig(for category: WebChannelCategory) -> WebChannelRecentlyEnjoyedConfig {
        switch category {
        case .music:
            return WebChannelRecentlyEnjoyedConfig(
                mediaKind: .music,
                coverAspect: .square,
                drmProtected: false,
                coverStrategies: [.mediaSession, .ogImage],
                enrichment: .none
            )
        case .reading:
            return WebChannelRecentlyEnjoyedConfig(
                mediaKind: .book,
                coverAspect: .poster,
                drmProtected: false,
                coverStrategies: [.ogImage],
                carryCoverAcrossRoutes: true,
                enrichment: .book
            )
        case .international, .cn, .custom:
            return WebChannelRecentlyEnjoyedConfig(
                mediaKind: .video,
                coverAspect: .landscape,
                drmProtected: false,
                coverStrategies: [.mediaSession, .ogImage, .snapshot],
                enrichment: .none
            )
        }
    }
}

public struct WebChannelRegionPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let homeURL: String
    public let allowedHosts: [String]

    public init(id: String, label: String, homeURL: String, allowedHosts: [String]) {
        self.id = id
        self.label = label
        self.homeURL = homeURL
        self.allowedHosts = allowedHosts
    }
}

public enum WebChannelCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case international
    case cn
    case music
    case reading
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .international: return "International"
        case .cn: return "CN"
        case .music: return "Listening"
        case .reading: return "Reading"
        case .custom: return "Custom"
        }
    }

    public static func infer(id: String, homeURL: String, explicit: String? = nil) -> WebChannelCategory {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let parsed = WebChannelCategory(rawValue: explicit) {
            return parsed
        }
        let lowerID = id.lowercased()
        let host = URL(string: homeURL)?.host?.lowercased() ?? ""

        // Check audio/music/podcast keys before cnKeys and intlKeys so y.qq.com and music.youtube.com map to .music.
        let musicKeys = [
            "spotify", "music", "applemusic", "applepodcasts", "audible",
            "netease", "163.com", "qqmusic", "y.qq.com",
            "youtubemusic", "music.youtube.com", "ximalaya",
            "podcast", "tidal", "soundcloud"
        ]
        if musicKeys.contains(where: { lowerID.contains($0) || host.contains($0) }) {
            return .music
        }

        // Check reading keys before cnKeys and intlKeys so weread.qq.com and read.amazon.* map to .reading.
        let readingKeys = [
            "weread", "weread.qq.com", "kindle", "read.amazon.",
            "readmoo", "bookwalker", "hyread", "kobo"
        ]
        if readingKeys.contains(where: { lowerID.contains($0) || host.contains($0) }) {
            return .reading
        }

        let cnKeys = ["bilibili", "douyin", "iqiyi", "mgtv", "migu", "mini4k", "tencent", "qq.com", "xigua", "youku", "ixigua"]
        if cnKeys.contains(where: { lowerID.contains($0) || host.contains($0) }) {
            return .cn
        }

        let intlKeys = [
            "netflix", "primevideo", "amazon", "appletv", "tv.apple.com", "disneyplus",
            "hulu", "max", "hbomax", "paramountplus", "crunchyroll", "youtube", "twitch"
        ]
        if intlKeys.contains(where: { lowerID.contains($0) || host.contains($0) }) {
            return .international
        }

        return .custom
    }
}

public struct WebChannelDescriptor: Codable, Sendable, Equatable, Identifiable {
    public static let defaultSystemImage = "play.tv"
    public static let defaultSafariApplicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
    public static let defaultSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    public let id: String
    public let name: String
    public let systemImage: String
    public let homeURL: String
    public let allowedHosts: [String]
    public let authHosts: [String]
    public let regionPresets: [WebChannelRegionPreset]
    public let defaultRegionID: String?
    public let userAgent: String?
    public let isolatedDataStoreID: UUID
    public let userScriptPath: String?
    public let customCSSPath: String?
    public let historyPatterns: [String]
    public let category: String?
    public let recentlyEnjoyed: WebChannelRecentlyEnjoyedConfig?
    public let darkTheme: WebChannelDarkThemeConfig?

    public var resolvedCategory: WebChannelCategory {
        WebChannelCategory.infer(id: id, homeURL: homeURL, explicit: category)
    }

    public var resolvedRecentlyEnjoyed: WebChannelRecentlyEnjoyedConfig {
        if let recentlyEnjoyed {
            return recentlyEnjoyed
        }
        if let url = URL(string: homeURL), WebChannelCoverResolver.isKnownDRMHost(url) {
            return WebChannelRecentlyEnjoyedConfig(
                mediaKind: .movieOrTV,
                coverAspect: .poster,
                drmProtected: true,
                coverStrategies: [.jsonLD, .ogImage, .catalogEnrich],
                enrichment: .imdb
            )
        }
        return WebChannelRecentlyEnjoyedConfig.defaultConfig(for: resolvedCategory)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case systemImage
        case homeURL
        case allowedHosts
        case authHosts
        case regionPresets
        case defaultRegionID
        case userAgent
        case isolatedDataStoreID
        case userScriptPath
        case customCSSPath
        case historyPatterns
        case category
        case recentlyEnjoyed
        case darkTheme
    }

    public init(
        id: String,
        name: String,
        systemImage: String = WebChannelDescriptor.defaultSystemImage,
        homeURL: String,
        allowedHosts: [String],
        authHosts: [String] = [],
        regionPresets: [WebChannelRegionPreset] = [],
        defaultRegionID: String? = nil,
        userAgent: String? = nil,
        isolatedDataStoreID: UUID? = nil,
        userScriptPath: String? = nil,
        customCSSPath: String? = nil,
        historyPatterns: [String] = [],
        category: String? = nil,
        recentlyEnjoyed: WebChannelRecentlyEnjoyedConfig? = nil,
        darkTheme: WebChannelDarkThemeConfig? = nil
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedImage = systemImage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.systemImage = trimmedImage.isEmpty ? Self.defaultSystemImage : trimmedImage
        self.homeURL = homeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.allowedHosts = allowedHosts
        self.authHosts = authHosts
        self.regionPresets = regionPresets
        self.defaultRegionID = defaultRegionID
        let trimmedUA = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userAgent = (trimmedUA?.isEmpty == true) ? nil : trimmedUA
        self.isolatedDataStoreID = isolatedDataStoreID ?? Self.deterministicStoreUUID(for: trimmedID)
        let trimmedScript = userScriptPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userScriptPath = (trimmedScript?.isEmpty == true) ? nil : trimmedScript
        let trimmedCSS = customCSSPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customCSSPath = (trimmedCSS?.isEmpty == true) ? nil : trimmedCSS
        self.historyPatterns = historyPatterns
        let trimmedCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = (trimmedCategory?.isEmpty == true) ? nil : trimmedCategory
        self.recentlyEnjoyed = recentlyEnjoyed
        self.darkTheme = darkTheme
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        let decodedImage = try container.decodeIfPresent(String.self, forKey: .systemImage) ?? Self.defaultSystemImage
        let decodedHomeURL = try container.decode(String.self, forKey: .homeURL)
        let decodedAllowedHosts = try container.decode([String].self, forKey: .allowedHosts)
        let decodedAuthHosts = try container.decodeIfPresent([String].self, forKey: .authHosts) ?? []
        let decodedPresets = try container.decodeIfPresent([WebChannelRegionPreset].self, forKey: .regionPresets) ?? []
        let decodedDefaultRegion = try container.decodeIfPresent(String.self, forKey: .defaultRegionID)
        let decodedUA = try container.decodeIfPresent(String.self, forKey: .userAgent)
        let decodedStoreID = try container.decodeIfPresent(UUID.self, forKey: .isolatedDataStoreID)
        let decodedScript = try container.decodeIfPresent(String.self, forKey: .userScriptPath)
        let decodedCSS = try container.decodeIfPresent(String.self, forKey: .customCSSPath)
        let decodedHistoryPatterns = try container.decodeIfPresent([String].self, forKey: .historyPatterns) ?? []
        let decodedCategory = try container.decodeIfPresent(String.self, forKey: .category)
        let decodedRecentlyEnjoyed = try container.decodeIfPresent(WebChannelRecentlyEnjoyedConfig.self, forKey: .recentlyEnjoyed)
        let decodedDarkTheme = try container.decodeIfPresent(WebChannelDarkThemeConfig.self, forKey: .darkTheme)

        self.init(
            id: decodedID,
            name: decodedName,
            systemImage: decodedImage,
            homeURL: decodedHomeURL,
            allowedHosts: decodedAllowedHosts,
            authHosts: decodedAuthHosts,
            regionPresets: decodedPresets,
            defaultRegionID: decodedDefaultRegion,
            userAgent: decodedUA,
            isolatedDataStoreID: decodedStoreID,
            userScriptPath: decodedScript,
            customCSSPath: decodedCSS,
            historyPatterns: decodedHistoryPatterns,
            category: decodedCategory,
            recentlyEnjoyed: decodedRecentlyEnjoyed,
            darkTheme: decodedDarkTheme
        )
    }

    /// Returns a copy with missing metadata filled from the owning plugin manifest.
    public func resolved(fallbackID: String, fallbackName: String, fallbackSystemImage: String? = nil) -> WebChannelDescriptor {
        let finalID = id.isEmpty ? fallbackID : id
        let finalName = name.isEmpty ? fallbackName : name
        let finalImage: String
        if systemImage == Self.defaultSystemImage, let fallbackSystemImage, !fallbackSystemImage.isEmpty {
            finalImage = fallbackSystemImage
        } else {
            finalImage = systemImage
        }
        return WebChannelDescriptor(
            id: finalID,
            name: finalName,
            systemImage: finalImage,
            homeURL: homeURL,
            allowedHosts: allowedHosts,
            authHosts: authHosts,
            regionPresets: regionPresets,
            defaultRegionID: defaultRegionID,
            userAgent: userAgent,
            isolatedDataStoreID: isolatedDataStoreID == Self.deterministicStoreUUID(for: id)
                ? Self.deterministicStoreUUID(for: finalID)
                : isolatedDataStoreID,
            userScriptPath: userScriptPath,
            customCSSPath: customCSSPath,
            historyPatterns: historyPatterns,
            category: category,
            recentlyEnjoyed: recentlyEnjoyed,
            darkTheme: darkTheme
        )
    }

    /// Deterministic shared persistent profile UUID used by default (non-secret, non-isolated) channels.
    public static let sharedDefaultDataStoreID: UUID = deterministicStoreUUID(for: "scena.profile:default")

    /// Deterministic shared persistent profile UUID isolated strictly for secret channels.
    public static let sharedSecretDataStoreID: UUID = deterministicStoreUUID(for: "scena.profile:secret")

    /// Resolves the active `WKWebsiteDataStore` UUID under the Unified Shared Profile contract:
    /// isolated override -> per-channel UUID; secret -> shared secret UUID; default -> shared SSO UUID.
    public func effectiveDataStoreID(isSecret: Bool, useIsolatedProfile: Bool) -> UUID {
        if useIsolatedProfile {
            return isolatedDataStoreID
        }
        if isSecret {
            return Self.sharedSecretDataStoreID
        }
        return Self.sharedDefaultDataStoreID
    }

    /// Deterministic RFC 4122 v5-formatted UUID derived via SHA-256 from the channel ID.
    /// Used for the per-channel isolated profile option and unique store-ID validation.
    public static func deterministicStoreUUID(for channelID: String) -> UUID {
        if let bridge = ScenaCoreBridge.shared,
           let res = try? bridge.dispatch(
               op: "webchannel.deterministic_uuid",
               payload: ["channelID": channelID]
           ),
           let uuidStr = res["uuid"] as? String,
           let parsed = UUID(uuidString: uuidStr) {
            return parsed
        }
        let normalized = "scena.webchannel:\(channelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        var digest = PureSHA256.hash(Array(normalized.utf8))
        // RFC 4122 version 5 (0x5) and variant 1 (0b10xx) bit masks.
        digest[6] = (digest[6] & 0x0F) | 0x50
        digest[8] = (digest[8] & 0x3F) | 0x80
        let uuidBytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        return UUID(uuid: uuidBytes)
    }

    private static let multiTenantCDNHosts: [String] = [
        "cloudfront.net",
        "akamaized.net",
        "myqcloud.com"
    ]

    private static let excludedPrimaryLinkHosts: Set<String> = [
        "cloudfront.net",
        "akamaized.net",
        "myqcloud.com",
        "amazon.com",
        "amazon.co.uk",
        "amazon.co.jp",
        "amazon.de",
        "amazon.ca",
        "amazon.com.au",
        "media-amazon.com",
        "ssl-images-amazon.com",
        "google.com",
        "apple.com",
        "qq.com",
        "163.com",
        "microsoft.com",
        "akamaihd.net",
        "fastly.net",
        "googlevideo.com",
        "ytimg.com",
        "ggpht.com",
        "googleusercontent.com",
        "ttvnw.net",
        "jtvnw.net",
        "twitchcdn.net",
        "scdn.co",
        "spotifycdn.com",
        "mzstatic.com",
        "youtube-nocookie.com"
    ]

    /// Hosts eligible for cross-plugin sibling link routing (`homeURL`, `regionPresets[].homeURL`, and safe apexes).
    /// Excludes shared CDN/commerce parents (including `amazon.*`) and `commonAuthHosts` so `clearSession`
    /// never wipes sibling SSO data and unrelated links are never hijacked.
    /// Prime Video's regional `amazon.*` video routes are handled path-scoped in `longestMatchingPrimaryLinkHost`.
    public var primaryLinkHosts: [String] {
        var result: [String] = []
        let candidateURLs = [homeURL] + regionPresets.map(\.homeURL)
        for raw in candidateURLs {
            guard let url = WebChannelNavigationPolicy.validatedHTTPSURL(raw),
                  var host = url.host?.lowercased() else {
                continue
            }
            while host.hasSuffix(".") { host.removeLast() }
            guard !host.isEmpty else { continue }
            if WebChannelNavigationPolicy.commonAuthHosts.contains(where: {
                WebChannelNavigationPolicy.hostMatches(host: host, pattern: $0)
            }) {
                continue
            }
            if Self.multiTenantCDNHosts.contains(where: {
                WebChannelNavigationPolicy.hostMatches(host: host, pattern: $0)
            }) {
                continue
            }
            let strippedWWW = (host.hasPrefix("www.") && host.count > 4) ? String(host.dropFirst(4)) : host
            if Self.excludedPrimaryLinkHosts.contains(host) || Self.excludedPrimaryLinkHosts.contains(strippedWWW) {
                continue
            }
            if !result.contains(host) {
                result.append(host)
            }
            if strippedWWW != host && !result.contains(strippedWWW) {
                result.append(strippedWWW)
            }
        }
        return result
    }

    public func longestMatchingPrimaryLinkHost(for url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              var host = url.host?.lowercased() else {
            return nil
        }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }
        if WebChannelNavigationPolicy.commonAuthHosts.contains(where: {
            WebChannelNavigationPolicy.hostMatches(host: host, pattern: $0)
        }) {
            return nil
        }
        if WebChannelNavigationPolicy.isAuthPopupRequest(url: url, descriptor: self)
            || WebChannelNavigationPolicy.isAuthPathOrSubdomain(url) {
            return nil
        }
        if let matched = primaryLinkHosts
            .filter({ WebChannelNavigationPolicy.hostMatches(host: host, pattern: $0) })
            .max(by: { $0.count < $1.count }) {
            return matched
        }
        // Route Prime Video regional amazon.* video links without placing shared amazon.* apexes in primaryLinkHosts.
        if WebChannelNavigationPolicy.isScopedPrimeVideoAmazonURL(url, descriptor: self) {
            return host
        }
        return nil
    }

    public func activeRegion(selectedID: String?) -> WebChannelRegionPreset? {
        guard !regionPresets.isEmpty else { return nil }
        if let selectedID, let match = regionPresets.first(where: { $0.id == selectedID }) {
            return match
        }
        if let defaultRegionID, let match = regionPresets.first(where: { $0.id == defaultRegionID }) {
            return match
        }
        return regionPresets.first
    }

    public func effectiveHomeURL(selectedRegionID: String?) -> URL? {
        let raw = activeRegion(selectedID: selectedRegionID)?.homeURL ?? homeURL
        return WebChannelNavigationPolicy.validatedHTTPSURL(raw)
    }

    public func effectiveAllowedHosts(selectedRegionID: String?) -> [String] {
        var combined = allowedHosts
        if let region = activeRegion(selectedID: selectedRegionID) {
            combined.append(contentsOf: region.allowedHosts)
        }
        return combined
    }

    public func explicitUserAgentOverride(override: String?) -> String? {
        if let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        if let configured = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            return configured
        }
        return nil
    }

    public func effectiveUserAgent(override: String?) -> String {
        explicitUserAgentOverride(override: override) ?? Self.defaultSafariUserAgent
    }

    public func validated() throws -> WebChannelDescriptor {
        guard isolatedDataStoreID != Self.sharedDefaultDataStoreID,
              isolatedDataStoreID != Self.sharedSecretDataStoreID else {
            throw WebChannelValidationError.reservedDataStoreID(isolatedDataStoreID)
        }
        if let bridge = ScenaCoreBridge.shared,
           let encoded = try? JSONEncoder().encode(self),
           let payload = try? JSONSerialization.jsonObject(with: encoded, options: []) as? [String: Any] {
            let res: [String: Any]
            do {
                res = try bridge.dispatch(op: "webchannel.validate_manifest", payload: payload)
            } catch let err as ScenaCoreError {
                switch err.code {
                case "emptyChannelID":
                    throw WebChannelValidationError.emptyChannelID
                case "emptyChannelName":
                    throw WebChannelValidationError.emptyChannelName
                case "invalidHomeURL":
                    throw WebChannelValidationError.invalidHomeURL(homeURL)
                case "emptyAllowedHosts":
                    throw WebChannelValidationError.emptyAllowedHosts
                case "invalidHostPattern":
                    throw WebChannelValidationError.invalidHostPattern(err.message)
                case "invalidRegionPreset":
                    throw WebChannelValidationError.invalidRegionPreset(err.message)
                case "invalidAssetPath":
                    throw WebChannelValidationError.invalidAssetPath(err.message)
                case "assetOutsidePluginDirectory":
                    throw WebChannelValidationError.assetOutsidePluginDirectory(err.message)
                case "invalidHistoryPattern":
                    throw WebChannelValidationError.invalidHistoryPattern(err.message)
                case "invalidRecentlyEnjoyed":
                    throw WebChannelValidationError.invalidRecentlyEnjoyed(err.message)
                case "invalidDarkTheme":
                    throw WebChannelValidationError.invalidDarkTheme(err.message)
                case "reservedDataStoreID":
                    throw WebChannelValidationError.reservedDataStoreID(isolatedDataStoreID)
                default:
                    throw err
                }
            }
            if let descDict = res["descriptor"] as? [String: Any],
               let descData = try? JSONSerialization.data(withJSONObject: descDict, options: []),
               let decoded = try? JSONDecoder().decode(WebChannelDescriptor.self, from: descData) {
                return decoded
            }
        }
        return try validatedFallback()
    }

    private func validatedFallback() throws -> WebChannelDescriptor {
        guard !id.isEmpty else {
            throw WebChannelValidationError.emptyChannelID
        }
        guard isolatedDataStoreID != Self.sharedDefaultDataStoreID,
              isolatedDataStoreID != Self.sharedSecretDataStoreID else {
            throw WebChannelValidationError.reservedDataStoreID(isolatedDataStoreID)
        }
        guard !name.isEmpty else {
            throw WebChannelValidationError.emptyChannelName
        }
        guard WebChannelNavigationPolicy.validatedHTTPSURL(homeURL) != nil else {
            throw WebChannelValidationError.invalidHomeURL(homeURL)
        }
        let cleanedAllowed = try validateHostPatterns(allowedHosts, requireNonEmpty: true)
        let cleanedAuth = try validateHostPatterns(authHosts, requireNonEmpty: false)

        var seenRegionIDs = Set<String>()
        var cleanedPresets: [WebChannelRegionPreset] = []
        for preset in regionPresets {
            let pid = preset.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let plabel = preset.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pid.isEmpty, !plabel.isEmpty else {
                throw WebChannelValidationError.invalidRegionPreset("Preset id and label must be non-empty.")
            }
            guard seenRegionIDs.insert(pid).inserted else {
                throw WebChannelValidationError.invalidRegionPreset("Duplicate preset id '\(pid)'.")
            }
            guard WebChannelNavigationPolicy.validatedHTTPSURL(preset.homeURL) != nil else {
                throw WebChannelValidationError.invalidRegionPreset("Preset '\(pid)' homeURL must be https://.")
            }
            let presetHosts = try validateHostPatterns(preset.allowedHosts, requireNonEmpty: true)
            cleanedPresets.append(
                WebChannelRegionPreset(id: pid, label: plabel, homeURL: preset.homeURL.trimmingCharacters(in: .whitespacesAndNewlines), allowedHosts: presetHosts)
            )
        }

        if let userScriptPath {
            try Self.validateRelativeAssetPathSyntax(userScriptPath)
        }
        if let customCSSPath {
            try Self.validateRelativeAssetPathSyntax(customCSSPath)
        }
        let cleanedHistoryPatterns = try Self.validateHistoryPatterns(historyPatterns)
        let cleanedRecentlyEnjoyed = try recentlyEnjoyed.map { try Self.validateRecentlyEnjoyed($0) }
        let cleanedDarkTheme = try darkTheme.map { try Self.validateDarkTheme($0) }

        let resolvedDefaultRegion: String?
        if let defaultRegionID, cleanedPresets.contains(where: { $0.id == defaultRegionID }) {
            resolvedDefaultRegion = defaultRegionID
        } else {
            resolvedDefaultRegion = cleanedPresets.first?.id
        }

        return WebChannelDescriptor(
            id: id,
            name: name,
            systemImage: systemImage,
            homeURL: homeURL,
            allowedHosts: cleanedAllowed,
            authHosts: cleanedAuth,
            regionPresets: cleanedPresets,
            defaultRegionID: resolvedDefaultRegion,
            userAgent: userAgent,
            isolatedDataStoreID: isolatedDataStoreID,
            userScriptPath: userScriptPath,
            customCSSPath: customCSSPath,
            historyPatterns: cleanedHistoryPatterns,
            category: category,
            recentlyEnjoyed: cleanedRecentlyEnjoyed,
            darkTheme: cleanedDarkTheme
        )
    }

    public static func validateDarkTheme(_ config: WebChannelDarkThemeConfig) throws -> WebChannelDarkThemeConfig {
        var normalizedScheme: String?
        if let rawScheme = config.colorScheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawScheme.isEmpty {
            guard rawScheme == "dark" || rawScheme == "auto" else {
                throw WebChannelValidationError.invalidDarkTheme("colorScheme must be 'dark' or 'auto'.")
            }
            normalizedScheme = rawScheme
        }
        guard config.cookies.count <= WebChannelDarkThemeConfig.maxCookies else {
            throw WebChannelValidationError.invalidDarkTheme("At most \(WebChannelDarkThemeConfig.maxCookies) cookie hints are allowed.")
        }
        let cookieNameRegex = try NSRegularExpression(pattern: "^[A-Za-z0-9_.-]{1,64}$")
        let cookieValueRegex = try NSRegularExpression(pattern: "^[A-Za-z0-9_=&:.-]{1,128}$")
        var cleanedCookies: [WebChannelDarkThemeCookieHint] = []
        for cookie in config.cookies {
            let name = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameRange = NSRange(name.startIndex..<name.endIndex, in: name)
            let valueRange = NSRange(value.startIndex..<value.endIndex, in: value)
            guard cookieNameRegex.firstMatch(in: name, range: nameRange) != nil else {
                throw WebChannelValidationError.invalidDarkTheme("Invalid cookie name '\(name)'.")
            }
            guard cookieValueRegex.firstMatch(in: value, range: valueRange) != nil else {
                throw WebChannelValidationError.invalidDarkTheme("Invalid cookie value for '\(name)'.")
            }
            let cleanedSep: String?
            if let sep = cookie.mergeSeparator, !sep.isEmpty {
                guard sep.count <= 2,
                      !sep.contains(";"),
                      !sep.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                    throw WebChannelValidationError.invalidDarkTheme("Invalid cookie mergeSeparator for '\(name)'.")
                }
                cleanedSep = sep
            } else {
                cleanedSep = nil
            }
            var cleanedSkips: [String] = []
            for token in cookie.skipIfContains {
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= 64,
                      !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                    throw WebChannelValidationError.invalidDarkTheme("Invalid cookie skipIfContains entry for '\(name)'.")
                }
                cleanedSkips.append(trimmed)
            }
            cleanedCookies.append(
                WebChannelDarkThemeCookieHint(
                    name: name,
                    value: value,
                    mergeSeparator: cleanedSep,
                    skipIfContains: cleanedSkips
                )
            )
        }

        guard config.localStorage.count <= WebChannelDarkThemeConfig.maxLocalStorageEntries else {
            throw WebChannelValidationError.invalidDarkTheme("At most \(WebChannelDarkThemeConfig.maxLocalStorageEntries) localStorage entries are allowed.")
        }
        var cleanedStorage: [String: String] = [:]
        for (rawKey, rawVal) in config.localStorage {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.count <= WebChannelDarkThemeConfig.maxValueLength,
                  val.count <= WebChannelDarkThemeConfig.maxValueLength,
                  !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }),
                  !val.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                throw WebChannelValidationError.invalidDarkTheme("Invalid localStorage entry '\(rawKey)'.")
            }
            cleanedStorage[key] = val
        }

        return WebChannelDarkThemeConfig(
            colorScheme: normalizedScheme,
            cookies: cleanedCookies,
            localStorage: cleanedStorage
        )
    }

    public static func validateRecentlyEnjoyed(_ config: WebChannelRecentlyEnjoyedConfig) throws -> WebChannelRecentlyEnjoyedConfig {
        guard !config.coverStrategies.isEmpty else {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("coverStrategies must not be empty.")
        }
        guard config.coverStrategies.count <= WebChannelRecentlyEnjoyedConfig.maxStrategies else {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("At most \(WebChannelRecentlyEnjoyedConfig.maxStrategies) coverStrategies are allowed.")
        }
        var seenStrategies = Set<WebChannelCoverStrategy>()
        for strategy in config.coverStrategies {
            guard seenStrategies.insert(strategy).inserted else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("Duplicate cover strategy '\(strategy.rawValue)'.")
            }
        }
        if config.drmProtected && config.coverStrategies.contains(.snapshot) {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("DRM-protected channels cannot include the 'snapshot' cover strategy.")
        }

        guard config.coverURLTemplates.count <= WebChannelRecentlyEnjoyedConfig.maxURLTemplates else {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("At most \(WebChannelRecentlyEnjoyedConfig.maxURLTemplates) coverURLTemplates are allowed.")
        }
        var cleanedTemplates: [WebChannelCoverURLTemplate] = []
        for entry in config.coverURLTemplates {
            let regexRaw = entry.urlRegex.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !regexRaw.isEmpty else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.urlRegex must be non-empty.")
            }
            guard regexRaw.count <= maxHistoryRegexLength else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.urlRegex exceeds \(maxHistoryRegexLength) characters.")
            }
            guard !hasCatastrophicQuantifier(regexRaw) else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.urlRegex '\(regexRaw)' contains unsafe nested quantifiers.")
            }
            do {
                _ = try NSRegularExpression(pattern: regexRaw, options: [])
            } catch {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("Invalid coverURLTemplates.urlRegex '\(regexRaw)': \(error.localizedDescription)")
            }

            let templateRaw = entry.template.trimmingCharacters(in: .whitespacesAndNewlines)
            guard templateRaw.hasPrefix("https://") else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template '\(templateRaw)' must start with https://.")
            }
            guard !templateRaw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template cannot contain control characters or newlines.")
            }
            try validateTemplatePlaceholders(templateRaw)
            let afterScheme = templateRaw.dropFirst("https://".count)
            let authority = afterScheme.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard !authority.isEmpty, !authority.contains("$") else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template host must be static and non-empty.")
            }
            var dummy = templateRaw
            for index in 1...9 {
                dummy = dummy.replacingOccurrences(of: "$\(index)", with: "TOKEN\(index)")
            }
            guard WebChannelNavigationPolicy.validatedHTTPSURL(dummy) != nil else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template '\(templateRaw)' is not a valid https:// URL.")
            }
            cleanedTemplates.append(WebChannelCoverURLTemplate(urlRegex: regexRaw, template: templateRaw))
        }

        let cleanedSelectors = WebChannelDOMSelectors(
            title: try validateSelectorList(config.domSelectors.title, fieldName: "domSelectors.title"),
            subtitle: try validateSelectorList(config.domSelectors.subtitle, fieldName: "domSelectors.subtitle"),
            coverImage: try validateSelectorList(config.domSelectors.coverImage, fieldName: "domSelectors.coverImage")
        )
        if config.coverStrategies.contains(.domSelector) && cleanedSelectors.coverImage.isEmpty {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("coverStrategies includes 'domSelector' but domSelectors.coverImage is empty.")
        }

        return WebChannelRecentlyEnjoyedConfig(
            mediaKind: config.mediaKind,
            coverAspect: config.coverAspect,
            drmProtected: config.drmProtected,
            coverStrategies: config.coverStrategies,
            coverURLTemplates: cleanedTemplates,
            domSelectors: cleanedSelectors,
            carryCoverAcrossRoutes: config.carryCoverAcrossRoutes,
            refererPolicy: config.refererPolicy,
            enrichment: config.enrichment
        )
    }

    private static func validateTemplatePlaceholders(_ template: String) throws {
        let chars = Array(template)
        var i = 0
        while i < chars.count {
            if chars[i] == "$" {
                guard i + 1 < chars.count else {
                    throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template ends with a bare '$'.")
                }
                let next = chars[i + 1]
                guard next >= "1" && next <= "9" else {
                    throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template only supports $1..$9 placeholders (found '$\(next)').")
                }
                if i + 2 < chars.count && chars[i + 2].isNumber {
                    throw WebChannelValidationError.invalidRecentlyEnjoyed("coverURLTemplates.template only supports $1..$9 placeholders (multi-digit capture rejected).")
                }
                i += 2
                continue
            }
            i += 1
        }
    }

    private static func validateSelectorList(_ selectors: [String], fieldName: String) throws -> [String] {
        guard selectors.count <= WebChannelRecentlyEnjoyedConfig.maxSelectorsPerList else {
            throw WebChannelValidationError.invalidRecentlyEnjoyed("\(fieldName) allows at most \(WebChannelRecentlyEnjoyedConfig.maxSelectorsPerList) selectors.")
        }
        var cleaned: [String] = []
        for raw in selectors {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("\(fieldName) entries must be non-empty.")
            }
            guard trimmed.count <= WebChannelRecentlyEnjoyedConfig.maxSelectorLength else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("\(fieldName) entry exceeds \(WebChannelRecentlyEnjoyedConfig.maxSelectorLength) characters.")
            }
            guard !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                throw WebChannelValidationError.invalidRecentlyEnjoyed("\(fieldName) entries cannot contain control characters or newlines.")
            }
            cleaned.append(trimmed)
        }
        return cleaned
    }

    public static let maxHistoryPatterns = 16
    public static let maxHistoryPatternLength = 256
    public static let maxHistoryRegexLength = 200

    public static func validateHistoryPatterns(_ rawPatterns: [String]) throws -> [String] {
        guard rawPatterns.count <= maxHistoryPatterns else {
            throw WebChannelValidationError.invalidHistoryPattern("At most \(maxHistoryPatterns) patterns are allowed.")
        }
        var cleaned: [String] = []
        for raw in rawPatterns {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw WebChannelValidationError.invalidHistoryPattern("Patterns must be non-empty.")
            }
            guard trimmed.count <= maxHistoryPatternLength else {
                throw WebChannelValidationError.invalidHistoryPattern("Pattern exceeds \(maxHistoryPatternLength) characters.")
            }
            if trimmed.hasPrefix("/") {
                if trimmed.contains("..") || trimmed.contains(where: \.isWhitespace) {
                    throw WebChannelValidationError.invalidHistoryPattern("Path prefix '\(trimmed)' cannot contain '..' or whitespace.")
                }
            } else {
                guard trimmed.count <= maxHistoryRegexLength else {
                    throw WebChannelValidationError.invalidHistoryPattern("Regex pattern exceeds \(maxHistoryRegexLength) characters.")
                }
                guard !hasCatastrophicQuantifier(trimmed) else {
                    throw WebChannelValidationError.invalidHistoryPattern("Regex pattern '\(trimmed)' contains unsafe nested quantifiers.")
                }
                do {
                    _ = try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
                } catch {
                    throw WebChannelValidationError.invalidHistoryPattern("Invalid regex '\(trimmed)': \(error.localizedDescription)")
                }
            }
            if !cleaned.contains(trimmed) {
                cleaned.append(trimmed)
            }
        }
        return cleaned
    }

    /// Rejects obvious catastrophic backtracking patterns such as `(a+)+`, `(.*)*`, `([^/]+)+`, or `(.+){2,}`.
    public static func hasCatastrophicQuantifier(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var i = 0
        var inCharClass = false
        var groupHasQuantifier: [Bool] = []

        func parseQuantifier(startingAt start: Int) -> (isRepeating: Bool, nextIndex: Int) {
            guard start < chars.count else { return (false, start) }
            let ch = chars[start]
            if ch == "+" || ch == "*" {
                return (true, start + 1)
            }
            if ch == "{" {
                var j = start + 1
                var minStr = ""
                var maxStr = ""
                var sawComma = false
                while j < chars.count && chars[j] != "}" {
                    let c = chars[j]
                    if c == "," && !sawComma {
                        sawComma = true
                    } else if c.isNumber {
                        if sawComma { maxStr.append(c) } else { minStr.append(c) }
                    } else {
                        return (false, start)
                    }
                    j += 1
                }
                guard j < chars.count, chars[j] == "}", !minStr.isEmpty else {
                    return (false, start)
                }
                let minVal = Int(minStr) ?? 0
                if sawComma {
                    if maxStr.isEmpty {
                        return (true, j + 1)
                    }
                    let maxVal = Int(maxStr) ?? 0
                    return (maxVal >= 2, j + 1)
                }
                return (minVal >= 2, j + 1)
            }
            return (false, start)
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" {
                i += 2
                continue
            }
            if inCharClass {
                if ch == "]" {
                    inCharClass = false
                }
                i += 1
                continue
            }
            if ch == "[" {
                inCharClass = true
                i += 1
                continue
            }
            if ch == "(" {
                groupHasQuantifier.append(false)
                i += 1
                continue
            }
            if ch == ")" {
                let innerHadQuantifier = groupHasQuantifier.popLast() ?? false
                let q = parseQuantifier(startingAt: i + 1)
                if q.isRepeating {
                    if innerHadQuantifier {
                        return true
                    }
                    if !groupHasQuantifier.isEmpty {
                        groupHasQuantifier[groupHasQuantifier.count - 1] = true
                    }
                    i = q.nextIndex
                    continue
                }
                if innerHadQuantifier, !groupHasQuantifier.isEmpty {
                    groupHasQuantifier[groupHasQuantifier.count - 1] = true
                }
                i += 1
                continue
            }
            let q = parseQuantifier(startingAt: i)
            if q.isRepeating {
                if !groupHasQuantifier.isEmpty {
                    groupHasQuantifier[groupHasQuantifier.count - 1] = true
                }
                i = q.nextIndex
                continue
            }
            i += 1
        }
        return false
    }

    private func validateHostPatterns(_ rawList: [String], requireNonEmpty: Bool) throws -> [String] {
        var result: [String] = []
        for raw in rawList {
            guard let normalized = WebChannelNavigationPolicy.normalizeHostPattern(raw) else {
                throw WebChannelValidationError.invalidHostPattern(raw)
            }
            if !result.contains(normalized) {
                result.append(normalized)
            }
        }
        if requireNonEmpty && result.isEmpty {
            throw WebChannelValidationError.emptyAllowedHosts
        }
        return result
    }

    public static func validateRelativeAssetPathSyntax(_ rawPath: String) throws {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw WebChannelValidationError.invalidAssetPath(rawPath)
        }
        guard !trimmed.hasPrefix("/") else {
            throw WebChannelValidationError.assetOutsidePluginDirectory(rawPath)
        }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") {
            throw WebChannelValidationError.assetOutsidePluginDirectory(rawPath)
        }
    }
}

/// Dependency-free FIPS 180-4 SHA-256 implementation so `WebChannelCore` remains pure Swift across platforms.
enum PureSHA256 {
    // FIPS 180-4 SHA-256 round constants in decimal form (avoids false-positive hex-color lint hits).
    private static let k: [UInt32] = [
        1116352408, 1899447441, 3049323471, 3921009573, 961987163, 1508970993, 2453635748, 2870763221,
        3624381080, 310598401, 607225278, 1426881987, 1925078388, 2162078206, 2614888103, 3248222580,
        3835390401, 4022224774, 264347078, 604807628, 770255983, 1249150122, 1555081692, 1996064986,
        2554220882, 2821834349, 2952996808, 3210313671, 3336571891, 3584528711, 113926993, 338241895,
        666307205, 773529912, 1294757372, 1396182291, 1695183700, 1986661051, 2177026350, 2456956037,
        2730485921, 2820302411, 3259730800, 3345764771, 3516065817, 3600352804, 4094571909, 275423344,
        430227734, 506948616, 659060556, 883997877, 958139571, 1322822218, 1537002063, 1747873779,
        1955562222, 2024104815, 2227730452, 2361852424, 2428436474, 2756734187, 3204031479, 3329325298
    ]

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var bytes = message
        let bitLength = UInt64(bytes.count) &* 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> shift) & 0xFF))
        }

        var h0: UInt32 = 1779033703
        var h1: UInt32 = 3144134277
        var h2: UInt32 = 1013904242
        var h3: UInt32 = 2773480762
        var h4: UInt32 = 1359893119
        var h5: UInt32 = 2600822924
        var h6: UInt32 = 528734635
        var h7: UInt32 = 1541459225

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let offset = chunkStart + i * 4
                w[i] = (UInt32(bytes[offset]) << 24)
                    | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8)
                    | UInt32(bytes[offset + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h
        }

        var output = [UInt8]()
        output.reserveCapacity(32)
        for word in [h0, h1, h2, h3, h4, h5, h6, h7] {
            output.append(UInt8((word >> 24) & 0xFF))
            output.append(UInt8((word >> 16) & 0xFF))
            output.append(UInt8((word >> 8) & 0xFF))
            output.append(UInt8(word & 0xFF))
        }
        return output
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}
