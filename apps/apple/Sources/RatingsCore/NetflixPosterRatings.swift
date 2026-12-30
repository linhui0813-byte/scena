import Foundation

public struct NetflixPosterQuery: Sendable, Hashable {
    public let id: String
    public let title: String
    public let year: Int?
    public let type: String?
    public let episode: Bool

    public init(id: String, title: String, year: Int? = nil, type: String? = nil, episode: Bool = false) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.episode = episode
        self.type = episode ? "tv" : type
        // A poster can show the latest season's year, not the premiere year.
        self.year = self.type == "tv" ? nil : year
    }

    static func validID(_ id: String) -> Bool {
        (1...20).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    var isValid: Bool {
        (id.isEmpty || Self.validID(id)) && title.utf8.count <= 1024 && title.count <= 256
            && !MediaIdentityNormalizer.normalize(title).isEmpty
            && (year.map { (1888...2200).contains($0) } ?? true)
            && (type == nil || type == "movie" || type == "tv")
    }
}

public struct NetflixPosterRating: Sendable, Equatable {
    public let score: Double
    public let votes: Int
    public let verified: Bool
    public let imdbID: String?
    public let matchedTitle: String?
    public let matchedYear: Int?
    public let userConfirmed: Bool
    public let stale: Bool

    public init(score: Double, votes: Int, verified: Bool, imdbID: String? = nil, matchedTitle: String? = nil,
                matchedYear: Int? = nil, userConfirmed: Bool = false, stale: Bool = false) {
        self.score = score
        self.votes = votes
        self.verified = verified
        self.imdbID = imdbID
        self.matchedTitle = matchedTitle
        self.matchedYear = matchedYear
        self.userConfirmed = userConfirmed
        self.stale = stale
    }
}

public enum NetflixPosterOutcome: Sendable, Equatable {
    case ready(NetflixPosterRating)
    case unavailable, unrated, missingIndex
    case retry(Int), limit(Int)
}

/// Browsing does not enter watch history, pollute shared title mappings, or trigger
/// Douban/TMDb lookups. The IMDb index remains the sole source of scores and votes.
public actor NetflixPosterRatings {
    private struct Job {
        let query: NetflixPosterQuery
        var priority: Int
        var waiters: [UUID: CheckedContinuation<NetflixPosterOutcome, Never>]
        var worker: Task<Void, Never>?
    }

    private let service: RatingsService
    private let metadata: (@Sendable (String, Bool) async throws -> NetflixPosterMetadata?)?
    private let now: @Sendable () -> Date
    private lazy var store = NetflixPosterStore(directory: service.imdbDB.directory)
    private var recent: [NetflixPosterQuery: (value: NetflixPosterOutcome, expires: Date)] = [:]
    private var jobs: [Job] = []
    private var nextMetadata = ContinuousClock.now
    private var nextSuggestion = ContinuousClock.now
    private var limitedUntil = Date.distantPast

    public init(service: RatingsService, now: @escaping @Sendable () -> Date = Date.init,
                metadata: (@Sendable (String, Bool) async throws -> NetflixPosterMetadata?)? = nil) {
        self.service = service
        self.now = now
        self.metadata = metadata
    }

    public init(service: RatingsService, metadata: @escaping @Sendable (String) async -> NetflixPosterMetadata?) {
        self.init(service: service, metadata: { id, _ in await metadata(id) })
    }

    public static func parsedIMDbID(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if MediaIdentityNormalizer.isValidIMDbID(value) { return value.lowercased() }
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
              ["imdb.com", "www.imdb.com", "m.imdb.com"].contains(url.host?.lowercased() ?? ""),
              url.port == nil || url.port == 443, url.user == nil, url.password == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "title",
              MediaIdentityNormalizer.isValidIMDbID(String(parts[1])) else { return nil }
        return String(parts[1]).lowercased()
    }

    public func override(for id: String) -> String? {
        store.corrections[id]
    }

    public func saveOverride(_ imdbID: String?, for id: String) throws {
        let parsed = imdbID.flatMap(Self.parsedIMDbID)
        guard NetflixPosterQuery.validID(id), imdbID == nil || parsed != nil else { throw RatingsError.invalidResponse }
        try store.setCorrection(parsed, for: id)
        // In-flight automatic matches must never overwrite a user correction.
        recent = recent.filter { $0.key.id != id }
        for index in jobs.indices.reversed() where jobs[index].query.id == id {
            discard(at: index)
        }
        startJobs()
    }

    /// Read-only fast path. An unrelated network job must not delay known scores.
    public func cached(_ queries: [NetflixPosterQuery]) -> [NetflixPosterRating?] {
        guard service.imdbDB.isAvailable else { return Array(repeating: nil, count: queries.count) }
        return queries.map { query in
            guard query.isValid, case .ready(let rating) = local(query) else { return nil }
            return rating
        }
    }

    public func lookup(id: String, title: String, year: Int?, type: String?) async -> NetflixPosterRating? {
        if case .ready(let rating) = await result(for: .init(id: id, title: title, year: year, type: type), priority: 0) {
            return rating
        }
        return nil
    }

    public func result(for query: NetflixPosterQuery, priority: Int = 0) async -> NetflixPosterOutcome {
        guard !Task.isCancelled, query.isValid else { return .unavailable }
        guard service.imdbDB.isAvailable else { return .missingIndex }
        if let known = local(query) {
            // cached(_:) can display an expired score while we refresh its title mapping.
            guard case .ready(let value) = known, value.stale else { return known }
        }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if let index = jobs.firstIndex(where: { $0.query == query }) {
                    jobs[index].priority = max(priority, jobs[index].priority)
                    jobs[index].waiters[token] = waiter
                } else if jobs.count < 64 {
                    jobs.append(Job(query: query, priority: priority, waiters: [token: waiter]))
                    startJobs()
                } else {
                    waiter.resume(returning: .retry(2))
                }
            }
        } onCancel: {
            Task { await self.cancel(query, token: token) }
        }
    }

    public func reset() {
        for index in jobs.indices.reversed() { discard(at: index) }
        recent.removeAll()
    }

    private func discard(at index: Int) {
        let job = jobs.remove(at: index)
        job.worker?.cancel()
        for waiter in job.waiters.values { waiter.resume(returning: .retry(1)) }
    }

    private func cancel(_ query: NetflixPosterQuery, token: UUID) {
        guard let index = jobs.firstIndex(where: { $0.query == query }) else { return }
        jobs[index].waiters.removeValue(forKey: token)?.resume(returning: .retry(1))
        if jobs[index].waiters.isEmpty {
            discard(at: index)
            startJobs()
        }
    }

    private func startJobs() {
        while jobs.filter({ $0.worker != nil }).count < 2,
              let index = jobs.indices.filter({ jobs[$0].worker == nil }).max(by: { jobs[$0].priority < jobs[$1].priority }) {
            let query = jobs[index].query
            jobs[index].worker = Task(priority: .utility) {
                var outcome: NetflixPosterOutcome
                do {
                    outcome = try await resolve(query)
                } catch RatingsError.httpStatus(429) {
                    guard !Task.isCancelled else { return }
                    limitedUntil = now().addingTimeInterval(60)
                    outcome = .limit(60)
                } catch {
                    outcome = .retry(5)
                }
                guard !Task.isCancelled, let index = jobs.firstIndex(where: { $0.query == query }) else { return }
                switch outcome {
                case .retry, .limit:
                    if case .ready(let stale) = local(query) { outcome = .ready(stale) }
                case .unavailable, .unrated, .ready:
                    if recent.count >= 256, let oldest = recent.min(by: { $0.value.expires < $1.value.expires }) {
                        recent.removeValue(forKey: oldest.key)
                    }
                    recent[query] = (outcome, now().addingTimeInterval(300))
                case .missingIndex: break
                }
                let job = jobs.remove(at: index)
                for waiter in job.waiters.values { waiter.resume(returning: outcome) }
                startJobs()
            }
        }
    }

    private func local(_ query: NetflixPosterQuery) -> NetflixPosterOutcome? {
        if let id = store.corrections[query.id] {
            return score(id, verified: true, userConfirmed: true)
        }
        if let entry = store.identity(for: query) {
            let canUpgrade = !entry.verified && query.year != nil && entry.displayYear == nil
            if !canUpgrade {
                return score(entry.imdbID, verified: entry.verified, title: entry.title, year: entry.year,
                             stale: entry.expires <= now())
            }
        }
        // Opening Details may have populated the toolbar map after an ID-less
        // banner missed. A cached miss must not hide that new evidence.
        let found = recent[query].flatMap { $0.expires > now() ? $0.value : nil }
        if let found, found != .unavailable { return found }
        return sharedMapping(title: query.title, year: query.year, type: query.type) ?? found
    }

    private func sharedMapping(title: String, year: Int?, type: String?) -> NetflixPosterOutcome? {
        guard let type, let year else { return nil }
        let key = MediaIdentityNormalizer.normalizedKey(kind: type, title: title, year: year)
        guard let mapping = service.cacheStore.getIDMap(normKey: key), mapping.confidence >= 0.9,
              let id = mapping.imdbID, MediaIdentityNormalizer.isValidIMDbID(id) else { return nil }
        return score(id, verified: mapping.confidence == 1, title: title, year: year)
    }

    private func score(_ id: String, verified: Bool, title: String? = nil, year: Int? = nil,
                       userConfirmed: Bool = false, stale: Bool = false) -> NetflixPosterOutcome {
        guard let record = service.imdbDB.lookup(tconst: id), (0.1...10).contains(record.rating),
              record.votes > 0 else { return .unrated }
        return .ready(NetflixPosterRating(score: record.rating, votes: record.votes, verified: verified,
                                         imdbID: id, matchedTitle: title, matchedYear: year,
                                         userConfirmed: userConfirmed, stale: stale))
    }

    private func resolve(_ query: NetflixPosterQuery) async throws -> NetflixPosterOutcome {
        try Task.checkCancellation()
        let cooldown = limitedUntil.timeIntervalSince(now())
        if cooldown > 0 { return .limit(Int(ceil(cooldown))) }
        let needsInfo = NetflixPosterMatcher.needsMetadata(for: query)
        var info = needsInfo ? try await publicTitle(query) : nil
        var candidates: [IMDbSuggestionCandidate] = []
        var searched: Set<String> = []
        // Prefer one cheap exact search. If it is inconclusive, public title metadata
        // can distinguish remakes, a translated title, a sequel or a series episode.
        for attempt in 0..<2 {
            if let info {
                guard info.id == nil || info.id == query.id || (query.episode && info.type == "tv"),
                      query.type == nil || info.type == nil || query.type == info.type,
                      info.type == "tv" || query.year == nil || info.year == nil || query.year == info.year
                else { return .unavailable }
                if let hit = sharedMapping(title: info.title, year: info.year, type: info.type) { return hit }
            }
            var match = NetflixPosterMatcher.match(candidates, for: query, metadata: info)
            for term in NetflixPosterMatcher.queries(for: query, metadata: info) {
                if match?.verified == true { break }
                guard searched.insert(term).inserted else { continue }
                try Task.checkCancellation()
                if service.suggestionClient is IMDbSuggestionClient {
                    try await waitForSlot(metadata: false)
                }
                candidates += try await service.searchIMDbCandidates(query: term)
                try Task.checkCancellation()
                match = NetflixPosterMatcher.match(candidates, for: query, metadata: info)
            }
            if attempt == 0, !needsInfo, match?.verified != true, let extra = try await publicTitle(query) {
                info = extra
                continue
            }
            // A hover or detail lookup can finish before its less specific poster
            // request. The later reply must not downgrade the corroborated identity.
            if match?.verified != true, let saved = store.identity(for: query), saved.verified, saved.expires > now() {
                return score(saved.imdbID, verified: true, title: saved.title, year: saved.year)
            }
            guard let match else { return .unavailable }
            let hit = match.candidate
            let outcome = score(hit.id, verified: match.verified, title: hit.title, year: hit.year)
            if case .ready = outcome, !query.id.isEmpty {
                let names = [query.title, hit.title] + (info.map { [$0.title] + $0.aliases } ?? [])
                let kind = hit.qid?.lowercased().contains("series") == true ? "tv" : "movie"
                let canonicalID = info.flatMap { page -> String? in
                    guard match.verified, page.type == kind, kind == "tv" || page.year != nil,
                          MediaIdentityNormalizer.normalize(page.title) == MediaIdentityNormalizer.normalize(hit.title)
                    else { return nil }
                    return page.id
                }
                let entry = NetflixPosterStore.Entry(
                    imdbID: hit.id, title: hit.title, year: hit.year,
                    type: kind,
                    displayYear: info?.year ?? query.year,
                    labels: names.prefix(6).map(MediaIdentityNormalizer.normalize),
                    verified: match.verified,
                    canonicalID: canonicalID,
                    expires: now().addingTimeInterval(match.verified ? 30 * 86400 : 86400)
                )
                store.record(entry, for: query.id)
            }
            return outcome
        }
        return .unavailable
    }

    private func publicTitle(_ query: NetflixPosterQuery) async throws -> NetflixPosterMetadata? {
        guard !query.id.isEmpty, let metadata else { return nil }
        try await waitForSlot(metadata: true)
        let value = try await metadata(query.id, query.episode)
        try Task.checkCancellation()
        return value
    }

    private func waitForSlot(metadata: Bool) async throws {
        // A second worker can wake at the same instant. Recheck the slot after
        // every suspension and never reserve a future slot for a cancelled job.
        while (metadata ? nextMetadata : nextSuggestion) > .now {
            try await Task.sleep(until: metadata ? nextMetadata : nextSuggestion, clock: .continuous)
        }
        try Task.checkCancellation()
        if limitedUntil > now() { throw RatingsError.httpStatus(429) }
        if metadata { nextMetadata = .now + .seconds(1) } else { nextSuggestion = .now + .seconds(1) }
    }
}
