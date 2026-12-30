import Foundation

public struct NetflixPosterRating: Sendable, Equatable {
    public let score: Double
    public let votes: Int
    public let verified: Bool

    public init(score: Double, votes: Int, verified: Bool) {
        self.score = score
        self.votes = votes
        self.verified = verified
    }
}

/// Separate from the active title's rating. Browsing must not write speculative matches
/// into the shared ID map or trigger Douban and TMDb lookups for each card.
public actor NetflixPosterRatings {
    private struct Query: Hashable {
        let id: String
        let title: String
        let year: Int?
        let type: String?
    }

    private struct Job {
        let query: Query
        var waiters: [UUID: CheckedContinuation<NetflixPosterRating?, Never>]
    }

    private struct Cached {
        let rating: NetflixPosterRating?
        let expires: ContinuousClock.Instant
    }

    private let service: RatingsService
    private let metadata: @Sendable (String) async -> NetflixPosterMetadata?
    private var cache: [Query: Cached] = [:]
    private var queue: [Job] = []
    private var worker: Task<Void, Never>?
    private var nextMetadataRequest = ContinuousClock.now

    public init(
        service: RatingsService,
        metadata: @escaping @Sendable (String) async -> NetflixPosterMetadata? = { _ in nil }
    ) {
        self.service = service
        self.metadata = metadata
    }

    public func lookup(id: String, title: String, year: Int?, type: String?) async -> NetflixPosterRating? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled,
              id.utf8.count <= 20, id.utf8.allSatisfy({ (48...57).contains($0) }),
              title.utf8.count <= 1024, title.count <= 256, !MediaIdentityNormalizer.normalize(title).isEmpty,
              year.map({ (1888...2200).contains($0) }) ?? true,
              type == nil || type == "movie" || type == "tv" else { return nil }
        let query = Query(id: id, title: title, year: year, type: type)
        if let hit = cache[query], hit.expires > .now { return hit.rating }

        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if let index = queue.firstIndex(where: { $0.query == query }) {
                    queue[index].waiters[token] = waiter
                } else if queue.count < 48 {
                    queue.append(Job(query: query, waiters: [token: waiter]))
                    startNext()
                } else {
                    waiter.resume(returning: nil)
                }
            }
        } onCancel: {
            Task { await self.cancel(query, token: token) }
        }
    }

    public func reset() {
        worker?.cancel()
        for job in queue {
            for waiter in job.waiters.values { waiter.resume(returning: nil) }
        }
        queue.removeAll()
        cache.removeAll()
    }

    private func cancel(_ query: Query, token: UUID) {
        guard let index = queue.firstIndex(where: { $0.query == query }) else { return }
        queue[index].waiters.removeValue(forKey: token)?.resume(returning: nil)
        if queue[index].waiters.isEmpty {
            if index == 0 { worker?.cancel() }
            queue.remove(at: index)
        }
    }

    // One request at a time preserves the shared suggestion client's minimum spacing
    // even when a whole carousel becomes visible in the same frame.
    private func startNext() {
        guard worker == nil, let query = queue.first?.query else { return }
        worker = Task(priority: .utility) {
            let rating = await resolve(query)
            if !Task.isCancelled {
                if cache.count >= 256, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
                    cache.removeValue(forKey: oldest.key)
                }
                cache[query] = Cached(rating: rating, expires: .now + .seconds(rating == nil ? 300 : 3600))
                let job = queue.removeFirst()
                for waiter in job.waiters.values { waiter.resume(returning: rating) }
            }
            worker = nil
            startNext()
        }
    }

    private func resolve(_ query: Query) async -> NetflixPosterRating? {
        guard !Task.isCancelled, service.imdbDB.isAvailable else { return nil }
        var title = query.title
        var year = query.year
        var type = query.type
        var cast: [String] = []
        if let rating = cachedRating(title: title, year: year, type: type) { return rating }

        // Only a title for this Netflix ID can replace a localized search term.
        // IMDb's first result alone is insufficient evidence of a translation.
        if !query.id.isEmpty, MediaIdentityNormalizer.containsCJK(title),
           let info = await localizedMetadata(id: query.id) {
            guard !Task.isCancelled,
                  year == nil || info.year == nil || year == info.year,
                  type == nil || info.type == nil || type == info.type else { return nil }
            title = info.title
            year = year ?? info.year
            type = type ?? info.type
            cast = info.cast
            if let rating = cachedRating(title: title, year: year, type: type) { return rating }
        }

        guard !Task.isCancelled,
              let candidates = try? await service.searchIMDbCandidates(query: title),
              !Task.isCancelled else { return nil }
        let normalized = MediaIdentityNormalizer.normalize(title)
        let matches = candidates.filter { candidate in
            guard MediaIdentityNormalizer.isValidIMDbID(candidate.id),
                  MediaIdentityNormalizer.normalize(candidate.title) == normalized,
                  year == nil || candidate.year == year else { return false }
            switch candidate.qid?.lowercased() {
            case "movie", "tvmovie": return type == nil || type == "movie"
            case "tvseries", "tvminiseries": return type == nil || type == "tv"
            default: return false
            }
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        // Netflix may display the latest season year, while IMDb stores the premiere.
        // An independently matching cast member can corroborate a series instead.
        let castNames = Set(cast.map(MediaIdentityNormalizer.normalize).filter { !$0.isEmpty })
        let verified = year != nil || (type == "tv" && (match.stars ?? "").split(separator: ",").contains {
            castNames.contains(MediaIdentityNormalizer.normalize(String($0)))
        })
        guard verified || (match.rank ?? .max) <= IMDbSuggestionClient.uniqueNoYearMaxRank else { return nil }
        return rating(id: match.id, verified: verified)
    }

    private func localizedMetadata(id: String) async -> NetflixPosterMetadata? {
        // Some lookups finish locally after translation without hitting the paced IMDb client.
        if nextMetadataRequest > .now {
            try? await Task.sleep(until: nextMetadataRequest, clock: .continuous)
        }
        guard !Task.isCancelled else { return nil }
        nextMetadataRequest = .now + .seconds(1)
        return await metadata(id)
    }

    private func cachedRating(title: String, year: Int?, type: String?) -> NetflixPosterRating? {
        guard let type, let year else { return nil }
        let key = MediaIdentityNormalizer.normalizedKey(kind: type, title: title, year: year)
        guard let mapping = service.cacheStore.getIDMap(normKey: key),
              mapping.confidence >= 0.9, let id = mapping.imdbID else { return nil }
        // The shared resolver also permits nearby release years. Only a pinned
        // mapping merits a check mark without an exact-year comparison here.
        return rating(id: id, verified: mapping.confidence == 1)
    }

    private func rating(id: String, verified: Bool) -> NetflixPosterRating? {
        guard let record = service.imdbDB.lookup(tconst: id) else { return nil }
        return NetflixPosterRating(score: record.rating, votes: record.votes, verified: verified)
    }
}
