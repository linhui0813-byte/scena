import Foundation
import RatingsCore
import ScenaPluginSDK

/// Headless CLI handlers for `--ratings` and `--refresh-imdb-ratings`.
/// Strictly prints zero secrets/tokens and uses detached execution to avoid main-thread deadlocks.
@MainActor
enum CLIRatingsRunner {
    static func handleIfRequested(args: [String], wantsJSON: Bool) -> Int32? {
        if let idx = args.firstIndex(of: "--ratings") {
            return handleRatingsLookup(args: args, flagIndex: idx, wantsJSON: wantsJSON)
        }
        if args.contains("--refresh-imdb-ratings") {
            return handleRefreshIMDb(args: args, wantsJSON: wantsJSON)
        }
        return nil
    }

    private static func handleRatingsLookup(args: [String], flagIndex: Int, wantsJSON: Bool) -> Int32 {
        guard flagIndex + 1 < args.count else {
            fputs("ERROR: --ratings requires <title>\n", stderr)
            return 2
        }
        let title = args[flagIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.hasPrefix("--") else {
            fputs("ERROR: --ratings requires a non-empty <title>\n", stderr)
            return 2
        }

        var year: Int?
        if let yIdx = args.firstIndex(of: "--year") {
            guard yIdx + 1 < args.count,
                  let parsedYear = Int(args[yIdx + 1]),
                  (1888...2200).contains(parsedYear) else {
                fputs("ERROR: --year requires a valid year (1888–2200)\n", stderr)
                return 2
            }
            year = parsedYear
        }

        var mediaType: RatingMediaType = .movie
        if let tIdx = args.firstIndex(of: "--type") {
            guard tIdx + 1 < args.count,
                  let parsed = RatingMediaType(rawValue: args[tIdx + 1].lowercased()) else {
                fputs("ERROR: --type must be 'movie' or 'tv'\n", stderr)
                return 2
            }
            mediaType = parsed
        }

        var imdbID: String?
        if let iIdx = args.firstIndex(of: "--imdb-id") {
            guard iIdx + 1 < args.count,
                  let parsedID = MediaIdentityNormalizer.extractIMDbID(from: args[iIdx + 1]) else {
                fputs("ERROR: --imdb-id requires a valid IMDb ID (e.g. tt1375666)\n", stderr)
                return 2
            }
            imdbID = parsedID
        }

        let supportDir = resolvedSupportDir()
        let doubanEnabled = UserDefaults.standard.bool(forKey: AppModel.doubanPoliteLookupDefaultsKey)
        let doubanEndpoint = UserDefaults.standard.string(forKey: AppModel.doubanEndpointDefaultsKey)
            .flatMap { MediaIdentityNormalizer.validatedHTTPSURL($0) }
        let query = RatingsQuery(
            title: title,
            year: year,
            mediaType: mediaType,
            nfoIMDbID: imdbID,
            isCNChannel: false
        )

        let payload: RatingDisplayPayload = runBlocking {
            let service = RatingsService(
                appSupportDir: supportDir,
                tmdbClient: TMDbClient(appSupportDir: supportDir),
                doubanEnabled: doubanEnabled,
                doubanEndpoint: doubanEndpoint
            )
            return await service.resolve(query)
        }

        if wantsJSON {
            printJSON(payload)
        } else {
            let summary = payload.orderedEntries.map(\.label).joined(separator: " · ")
            print("\(payload.title) [\(payload.status.rawValue)] — \(summary)")
            if let imdbID = payload.imdbID { print("IMDb ID: \(imdbID)") }
            print("Douban Search: \(payload.doubanSearchURL.absoluteString)")
            if !payload.imdbIndexPresent {
                print("Note: Local IMDb ratings index not downloaded yet (run --refresh-imdb-ratings).")
            }
        }
        return 0
    }

    private static func handleRefreshIMDb(args: [String], wantsJSON: Bool) -> Int32 {
        let force = args.contains("--force")
        let supportDir = resolvedSupportDir()
        let outcome: Result<IMDbRefreshResult, Error> = runBlocking {
            let db = IMDbRatingsDatabase(appSupportDir: supportDir)
            do {
                return .success(try await db.refresh(force: force))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(let result):
            if wantsJSON {
                printJSON(result)
            } else {
                print("IMDb ratings \(result.status.rawValue): \(result.rowCount) rows (\(result.bytesDownloaded) bytes, \(result.elapsedMs) ms)")
                print("Database: \(result.dbPath)")
            }
            return 0
        case .failure(let error):
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func resolvedSupportDir() -> URL {
        PluginManager.defaultAppSupportDirectory()
    }

    private static func runBlocking<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let value = await operation()
            box.set(value)
            sem.signal()
        }
        sem.wait()
        return box.get()!
    }

    private static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }
}

private final class ResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func set(_ newValue: T) { lock.withLock { value = newValue } }
    func get() -> T? { lock.withLock { value } }
}
