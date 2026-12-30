import Foundation
import RatingsCore
import ScenaDesignSystem

public enum LibraryMediaKind: String, Codable, Sendable, Equatable {
    case video
    case audio
}

public enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case allMedia
    case movies
    case tvShows
    case audio
    case continueWatching

    // Backward-compatibility aliases for existing callers and tests.
    public static let allVideos: LibraryFilter = .allMedia
    public static let videos: LibraryFilter = .movies

    public var id: String { rawValue }
}

public enum LibrarySortMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case title
    case dateModified
    case duration
    case recentlyWatched

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .title: return ScenaLocalized.librarySortTitle
        case .dateModified: return ScenaLocalized.librarySortModified
        case .duration: return ScenaLocalized.librarySortDuration
        case .recentlyWatched: return ScenaLocalized.librarySortRecentlyWatched
        }
    }
}

public struct LibraryRatingBadge: Codable, Sendable, Equatable {
    public let source: String
    public let value: Double
    public let votes: Int?

    public init(source: String, value: Double, votes: Int? = nil) {
        self.source = source.lowercased()
        self.value = value
        self.votes = votes
    }

    public var displayLabel: String {
        let formatted = String(format: "%.1f", value)
        switch source {
        case "imdb": return "IMDb \(formatted)"
        case "douban": return "豆瓣 \(formatted)"
        case "tmdb", "themoviedb": return "TMDb \(formatted)"
        default: return "\(source.uppercased()) \(formatted)"
        }
    }
}

/// Offline manual metadata override (`Fix Match…` pin).
/// Persisted optionally in `LibraryPersistedState` for 3A and upgradable to `ratings_cache.sqlite` in 3B.
public struct LibraryMatchOverride: Codable, Sendable, Equatable {
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    public var imdbID: String?
    public var tmdbID: Int?
    public var tmdbType: String?
    public var doubanID: String?
    public var doubanScore: Double?
    public var overview: String?
    public var genres: [String]?
    public var cast: [NFOCastMember]?
    public var runtimeMinutes: Int?
    public var posterPath: String?
    public var backdropPath: String?
    public var pinnedAt: Date

    public init(
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        imdbID: String? = nil,
        tmdbID: Int? = nil,
        tmdbType: String? = nil,
        doubanID: String? = nil,
        doubanScore: Double? = nil,
        overview: String? = nil,
        genres: [String]? = nil,
        cast: [NFOCastMember]? = nil,
        runtimeMinutes: Int? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        pinnedAt: Date = Date()
    ) {
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.tmdbType = tmdbType
        self.doubanID = doubanID
        self.doubanScore = doubanScore
        self.overview = overview
        self.genres = genres
        self.cast = cast
        self.runtimeMinutes = runtimeMinutes
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.pinnedAt = pinnedAt
    }
}

public struct LibraryVideoItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let title: String
    public let fileExtension: String
    public let folderURL: URL
    public let duration: Double
    public let lastPosition: Double
    public let fileSizeBytes: Int64
    public let modifiedAt: Date
    public let isCompleted: Bool
    public let lastWatchedAt: Date?
    public let mediaKind: LibraryMediaKind

    // Milestone 3A metadata fields (all optional/defaulted for full backward compatibility).
    public let parsedKind: MediaItemKind
    public let displayTitle: String
    public let originalTitle: String?
    public let showTitle: String?
    public let showKey: String?
    public let year: Int?
    public let season: Int?
    public let episode: Int?
    public let episodeEnd: Int?
    public let episodeTitle: String?
    public let overview: String?
    public let genres: [String]
    public let cast: [NFOCastMember]
    public let sourceTags: [String]
    public let imdbID: String?
    public let tmdbID: Int?
    public let doubanID: String?
    public let ratings: [LibraryRatingBadge]
    public let posterURL: URL?
    public let backdropURL: URL?
    public let runtimeMinutes: Int?
    public let artist: String?
    public let album: String?
    public let hasManualOverride: Bool
    public let tmdbPosterPath: String?
    public let tmdbBackdropPath: String?

    public init(
        id: String,
        url: URL,
        title: String,
        fileExtension: String,
        folderURL: URL,
        duration: Double,
        lastPosition: Double,
        fileSizeBytes: Int64,
        modifiedAt: Date,
        isCompleted: Bool = false,
        lastWatchedAt: Date? = nil,
        mediaKind: LibraryMediaKind? = nil,
        parsedKind: MediaItemKind? = nil,
        displayTitle: String? = nil,
        originalTitle: String? = nil,
        showTitle: String? = nil,
        showKey: String? = nil,
        year: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        episodeEnd: Int? = nil,
        episodeTitle: String? = nil,
        overview: String? = nil,
        genres: [String] = [],
        cast: [NFOCastMember] = [],
        sourceTags: [String] = [],
        imdbID: String? = nil,
        tmdbID: Int? = nil,
        doubanID: String? = nil,
        ratings: [LibraryRatingBadge] = [],
        posterURL: URL? = nil,
        backdropURL: URL? = nil,
        runtimeMinutes: Int? = nil,
        artist: String? = nil,
        album: String? = nil,
        hasManualOverride: Bool = false,
        tmdbPosterPath: String? = nil,
        tmdbBackdropPath: String? = nil
    ) {
        let resolvedMediaKind = mediaKind ?? LibraryStore.mediaKind(forExtension: fileExtension)
        self.id = id
        self.url = url
        self.title = title
        self.fileExtension = fileExtension
        self.folderURL = folderURL
        self.duration = duration
        self.lastPosition = lastPosition
        self.fileSizeBytes = fileSizeBytes
        self.modifiedAt = modifiedAt
        self.isCompleted = isCompleted
        self.lastWatchedAt = lastWatchedAt
        self.mediaKind = resolvedMediaKind
        self.parsedKind = parsedKind ?? (resolvedMediaKind == .audio ? .audio : .movie)
        self.displayTitle = displayTitle ?? title
        self.originalTitle = originalTitle
        self.showTitle = showTitle
        self.showKey = showKey
        self.year = year
        self.season = season
        self.episode = episode
        self.episodeEnd = episodeEnd
        self.episodeTitle = episodeTitle
        self.overview = overview
        self.genres = genres
        self.cast = cast
        self.sourceTags = sourceTags
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.doubanID = doubanID
        self.ratings = ratings
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.runtimeMinutes = runtimeMinutes
        self.artist = artist
        self.album = album
        self.hasManualOverride = hasManualOverride
        self.tmdbPosterPath = tmdbPosterPath
        self.tmdbBackdropPath = tmdbBackdropPath
    }

    public func updatingPlayback(
        duration: Double,
        lastPosition: Double,
        isCompleted: Bool,
        lastWatchedAt: Date?
    ) -> LibraryVideoItem {
        LibraryVideoItem(
            id: id,
            url: url,
            title: title,
            fileExtension: fileExtension,
            folderURL: folderURL,
            duration: duration,
            lastPosition: lastPosition,
            fileSizeBytes: fileSizeBytes,
            modifiedAt: modifiedAt,
            isCompleted: isCompleted,
            lastWatchedAt: lastWatchedAt,
            mediaKind: mediaKind,
            parsedKind: parsedKind,
            displayTitle: displayTitle,
            originalTitle: originalTitle,
            showTitle: showTitle,
            showKey: showKey,
            year: year,
            season: season,
            episode: episode,
            episodeEnd: episodeEnd,
            episodeTitle: episodeTitle,
            overview: overview,
            genres: genres,
            cast: cast,
            sourceTags: sourceTags,
            imdbID: imdbID,
            tmdbID: tmdbID,
            doubanID: doubanID,
            ratings: ratings,
            posterURL: posterURL,
            backdropURL: backdropURL,
            runtimeMinutes: runtimeMinutes,
            artist: artist,
            album: album,
            hasManualOverride: hasManualOverride,
            tmdbPosterPath: tmdbPosterPath,
            tmdbBackdropPath: tmdbBackdropPath
        )
    }

    public func applyingOverride(_ override: LibraryMatchOverride) -> LibraryVideoItem {
        var mergedRatings = ratings
        if let doubanScore = override.doubanScore, (0...10).contains(doubanScore) {
            mergedRatings.removeAll { $0.source == "douban" }
            mergedRatings.insert(LibraryRatingBadge(source: "douban", value: doubanScore), at: 0)
        }
        let nextShowTitle = parsedKind == .episode ? override.title : showTitle
        return LibraryVideoItem(
            id: id,
            url: url,
            title: title,
            fileExtension: fileExtension,
            folderURL: folderURL,
            duration: duration,
            lastPosition: lastPosition,
            fileSizeBytes: fileSizeBytes,
            modifiedAt: modifiedAt,
            isCompleted: isCompleted,
            lastWatchedAt: lastWatchedAt,
            mediaKind: mediaKind,
            parsedKind: parsedKind,
            displayTitle: parsedKind == .episode ? (episodeTitle ?? displayTitle) : override.title,
            originalTitle: override.originalTitle ?? originalTitle,
            showTitle: nextShowTitle,
            showKey: showKey,
            year: override.year ?? year,
            season: season,
            episode: episode,
            episodeEnd: episodeEnd,
            episodeTitle: episodeTitle,
            overview: override.overview ?? overview,
            genres: (override.genres?.isEmpty == false ? override.genres! : genres),
            cast: (override.cast?.isEmpty == false ? override.cast! : cast),
            sourceTags: sourceTags,
            imdbID: override.imdbID ?? imdbID,
            tmdbID: override.tmdbID ?? tmdbID,
            doubanID: override.doubanID ?? doubanID,
            ratings: mergedRatings,
            posterURL: posterURL,
            backdropURL: backdropURL,
            runtimeMinutes: override.runtimeMinutes ?? runtimeMinutes,
            artist: artist,
            album: album,
            hasManualOverride: true,
            tmdbPosterPath: override.posterPath ?? tmdbPosterPath,
            tmdbBackdropPath: override.backdropPath ?? tmdbBackdropPath
        )
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return max(0, min(1, lastPosition / duration))
    }

    public var isInProgress: Bool {
        !isCompleted && lastPosition > 2 && progress < 0.96
    }

    public var episodeCode: String? {
        guard parsedKind == .episode, let episode else { return nil }
        let s = season ?? 1
        let start = String(format: "S%02dE%02d", s, episode)
        if let end = episodeEnd, end > episode {
            return String(format: "%@–E%02d", start, end)
        }
        return start
    }

    public var preferredRating: LibraryRatingBadge? {
        guard !ratings.isEmpty else { return nil }
        let cjkFirst = MediaIdentityNormalizer.containsCJK(showTitle ?? displayTitle)
        if cjkFirst {
            return ratings.first(where: { $0.source == "douban" })
                ?? ratings.first(where: { $0.source == "imdb" })
                ?? ratings.first
        }
        return ratings.first(where: { $0.source == "imdb" })
            ?? ratings.first(where: { $0.source == "douban" })
            ?? ratings.first
    }

    public var formattedDuration: String {
        guard duration.isFinite, duration > 0 else { return "—" }
        let total = Int(duration.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    public var formattedRuntime: String? {
        if let runtimeMinutes, runtimeMinutes > 0 {
            let h = runtimeMinutes / 60
            let m = runtimeMinutes % 60
            if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
            return "\(m)m"
        }
        guard duration.isFinite, duration >= 60 else { return nil }
        let mins = Int((duration / 60).rounded())
        let h = mins / 60
        let m = mins % 60
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(m)m"
    }

    public var remainingLabel: String? {
        guard isInProgress, duration > lastPosition else { return nil }
        let remaining = Int((duration - lastPosition).rounded(.up))
        if remaining < 60 { return "\(remaining)s left" }
        let minutes = remaining / 60
        if minutes < 60 { return "\(minutes)m left" }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin > 0 ? "\(hours)h \(remMin)m left" : "\(hours)h left"
    }
}

public struct LibraryCLIScanEntry: Codable, Sendable, Equatable {
    public let path: String
    public let fileName: String
    public let kind: MediaItemKind
    public let title: String
    public let originalTitle: String?
    public let showTitle: String?
    public let year: Int?
    public let season: Int?
    public let episode: Int?
    public let episodeEnd: Int?
    public let episodeTitle: String?
    public let sourceTags: [String]
    public let imdbID: String?
    public let tmdbID: Int?
    public let doubanID: String?
    public let ratings: [LibraryRatingBadge]
    public let genres: [String]
    public let castCount: Int
    public let posterPath: String?
    public let backdropPath: String?
    public let hasNFO: Bool
}

struct LibraryPersistedState: Codable {
    var folderPaths: [String] = []
    var sortMode: LibrarySortMode?
    // Milestone 3A optional fields (all decodeIfPresent for 0.1.0 compatibility).
    var manualOverridesByPath: [String: LibraryMatchOverride]?
    var manualOverridesByShowKey: [String: LibraryMatchOverride]?
    var tmdbLanguageCode: String?

    // Decode-only legacy fields for one-time idempotent migration into WatchHistoryStore.
    var legacyPositionsByPath: [String: Double]?
    var legacyDurationsByPath: [String: Double]?

    enum CodingKeys: String, CodingKey {
        case folderPaths
        case sortMode
        case manualOverridesByPath
        case manualOverridesByShowKey
        case tmdbLanguageCode
        case positionsByPath
        case durationsByPath
    }

    init(
        folderPaths: [String],
        sortMode: LibrarySortMode,
        manualOverridesByPath: [String: LibraryMatchOverride]? = nil,
        manualOverridesByShowKey: [String: LibraryMatchOverride]? = nil,
        tmdbLanguageCode: String? = nil
    ) {
        self.folderPaths = folderPaths
        self.sortMode = sortMode
        self.manualOverridesByPath = manualOverridesByPath?.isEmpty == true ? nil : manualOverridesByPath
        self.manualOverridesByShowKey = manualOverridesByShowKey?.isEmpty == true ? nil : manualOverridesByShowKey
        self.tmdbLanguageCode = tmdbLanguageCode
        self.legacyPositionsByPath = nil
        self.legacyDurationsByPath = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.folderPaths = try container.decodeIfPresent([String].self, forKey: .folderPaths) ?? []
        self.sortMode = try container.decodeIfPresent(LibrarySortMode.self, forKey: .sortMode)
        self.manualOverridesByPath = try container.decodeIfPresent([String: LibraryMatchOverride].self, forKey: .manualOverridesByPath)
        self.manualOverridesByShowKey = try container.decodeIfPresent([String: LibraryMatchOverride].self, forKey: .manualOverridesByShowKey)
        self.tmdbLanguageCode = try container.decodeIfPresent(String.self, forKey: .tmdbLanguageCode)
        self.legacyPositionsByPath = try container.decodeIfPresent([String: Double].self, forKey: .positionsByPath)
        self.legacyDurationsByPath = try container.decodeIfPresent([String: Double].self, forKey: .durationsByPath)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(folderPaths, forKey: .folderPaths)
        if let sortMode {
            try container.encode(sortMode, forKey: .sortMode)
        }
        if let manualOverridesByPath, !manualOverridesByPath.isEmpty {
            try container.encode(manualOverridesByPath, forKey: .manualOverridesByPath)
        }
        if let manualOverridesByShowKey, !manualOverridesByShowKey.isEmpty {
            try container.encode(manualOverridesByShowKey, forKey: .manualOverridesByShowKey)
        }
        if let tmdbLanguageCode {
            try container.encode(tmdbLanguageCode, forKey: .tmdbLanguageCode)
        }
    }
}
