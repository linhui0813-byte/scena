import Foundation

public enum RatingOrdering: String, Codable, Sendable, Equatable {
    case imdbFirst
    case doubanFirst

    /// Douban-first on CN channels or CJK titles; IMDb-first on global channels with Latin titles.
    public static func resolve(
        title: String,
        originalTitle: String? = nil,
        isCNChannel: Bool = false
    ) -> RatingOrdering {
        if isCNChannel
            || MediaIdentityNormalizer.containsCJK(title)
            || MediaIdentityNormalizer.containsCJK(originalTitle ?? "") {
            return .doubanFirst
        }
        return .imdbFirst
    }
}

public enum RatingLinkValidator {
    /// Strictly validates outbound rating click URLs before launching in the user's browser.
    public static func validatedURL(_ raw: URL?) -> URL? {
        guard let raw,
              let components = URLComponents(url: raw, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil,
              components.password == nil else {
            return nil
        }
        let path = components.path
        switch host {
        case "www.imdb.com":
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 2,
                  parts[0] == "title",
                  MediaIdentityNormalizer.isValidIMDbID(parts[1]) else {
                return nil
            }
            return raw
        case "movie.douban.com":
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 2,
                  parts[0] == "subject",
                  MediaIdentityNormalizer.extractDoubanID(from: parts[1]) != nil else {
                return nil
            }
            return raw
        case "search.douban.com":
            guard path == "/movie/subject_search",
                  let q = components.queryItems?.first(where: { $0.name == "search_text" })?.value,
                  !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return raw
        default:
            return nil
        }
    }

    public static func imdbTitleURL(id: String) -> URL? {
        guard let clean = MediaIdentityNormalizer.extractIMDbID(from: id) else { return nil }
        return validatedURL(URL(string: "https://www.imdb.com/title/\(clean)/"))
    }

    public static func doubanSubjectURL(id: String) -> URL? {
        guard let clean = MediaIdentityNormalizer.extractDoubanID(from: id) else { return nil }
        return validatedURL(URL(string: "https://movie.douban.com/subject/\(clean)/"))
    }

    public static func doubanSearchURL(title: String, originalTitle: String? = nil) -> URL {
        let preferred: String
        if MediaIdentityNormalizer.containsCJK(title) {
            preferred = title
        } else if let originalTitle, MediaIdentityNormalizer.containsCJK(originalTitle) {
            preferred = originalTitle
        } else {
            preferred = title.isEmpty ? (originalTitle ?? "") : title
        }
        let cleaned = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "search.douban.com"
        components.path = "/movie/subject_search"
        components.queryItems = [URLQueryItem(name: "search_text", value: cleaned.isEmpty ? "movie" : cleaned)]
        return components.url!
    }
}

public enum RatingsError: Error, LocalizedError, Equatable, Sendable {
    case insecureURL(String)
    case httpStatus(Int)
    case compressedTooLarge(Int64)
    case inflatedTooLarge(Int64)
    case lineTooLong(Int)
    case tooManyRows(Int)
    case invalidHeader(String)
    case corruptData(String)
    case rowFloorNotMet(actual: Int, required: Int)
    case integrityCheckFailed(String)
    case sqliteError(String)
    case responseTooLarge(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .insecureURL(let raw):
            return "Blocked non-HTTPS ratings URL: \(raw)"
        case .httpStatus(let code):
            return "Ratings request failed (HTTP \(code))."
        case .compressedTooLarge(let bytes):
            return "IMDb dataset exceeded compressed size limit (\(bytes) bytes)."
        case .inflatedTooLarge(let bytes):
            return "IMDb dataset exceeded decompressed size limit (\(bytes) bytes)."
        case .lineTooLong(let len):
            return "IMDb dataset contained an overlong line (\(len) bytes)."
        case .tooManyRows(let count):
            return "IMDb dataset exceeded row safety cap (\(count) rows)."
        case .invalidHeader(let header):
            return "Unexpected IMDb ratings header: \(header)"
        case .corruptData(let detail):
            return "Corrupt ratings data: \(detail)"
        case .rowFloorNotMet(let actual, let required):
            return "IMDb dataset too small (\(actual) rows, expected at least \(required))."
        case .integrityCheckFailed(let msg):
            return "SQLite integrity check failed: \(msg)"
        case .sqliteError(let msg):
            return "SQLite error: \(msg)"
        case .responseTooLarge(let bytes):
            return "Response exceeded safety limit (\(bytes) bytes)."
        case .invalidResponse:
            return "Invalid ratings response."
        }
    }
}
