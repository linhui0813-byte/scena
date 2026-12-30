import AppKit
import Foundation
import RatingsCore

extension LibraryStore {
    public var tmdbClientStatus: TMDbClientStatus {
        guard let client = activeTMDbClient() else { return .disabled }
        return client.status
    }

    public func activeTMDbClient() -> TMDbClient? {
        if let tmdbClient { return tmdbClient }
        guard let supportDir = resolvedAppSupportDir() else { return nil }
        let client = TMDbClient(appSupportDir: supportDir, secretStore: secretStore)
        tmdbClient = client
        return client
    }

    public func tmdbCacheSizeBytes() -> Int64 {
        activeTMDbClient()?.cacheSizeBytes() ?? 0
    }

    public func purgeTMDbCache() throws {
        try activeTMDbClient()?.purgeCache()
        clearThumbnailCache()
    }

    public func saveTMDbAPIKey(_ rawKey: String) throws {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try secretStore.delete(account: KeychainSecretStore.defaultAccount)
        } else {
            try secretStore.set(trimmed, account: KeychainSecretStore.defaultAccount)
        }
        tmdbClient?.resetStatusAfterKeyChange()
        tmdbRevision += 1
    }

    public func deleteTMDbAPIKey() throws {
        try secretStore.delete(account: KeychainSecretStore.defaultAccount)
        tmdbClient?.resetStatusAfterKeyChange()
        tmdbRevision += 1
    }

    public func effectiveTMDbLanguage() -> TMDbLanguage {
        if let code = tmdbLanguageCode, let lang = TMDbLanguage(rawValue: code) {
            return lang
        }
        return .fromSystemLocale()
    }

    public func searchTMDb(
        query: String,
        year: Int?,
        type: TMDbMediaType
    ) async throws -> [TMDbSearchCandidate] {
        guard let client = activeTMDbClient() else {
            throw TMDbError.missingKey
        }
        do {
            let result = try await client.search(
                query: query,
                year: year,
                type: type,
                language: effectiveTMDbLanguage()
            )
            tmdbRevision += 1
            return result
        } catch {
            tmdbRevision += 1
            throw error
        }
    }

    public func fetchTMDbDetail(id: Int, type: TMDbMediaType) async throws -> TMDbMediaDetail {
        guard let client = activeTMDbClient() else {
            throw TMDbError.missingKey
        }
        do {
            let detail = try await client.details(id: id, type: type, language: effectiveTMDbLanguage())
            tmdbRevision += 1
            return detail
        } catch {
            tmdbRevision += 1
            throw error
        }
    }

    public func pinMatch(_ override: LibraryMatchOverride, for item: LibraryVideoItem) {
        if isItemHidden(item.url.path) { return }
        if item.parsedKind == .episode, let key = item.showKey {
            manualOverridesByShowKey[key] = override
        } else {
            manualOverridesByPath[item.id] = override
        }
        persistState()
        applyOverridesToLoadedItems()
        invalidateThumbnails(for: item.id)
        if let service = ratingsService {
            let subjectKey = item.parsedKind == .episode
                ? (item.showKey.map { "show:\($0)" } ?? "file:\(item.id)")
                : "file:\(item.id)"
            let pin = RatingsCachePin(
                subjectKey: subjectKey,
                imdbID: override.imdbID,
                tmdbID: override.tmdbID,
                tmdbType: override.tmdbType,
                doubanID: override.doubanID,
                doubanScore: override.doubanScore,
                doubanVotes: nil
            )
            Task {
                await service.savePin(pin)
                await MainActor.run { self.ratingsRevision += 1 }
            }
        }
    }

    public func pinShowMatch(_ override: LibraryMatchOverride, forShowKey showKey: String) {
        manualOverridesByShowKey[showKey] = override
        persistState()
        applyOverridesToLoadedItems()
        clearThumbnailCache()
    }

    public func clearMatch(for item: LibraryVideoItem) {
        var changed = false
        if manualOverridesByPath.removeValue(forKey: item.id) != nil { changed = true }
        if let key = item.showKey, manualOverridesByShowKey.removeValue(forKey: key) != nil { changed = true }
        if changed {
            persistState()
            if let service = ratingsService {
                let subjectKey = item.parsedKind == .episode
                    ? (item.showKey.map { "show:\($0)" } ?? "file:\(item.id)")
                    : "file:\(item.id)"
                Task {
                    await service.deletePin(subjectKey: subjectKey)
                    await MainActor.run { self.ratingsRevision += 1 }
                }
            }
            rescan()
        }
    }

    public func resolveRatings(for item: LibraryVideoItem) async -> RatingDisplayPayload? {
        guard !isItemHidden(item.url.path), let service = ratingsService else { return nil }
        let subjectKey = item.parsedKind == .episode
            ? (item.showKey.map { "show:\($0)" } ?? "file:\(item.id)")
            : "file:\(item.id)"
        let title = item.parsedKind == .episode ? (item.showTitle ?? item.displayTitle) : item.displayTitle
        let nfoIMDb = item.ratings.first(where: { $0.source == "imdb" })
        let nfoDouban = item.ratings.first(where: { $0.source == "douban" })
        let query = RatingsQuery(
            subjectKey: subjectKey,
            title: title,
            originalTitle: item.originalTitle,
            year: item.year,
            mediaType: item.parsedKind == .episode ? .tv : .movie,
            nfoIMDbID: item.imdbID,
            nfoIMDbRating: nfoIMDb?.value,
            nfoIMDbVotes: nfoIMDb?.votes,
            nfoDoubanID: item.doubanID,
            nfoDoubanRating: nfoDouban?.value,
            nfoDoubanVotes: nfoDouban?.votes,
            isCNChannel: false
        )
        return await service.resolve(query)
    }

    public func resolveWatchAvailability(for item: LibraryVideoItem) async -> WatchAvailabilityResult? {
        guard !isItemHidden(item.url.path), let service = ratingsService else { return nil }
        let title = item.parsedKind == .episode ? (item.showTitle ?? item.displayTitle) : item.displayTitle
        return await service.resolveWatchAvailability(
            title: title,
            originalTitle: item.originalTitle,
            year: item.year,
            mediaType: item.parsedKind == .episode ? .tv : .movie,
            tmdbID: item.tmdbID
        )
    }

    public func searchIMDbCandidates(query: String) async throws -> [IMDbSuggestionCandidate] {
        guard let service = ratingsService else {
            let client = IMDbSuggestionClient()
            return try await client.search(query: query)
        }
        return try await service.searchIMDbCandidates(query: query)
    }

    public func clearShowMatch(forShowKey showKey: String) {
        guard manualOverridesByShowKey.removeValue(forKey: showKey) != nil else { return }
        persistState()
        rescan()
    }

    func applyOverride(to item: LibraryVideoItem) -> LibraryVideoItem {
        if let exact = manualOverridesByPath[item.id] {
            return item.applyingOverride(exact)
        }
        if let key = item.showKey, let showPin = manualOverridesByShowKey[key] {
            return item.applyingOverride(showPin)
        }
        return item
    }

    func applyOverridesToLoadedItems() {
        replaceItems(items.map { applyOverride(to: $0) })
    }

    func resolvedAppSupportDir() -> URL? {
        if let appSupportDirOverride { return appSupportDirOverride }
        guard let settingsURL = settingsStore?.fileURL else { return nil }
        return settingsURL.deletingLastPathComponent().deletingLastPathComponent()
    }

    func loadArtworkForRole(item: LibraryVideoItem, role: ArtworkRole) async -> NSImage? {
        if isItemHidden(item.url.path) { return nil }

        // 1. Local sidecar artwork (already symlink-contained to library root).
        switch role {
        case .poster:
            if let posterURL = item.posterURL,
               let image = await Task.detached(priority: .utility, operation: {
                   SidecarArtworkResolver.decodeImage(at: posterURL, role: .poster)
               }).value {
                return image
            }
            if let tmdbPath = item.tmdbPosterPath, let tmdbID = item.tmdbID, let client = activeTMDbClient() {
                if let cachedFile = try? await client.fetchImage(path: tmdbPath, tmdbID: tmdbID, isBackdrop: false),
                   let image = await Task.detached(priority: .utility, operation: {
                       SidecarArtworkResolver.decodeImage(at: cachedFile, role: .poster)
                   }).value {
                    return image
                }
            }
        case .backdrop:
            if let backdropURL = item.backdropURL,
               let image = await Task.detached(priority: .utility, operation: {
                   SidecarArtworkResolver.decodeImage(at: backdropURL, role: .backdrop)
               }).value {
                return image
            }
            if let tmdbPath = item.tmdbBackdropPath, let tmdbID = item.tmdbID, let client = activeTMDbClient() {
                if let cachedFile = try? await client.fetchImage(path: tmdbPath, tmdbID: tmdbID, isBackdrop: true),
                   let image = await Task.detached(priority: .utility, operation: {
                       SidecarArtworkResolver.decodeImage(at: cachedFile, role: .backdrop)
                   }).value {
                    return image
                }
            }
            return nil
        case .frame:
            break
        }

        // 2. Fallback: embedded audio artwork or AVAssetImageGenerator frame thumbnail.
        let sampleTime = min(max(1.0, item.duration * 0.2), max(1.0, item.duration - 1.0))
        return await Self.generateThumbnail(url: item.url, seconds: sampleTime, mediaKind: item.mediaKind)
    }

    func sortItems(_ list: [LibraryVideoItem], by mode: LibrarySortMode) -> [LibraryVideoItem] {
        list.sorted { lhs, rhs in
            switch mode {
            case .title:
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            case .dateModified:
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            case .duration:
                if lhs.duration != rhs.duration { return lhs.duration > rhs.duration }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            case .recentlyWatched:
                let ld = lhs.lastWatchedAt ?? .distantPast
                let rd = rhs.lastWatchedAt ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
            }
        }
    }

    func sortShows(_ list: [LibraryTVShowGroup], by mode: LibrarySortMode) -> [LibraryTVShowGroup] {
        list.sorted { lhs, rhs in
            switch mode {
            case .title, .duration:
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .dateModified:
                if lhs.latestModifiedAt != rhs.latestModifiedAt { return lhs.latestModifiedAt > rhs.latestModifiedAt }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .recentlyWatched:
                let ld = lhs.lastWatchedAt ?? .distantPast
                let rd = rhs.lastWatchedAt ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }
}
