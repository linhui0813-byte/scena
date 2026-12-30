import Foundation

/// A localized poster often has no exact title match in IMDb's English suggestions.
/// Read only the public title schema for that same Netflix ID, without the WebKit session.
public struct NetflixPosterMetadata: Sendable {
    public let title: String
    public let year: Int?
    public let type: String?
    public let cast: [String]

    public init(title: String, year: Int?, type: String?, cast: [String] = []) {
        self.title = title
        self.year = year
        self.type = type
        self.cast = cast
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    private static func matches(_ url: URL?, id: String) -> Bool {
        guard let url, url.scheme == "https", url.host == "www.netflix.com",
              url.port == nil || url.port == 443 else { return false }
        return url.pathComponents.suffix(2) == ["title", id]
    }

    public static func fetch(id: String) async -> NetflixPosterMetadata? {
        guard (1...20).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
              let url = URL(string: "https://www.netflix.com/title/\(id)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            let limit = 4_000_000
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= limit, matches(http.url, id: id) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            try Task.checkCancellation()
            return parse(String(decoding: data, as: UTF8.self), id: id)
        } catch {
            return nil
        }
    }

    static func parse(_ html: String, id: String) -> NetflixPosterMetadata? {
        let script = #/<script\b[^>]*\btype\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>/#
            .ignoresCase().dotMatchesNewlines()
        for match in html.matches(of: script).prefix(8) {
            guard let item = try? JSONSerialization.jsonObject(with: Data(match.1.utf8)) as? [String: Any],
                  let rawURL = item["url"] as? String, matches(URL(string: rawURL), id: id),
                  let kind = item["@type"] as? String, kind == "Movie" || kind == "TVSeries",
                  let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (1...256).contains(name.count) else { continue }
            let people = (item["actors"] ?? item["actor"]) as? [[String: Any]] ?? []
            let cast = people.prefix(20).compactMap { $0["name"] as? String }
            // dateCreated can refer to Netflix acquisition. The film's display year is
            // separate. Series years often belong to the latest season, so omit those.
            let release = #/<ul\b[^>]*>\s*<li\b[^>]*>\s*((?:19|20)\d{2})\s*</li>/#
            let year = kind == "Movie" ? html.firstMatch(of: release).flatMap { Int($0.1) } : nil
            return NetflixPosterMetadata(title: name, year: year, type: kind == "Movie" ? "movie" : "tv", cast: cast)
        }
        return nil
    }
}
