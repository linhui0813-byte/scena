import Foundation
import RatingsCore

public struct LibrarySeasonGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let seasonNumber: Int
    public let episodes: [LibraryVideoItem]

    public var totalCount: Int { episodes.count }
    public var watchedCount: Int { episodes.reduce(0) { $0 + ($1.isCompleted ? 1 : 0) } }
    public var unwatchedCount: Int { totalCount - watchedCount }
    public var nextUnwatchedEpisode: LibraryVideoItem? {
        episodes.first(where: { !$0.isCompleted })
    }
}

public struct LibraryTVShowGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let originalTitle: String?
    public let yearRange: String?
    public let posterURL: URL?
    public let backdropURL: URL?
    public let genres: [String]
    public let overview: String?
    public let cast: [NFOCastMember]
    public let seasons: [LibrarySeasonGroup]
    public let totalEpisodes: Int
    public let watchedEpisodes: Int
    public let unwatchedEpisodes: Int
    public let preferredRating: LibraryRatingBadge?
    public let nextUpEpisode: LibraryVideoItem?
    public let representativeItem: LibraryVideoItem
    public let lastWatchedAt: Date?
    public let latestModifiedAt: Date

    public var isAllWatched: Bool {
        totalEpisodes > 0 && unwatchedEpisodes == 0
    }
}

/// Pure grouping engine turning flat scanned items into Movies, TV Shows (Show -> Season -> Episode),
/// and Audio views using `WatchHistoryStore`-hydrated playback fields exclusively.
public enum LibraryGrouping {
    public static func movies(from items: [LibraryVideoItem]) -> [LibraryVideoItem] {
        items.filter { $0.mediaKind == .video && $0.parsedKind != .episode }
    }

    public static func audio(from items: [LibraryVideoItem]) -> [LibraryVideoItem] {
        items.filter { $0.mediaKind == .audio }
    }

    public static func tvShows(from items: [LibraryVideoItem]) -> [LibraryTVShowGroup] {
        let episodes = items.filter { $0.mediaKind == .video && $0.parsedKind == .episode }
        guard !episodes.isEmpty else { return [] }

        var buckets: [String: [LibraryVideoItem]] = [:]
        for ep in episodes {
            let key = canonicalShowKey(for: ep)
            buckets[key, default: []].append(ep)
        }

        return buckets.map { key, groupEpisodes in
            buildShowGroup(key: key, episodes: groupEpisodes)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public static func canonicalShowKey(for item: LibraryVideoItem) -> String {
        if let tmdbID = item.tmdbID {
            return "tv:tmdb:\(tmdbID)"
        }
        if let imdbID = item.imdbID {
            return "tv:imdb:\(imdbID)"
        }
        if let showKey = item.showKey, !showKey.isEmpty {
            return showKey
        }
        let name = item.showTitle ?? item.displayTitle
        return MediaIdentityNormalizer.normalizedKey(kind: "tv", title: name, year: item.year)
    }

    private static func buildShowGroup(key: String, episodes: [LibraryVideoItem]) -> LibraryTVShowGroup {
        let orderedEpisodes = episodes.sorted(by: episodeSortOrder)
        var seasonBuckets: [Int: [LibraryVideoItem]] = [:]
        for ep in orderedEpisodes {
            let s = ep.season ?? 1
            seasonBuckets[s, default: []].append(ep)
        }

        let seasons = seasonBuckets.keys.sorted().map { seasonNum in
            LibrarySeasonGroup(
                id: "\(key)#S\(seasonNum)",
                seasonNumber: seasonNum,
                episodes: seasonBuckets[seasonNum]!.sorted(by: episodeSortOrder)
            )
        }

        let total = orderedEpisodes.count
        let watched = orderedEpisodes.reduce(0) { $0 + ($1.isCompleted ? 1 : 0) }
        let unwatched = total - watched

        // Next Up precedence: most recently watched in-progress episode, else first unwatched episode.
        let inProgress = orderedEpisodes
            .filter(\.isInProgress)
            .sorted { ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast) }
        let nextUp = inProgress.first ?? orderedEpisodes.first(where: { !$0.isCompleted })

        let representative = orderedEpisodes.first(where: { $0.posterURL != nil })
            ?? orderedEpisodes.first(where: { $0.backdropURL != nil })
            ?? orderedEpisodes[0]

        let title = orderedEpisodes.compactMap(\.showTitle).first(where: { !$0.isEmpty }) ?? representative.displayTitle
        let originalTitle = orderedEpisodes.compactMap(\.originalTitle).first(where: { !$0.isEmpty })
        let years = orderedEpisodes.compactMap(\.year).sorted()
        let yearRange: String?
        if let first = years.first, let last = years.last {
            yearRange = first == last ? "\(first)" : "\(first)–\(last)"
        } else {
            yearRange = nil
        }

        let posterURL = orderedEpisodes.compactMap(\.posterURL).first
        let backdropURL = orderedEpisodes.compactMap(\.backdropURL).first
        let genres = orderedEpisodes.first(where: { !$0.genres.isEmpty })?.genres ?? []
        let overview = orderedEpisodes.compactMap(\.overview).first(where: { !$0.isEmpty })
        let cast = orderedEpisodes.first(where: { !$0.cast.isEmpty })?.cast ?? []
        let rating = orderedEpisodes.compactMap(\.preferredRating).first
        let lastWatchedAt = orderedEpisodes.compactMap(\.lastWatchedAt).max()
        let latestModifiedAt = orderedEpisodes.map(\.modifiedAt).max() ?? .distantPast

        return LibraryTVShowGroup(
            id: key,
            title: title,
            originalTitle: originalTitle,
            yearRange: yearRange,
            posterURL: posterURL,
            backdropURL: backdropURL,
            genres: genres,
            overview: overview,
            cast: cast,
            seasons: seasons,
            totalEpisodes: total,
            watchedEpisodes: watched,
            unwatchedEpisodes: unwatched,
            preferredRating: rating,
            nextUpEpisode: nextUp,
            representativeItem: representative,
            lastWatchedAt: lastWatchedAt,
            latestModifiedAt: latestModifiedAt
        )
    }

    private static func episodeSortOrder(_ lhs: LibraryVideoItem, _ rhs: LibraryVideoItem) -> Bool {
        let ls = lhs.season ?? 1
        let rs = rhs.season ?? 1
        if ls != rs { return ls < rs }
        let le = lhs.episode ?? Int.max
        let re = rhs.episode ?? Int.max
        if le != re { return le < re }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }
}
