import Foundation

public enum TMDbMediaType: String, Codable, Sendable, Equatable {
    case movie
    case tv
}

public enum TMDbLanguage: String, CaseIterable, Identifiable, Codable, Sendable, Equatable {
    case enUS = "en-US"
    case zhCN = "zh-CN"

    public var id: String { rawValue }

    public static func fromSystemLocale() -> TMDbLanguage {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
        return preferred.hasPrefix("zh") ? .zhCN : .enUS
    }
}

public struct TMDbSearchCandidate: Identifiable, Codable, Sendable, Equatable {
    public let id: Int
    public let mediaType: TMDbMediaType
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let voteAverage: Double?

    public init(
        id: Int,
        mediaType: TMDbMediaType,
        title: String,
        originalTitle: String?,
        year: Int?,
        overview: String?,
        posterPath: String?,
        backdropPath: String?,
        voteAverage: Double?
    ) {
        self.id = id
        self.mediaType = mediaType
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.voteAverage = voteAverage
    }
}

public struct TMDbCastMember: Codable, Sendable, Equatable {
    public let name: String
    public let character: String?

    public init(name: String, character: String?) {
        self.name = name
        self.character = character
    }
}

public struct TMDbMediaDetail: Codable, Sendable, Equatable {
    public let id: Int
    public let mediaType: TMDbMediaType
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let runtimeMinutes: Int?
    public let overview: String?
    public let genres: [String]
    public let cast: [TMDbCastMember]
    public let imdbID: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let voteAverage: Double?
    public let voteCount: Int?
}

public enum TMDbClientStatus: Sendable, Equatable {
    case disabled
    case configured
    case invalidKey
    case rateLimited
    case error(String)
}

public enum TMDbError: Error, LocalizedError, Equatable, Sendable {
    case missingKey
    case invalidKey
    case rateLimited(retryAfterSeconds: Double?)
    case httpStatus(Int)
    case insecureURL
    case invalidImagePath
    case responseTooLarge(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey:
            return "TMDb API key is not configured."
        case .invalidKey:
            return "Invalid TMDb API key."
        case .rateLimited:
            return "TMDb rate limit reached. Please try again later."
        case .httpStatus(let code):
            return "TMDb request failed (HTTP \(code))."
        case .insecureURL:
            return "Blocked non-HTTPS or disallowed TMDb URL."
        case .invalidImagePath:
            return "Invalid TMDb artwork path."
        case .responseTooLarge(let count):
            return "TMDb response exceeded safety limit (\(count) bytes)."
        case .invalidResponse:
            return "Invalid response from TMDb."
        }
    }
}

struct TMDbSearchEnvelope: Decodable {
    let results: [TMDbSearchRow]
}

struct TMDbSearchRow: Decodable {
    let id: Int
    let title: String?
    let name: String?
    let original_title: String?
    let original_name: String?
    let release_date: String?
    let first_air_date: String?
    let overview: String?
    let poster_path: String?
    let backdrop_path: String?
    let vote_average: Double?
}

struct TMDbDetailEnvelope: Decodable {
    struct GenreRow: Decodable { let name: String }
    struct CreditsRow: Decodable { let cast: [CastRow]? }
    struct CastRow: Decodable { let name: String; let character: String? }
    struct ExternalIDsRow: Decodable { let imdb_id: String? }

    let id: Int
    let title: String?
    let name: String?
    let original_title: String?
    let original_name: String?
    let release_date: String?
    let first_air_date: String?
    let runtime: Int?
    let episode_run_time: [Int]?
    let overview: String?
    let genres: [GenreRow]?
    let credits: CreditsRow?
    let external_ids: ExternalIDsRow?
    let poster_path: String?
    let backdrop_path: String?
    let vote_average: Double?
    let vote_count: Int?
}

public struct TMDbWatchProviderEntry: Codable, Sendable, Equatable {
    public let providerID: Int
    public let providerName: String
    public let logoPath: String?

    public init(providerID: Int, providerName: String, logoPath: String? = nil) {
        self.providerID = providerID
        self.providerName = providerName
        self.logoPath = logoPath
    }
}

public struct TMDbWatchProvidersRegion: Codable, Sendable, Equatable {
    public let regionCode: String
    public let link: URL?
    public let flatrate: [TMDbWatchProviderEntry]
    public let free: [TMDbWatchProviderEntry]
    public let ads: [TMDbWatchProviderEntry]
    public let rent: [TMDbWatchProviderEntry]
    public let buy: [TMDbWatchProviderEntry]

    public init(
        regionCode: String,
        link: URL?,
        flatrate: [TMDbWatchProviderEntry] = [],
        free: [TMDbWatchProviderEntry] = [],
        ads: [TMDbWatchProviderEntry] = [],
        rent: [TMDbWatchProviderEntry] = [],
        buy: [TMDbWatchProviderEntry] = []
    ) {
        self.regionCode = regionCode
        self.link = link.flatMap { MediaIdentityNormalizer.validatedHTTPSURL($0.absoluteString) }
        self.flatrate = flatrate
        self.free = free
        self.ads = ads
        self.rent = rent
        self.buy = buy
    }

    public func toAvailabilityResult(title: String?) -> WatchAvailabilityResult {
        var mapped: [WatchAvailabilityProvider] = []
        mapped.append(contentsOf: flatrate.map {
            StreamingProviderMapper.mapRawProvider(name: $0.providerName, offerKind: .subscription, title: title, rawURL: link)
        })
        mapped.append(contentsOf: (free + ads).map {
            StreamingProviderMapper.mapRawProvider(name: $0.providerName, offerKind: .free, title: title, rawURL: link)
        })
        mapped.append(contentsOf: rent.map {
            StreamingProviderMapper.mapRawProvider(name: $0.providerName, offerKind: .rent, title: title, rawURL: link)
        })
        mapped.append(contentsOf: buy.map {
            StreamingProviderMapper.mapRawProvider(name: $0.providerName, offerKind: .buy, title: title, rawURL: link)
        })
        return WatchAvailabilityResult(
            regionCode: regionCode,
            providers: StreamingProviderMapper.deduplicateAndSort(mapped),
            source: "tmdb",
            attribution: "TMDb / JustWatch"
        )
    }
}

struct TMDbWatchProvidersEnvelope: Decodable {
    struct ProviderRow: Decodable {
        let provider_id: Int
        let provider_name: String
        let logo_path: String?
    }
    struct RegionRow: Decodable {
        let link: String?
        let flatrate: [ProviderRow]?
        let free: [ProviderRow]?
        let ads: [ProviderRow]?
        let rent: [ProviderRow]?
        let buy: [ProviderRow]?
    }

    let results: [String: RegionRow]
}
