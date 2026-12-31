import Foundation
import RatingsCore

public struct ParsedWebChannelWatchItem: Equatable, Sendable {
    public let pluginID: String
    public let contentID: String
    public let canonicalURL: URL
    public let title: String
    public let subtitle: String?
    public let channelName: String
    public let artworkURL: String?
    public let artworkStrategy: String?

    public init(
        pluginID: String,
        contentID: String,
        canonicalURL: URL,
        title: String,
        subtitle: String? = nil,
        channelName: String,
        artworkURL: String?,
        artworkStrategy: String? = nil
    ) {
        self.pluginID = pluginID
        self.contentID = contentID
        self.canonicalURL = canonicalURL
        self.title = title
        self.subtitle = subtitle
        self.channelName = channelName
        self.artworkURL = artworkURL
        self.artworkStrategy = artworkStrategy
    }
}

/// Pure parser turning active `.webChannel` watch URLs + document metadata into canonical Recently Watched entries.
public enum WebChannelWatchURLParser {
    public static let maxPathLength = 1024
    private static let maxCachedRegexCount = 64
    private static let regexCacheLock = NSLock()
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]
    nonisolated(unsafe) private static var regexCacheOrder: [String] = []

    private static func compiledRegex(for pattern: String) -> NSRegularExpression? {
        regexCacheLock.lock()
        if let cached = regexCache[pattern] {
            regexCacheLock.unlock()
            return cached
        }
        regexCacheLock.unlock()

        guard !WebChannelDescriptor.hasCatastrophicQuantifier(pattern),
              let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        regexCacheLock.lock()
        regexCache[pattern] = regex
        regexCacheOrder.removeAll { $0 == pattern }
        regexCacheOrder.append(pattern)
        while regexCacheOrder.count > maxCachedRegexCount {
            let evicted = regexCacheOrder.removeFirst()
            regexCache.removeValue(forKey: evicted)
        }
        regexCacheLock.unlock()
        return regex
    }

    public static func matchesWatchURL(_ url: URL, descriptor: WebChannelDescriptor) -> Bool {
        parse(url: url, pageTitle: descriptor.name, ogImageURL: nil, descriptor: descriptor) != nil
    }

    private static let twitchNonChannelSegments: Set<String> = [
        "directory", "downloads", "jobs", "products", "search", "settings", "subscriptions",
        "inventory", "drops", "wallet", "turbo", "videos", "popout", "friends", "messages",
        "following", "browse", "login", "signup", "terms", "privacy", "security", "store",
        "teams", "moderator", "dashboard", "creatorcamp", "clip", "clips", "about", "press",
        "blog", "help", "support", "safety", "cookies", "payments", "prime"
    ]

    private static let soundcloudNonContentFirstSegments: Set<String> = [
        "discover", "you", "search", "settings", "pages", "charts", "stations", "upload", "stream",
        "feed", "messages", "notifications", "pro", "people", "tags", "popular", "jobs",
        "mobile", "apps", "terms-of-use", "imprint"
    ]

    private static func isNonContentRoute(host: String, lowerID: String, trimmedPath: String) -> Bool {
        let lowerPath = trimmedPath.lowercased()
        let parts = lowerPath.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return false }

        let isTwitch = lowerID == "com.scenaplayer.plugin.twitch"
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "twitch.tv")
        if isTwitch && host != "clips.twitch.tv" && parts.count == 1 {
            return twitchNonChannelSegments.contains(parts[0])
        }

        let isSoundCloud = lowerID == "com.scenaplayer.plugin.soundcloud"
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "soundcloud.com")
        if isSoundCloud && soundcloudNonContentFirstSegments.contains(parts[0]) {
            return true
        }
        return false
    }

    /// Declarative watch-route matcher driven strictly by `WebChannelWatchURLParser` + `descriptor.historyPatterns`.
    public static func pathMatchesAnyPattern(url: URL, descriptor: WebChannelDescriptor) -> Bool {
        if descriptor.resolvedCategory == .music || descriptor.resolvedCategory == .reading {
            return false
        }
        if matchesWatchURL(url, descriptor: descriptor) {
            return true
        }
        let path = url.path.lowercased()
        guard !path.isEmpty, path != "/" else { return false }
        let host = url.host?.lowercased() ?? ""
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if isNonContentRoute(host: host, lowerID: descriptor.id.lowercased(), trimmedPath: trimmed) {
            return false
        }
        return pathMatchesAnyPattern(path: path, patterns: descriptor.historyPatterns)
    }

    public static func parse(
        url: URL,
        pageTitle: String,
        ogImageURL: String?,
        descriptor: WebChannelDescriptor,
        subtitle: String? = nil,
        artworkStrategy: String? = nil
    ) -> ParsedWebChannelWatchItem? {
        if let bridge = ScenaCoreBridge.shared,
           let descData = try? JSONEncoder().encode(descriptor),
           let descObj = try? JSONSerialization.jsonObject(with: descData, options: []) as? [String: Any] {
            var payload: [String: Any] = [
                "url": url.absoluteString,
                "pageTitle": pageTitle,
                "descriptor": descObj
            ]
            if let ogImageURL { payload["ogImageURL"] = ogImageURL }
            if let subtitle { payload["subtitle"] = subtitle }
            if let artworkStrategy { payload["artworkStrategy"] = artworkStrategy }
            if let res = try? bridge.dispatch(op: "webchannel.parse_watch_url", payload: payload) {
                guard let item = res["item"] as? [String: Any],
                      let pluginID = item["pluginID"] as? String,
                      let contentID = item["contentID"] as? String,
                      let canonicalStr = item["canonicalURL"] as? String,
                      let canonicalURL = URL(string: canonicalStr),
                      let title = item["title"] as? String,
                      let channelName = item["channelName"] as? String else {
                    return nil
                }
                return ParsedWebChannelWatchItem(
                    pluginID: pluginID,
                    contentID: contentID,
                    canonicalURL: canonicalURL,
                    title: title,
                    subtitle: item["subtitle"] as? String,
                    channelName: channelName,
                    artworkURL: item["artworkURL"] as? String,
                    artworkStrategy: item["artworkStrategy"] as? String
                )
            }
        }
        return parseFallback(
            url: url,
            pageTitle: pageTitle,
            ogImageURL: ogImageURL,
            descriptor: descriptor,
            subtitle: subtitle,
            artworkStrategy: artworkStrategy
        )
    }

    private static func parseFallback(
        url: URL,
        pageTitle: String,
        ogImageURL: String?,
        descriptor: WebChannelDescriptor,
        subtitle: String? = nil,
        artworkStrategy: String? = nil
    ) -> ParsedWebChannelWatchItem? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let path = url.path
        let lowerID = descriptor.id.lowercased()

        // Built-in Netflix canonical parser: /watch/<id>
        if lowerID == WebChannelCatalog.netflixID || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "netflix.com") {
            let parts = path.split(separator: "/").map(String.init)
            if let idx = parts.firstIndex(where: { $0.lowercased() == "watch" }),
               idx + 1 < parts.count {
                let rawID = parts[idx + 1]
                guard !rawID.isEmpty, rawID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                    return nil
                }
                guard let canonical = URL(string: "https://\(host)/watch/\(rawID)") else { return nil }
                let cleanedTitle = cleanTitle(pageTitle, channelName: descriptor.name, extraSuffixes: ["Netflix"])
                return ParsedWebChannelWatchItem(
                    pluginID: descriptor.id,
                    contentID: rawID,
                    canonicalURL: canonical,
                    title: cleanedTitle,
                    subtitle: cleanSubtitle(subtitle, channelName: descriptor.name, title: cleanedTitle),
                    channelName: descriptor.name,
                    artworkURL: validatedHTTPSImageURL(ogImageURL),
                    artworkStrategy: artworkStrategy
                )
            }
            if lowerID == WebChannelCatalog.netflixID {
                return nil
            }
        }

        // Built-in Prime Video canonical parser: /detail/<id> or /gp/video/detail/<id>
        if lowerID == WebChannelCatalog.primeVideoID
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "primevideo.com") {
            let parts = path.split(separator: "/").map(String.init)
            if let idx = parts.firstIndex(where: { $0.lowercased() == "detail" }),
               idx + 1 < parts.count {
                let rawID = parts[idx + 1]
                guard !rawID.isEmpty,
                      rawID.lowercased() != "ref",
                      !rawID.lowercased().hasPrefix("ref="),
                      rawID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }) else {
                    return nil
                }
                let isGPVideo = idx >= 2 && parts[idx - 2].lowercased() == "gp" && parts[idx - 1].lowercased() == "video"
                let canonicalPath = isGPVideo ? "/gp/video/detail/\(rawID)" : "/detail/\(rawID)"
                guard let canonical = URL(string: "https://\(host)\(canonicalPath)") else { return nil }
                let cleanedTitle = cleanTitle(
                    pageTitle,
                    channelName: descriptor.name,
                    extraSuffixes: ["Prime Video", "Amazon Prime Video", "Amazon.com", "Amazon"]
                )
                return ParsedWebChannelWatchItem(
                    pluginID: descriptor.id,
                    contentID: rawID,
                    canonicalURL: canonical,
                    title: cleanedTitle,
                    subtitle: cleanSubtitle(subtitle, channelName: descriptor.name, title: cleanedTitle),
                    channelName: descriptor.name,
                    artworkURL: validatedHTTPSImageURL(ogImageURL),
                    artworkStrategy: artworkStrategy
                )
            }
            if lowerID == WebChannelCatalog.primeVideoID {
                return nil
            }
        }

        // Generic declarative `historyPatterns` matcher for 3rd-party `.webChannel` plugins.
        guard !descriptor.historyPatterns.isEmpty else { return nil }
        let urlComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)

        // Support SPA hash-fragment routing (e.g., NetEase music.163.com/#/song?id=186016).
        let hashRoute: (path: String, query: String?)? = (path.isEmpty || path == "/")
            ? extractHashRoute(from: urlComponents)
            : nil
        let effectivePath = hashRoute?.path ?? path
        let effectiveQuery: String? = hashRoute != nil ? hashRoute?.query : urlComponents?.percentEncodedQuery
        let usedHashRoute = hashRoute != nil
        let matchTarget = (effectiveQuery?.isEmpty == false) ? "\(effectivePath)?\(effectiveQuery!)" : effectivePath

        let parsedQueryItems: [URLQueryItem] = {
            guard let effectiveQuery, !effectiveQuery.isEmpty else { return [] }
            var qComps = URLComponents()
            qComps.percentEncodedQuery = effectiveQuery
            return qComps.queryItems ?? []
        }()
        func queryParam(_ key: String) -> String? {
            let lowerKey = key.lowercased()
            return parsedQueryItems.first(where: { $0.name.lowercased() == lowerKey })?.value
        }

        let isKindle = lowerID == "com.scenaplayer.plugin.kindle" || host.contains("read.amazon.")
        let kindleASIN: String? = {
            guard isKindle,
                  let rawASIN = queryParam("asin")?
                      .trimmingCharacters(in: .whitespacesAndNewlines)
                      .uppercased(),
                  rawASIN.count == 10,
                  rawASIN.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
                return nil
            }
            return rawASIN
        }()

        guard pathMatchesAnyPattern(path: effectivePath, patterns: descriptor.historyPatterns)
                || pathMatchesAnyPattern(path: matchTarget, patterns: descriptor.historyPatterns, regexOnly: true) else {
            return nil
        }

        let decodedPath = effectivePath.removingPercentEncoding ?? effectivePath
        let trimmedPath = decodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedPath.isEmpty || kindleASIN != nil else { return nil }
        if isNonContentRoute(host: host, lowerID: lowerID, trimmedPath: trimmedPath) {
            return nil
        }

        let trimmedCanonicalPath: String = {
            if effectivePath.isEmpty || effectivePath == "/" {
                return "/"
            }
            var stripped = effectivePath
            while stripped.hasSuffix("/") {
                stripped.removeLast()
            }
            return stripped.isEmpty ? "/" : stripped
        }()

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        if usedHashRoute {
            components.path = "/"
            components.fragment = trimmedCanonicalPath
        } else {
            components.path = trimmedCanonicalPath
        }

        var rawContentID = trimmedPath.replacingOccurrences(of: "/", with: "_")
        let isAudible = lowerID == "com.scenaplayer.plugin.audible"
            || host.split(separator: ".").contains("audible")
        let isNetease = lowerID == "com.scenaplayer.plugin.neteasemusic"
            || lowerID == "com.scenaplayer.plugin.netease-music"
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "music.163.com")
        let isAppleMusicOrPodcasts = lowerID == "com.scenaplayer.plugin.applemusic"
            || lowerID == "com.scenaplayer.plugin.apple-music"
            || lowerID == "com.scenaplayer.plugin.applepodcasts"
            || lowerID == "com.scenaplayer.plugin.apple-podcasts"
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "music.apple.com")
            || WebChannelNavigationPolicy.hostMatches(host: host, pattern: "podcasts.apple.com")

        func isSafeIDToken(_ value: String, maxLength: Int = Int.max) -> Bool {
            !value.isEmpty
                && value.count <= maxLength
                && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        }

        if trimmedPath.lowercased() == "watch",
           WebChannelNavigationPolicy.hostMatches(host: host, pattern: "youtube.com"),
           let videoID = queryParam("v"),
           isSafeIDToken(videoID) {
            components.queryItems = [URLQueryItem(name: "v", value: videoID)]
            rawContentID = "watch_\(videoID)"
        } else if trimmedPath.lowercased() == "playlist",
                  WebChannelNavigationPolicy.hostMatches(host: host, pattern: "youtube.com"),
                  let listID = queryParam("list"),
                  isSafeIDToken(listID) {
            components.queryItems = [URLQueryItem(name: "list", value: listID)]
            rawContentID = "playlist_\(listID)"
        } else if isAudible,
                  (trimmedPath.lowercased() == "webplayer" || trimmedPath.lowercased().hasSuffix("/webplayer")),
                  let asin = queryParam("asin")?
                      .trimmingCharacters(in: .whitespacesAndNewlines)
                      .uppercased(),
                  !asin.isEmpty,
                  asin.count <= 32,
                  asin.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            components.queryItems = [URLQueryItem(name: "asin", value: asin)]
            rawContentID = "\(rawContentID)_\(asin)"
        } else if isNetease,
                  let itemID = queryParam("id"),
                  isSafeIDToken(itemID, maxLength: 64) {
            if usedHashRoute {
                components.fragment = "\(trimmedCanonicalPath)?id=\(itemID)"
            } else {
                components.queryItems = [URLQueryItem(name: "id", value: itemID)]
            }
            rawContentID = "\(rawContentID)_\(itemID)"
        } else if isAppleMusicOrPodcasts,
                  let itemID = queryParam("i"),
                  isSafeIDToken(itemID, maxLength: 64) {
            components.queryItems = [URLQueryItem(name: "i", value: itemID)]
            rawContentID = "\(rawContentID)_\(itemID)"
        } else if let kindleASIN {
            components.queryItems = [URLQueryItem(name: "asin", value: kindleASIN)]
            rawContentID = trimmedPath.isEmpty ? "asin_\(kindleASIN)" : "\(rawContentID)_\(kindleASIN)"
        }

        guard let canonical = components.url else { return nil }
        let contentID = rawContentID.prefix(128)
        let cleanedTitle = cleanTitle(pageTitle, channelName: descriptor.name, extraSuffixes: commonSiteSuffixes)
        return ParsedWebChannelWatchItem(
            pluginID: descriptor.id,
            contentID: String(contentID),
            canonicalURL: canonical,
            title: cleanedTitle,
            subtitle: cleanSubtitle(subtitle, channelName: descriptor.name, title: cleanedTitle),
            channelName: descriptor.name,
            artworkURL: validatedHTTPSImageURL(ogImageURL),
            artworkStrategy: artworkStrategy
        )
    }

    private static func extractHashRoute(from components: URLComponents?) -> (path: String, query: String?)? {
        guard let rawFrag = components?.percentEncodedFragment?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawFrag.hasPrefix("/"),
              !rawFrag.contains("..") else {
            return nil
        }
        let decodedFrag = rawFrag.removingPercentEncoding ?? rawFrag
        if decodedFrag.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        let fragPathRaw: String
        let fragQuery: String?
        if let qIdx = rawFrag.firstIndex(of: "?") {
            fragPathRaw = String(rawFrag[..<qIdx])
            let rest = String(rawFrag[rawFrag.index(after: qIdx)...])
            fragQuery = rest.isEmpty ? nil : rest
        } else {
            fragPathRaw = rawFrag
            fragQuery = nil
        }
        let fragPath = fragPathRaw.removingPercentEncoding ?? fragPathRaw
        guard fragPath.hasPrefix("/"),
              !fragPath.contains(".."),
              fragPath.count <= maxPathLength else {
            return nil
        }
        return (fragPath, fragQuery)
    }

    private static func segmentPatternMatches(lowerPath: String, lowerPattern: String) -> Bool {
        guard !lowerPattern.isEmpty, !lowerPattern.contains("..") else { return false }
        let patEndsWithDelim = lowerPattern.hasSuffix("/")
            || lowerPattern.hasSuffix("_")
            || lowerPattern.hasSuffix("-")
        var searchStart = lowerPath.startIndex
        while searchStart < lowerPath.endIndex,
              let range = lowerPath.range(of: lowerPattern, range: searchStart..<lowerPath.endIndex) {
            if patEndsWithDelim {
                return true
            }
            if range.upperBound == lowerPath.endIndex {
                return true
            }
            let nextChar = lowerPath[range.upperBound]
            if nextChar == "/" || nextChar == "?" || nextChar == "#" || nextChar == "&" {
                return true
            }
            if lowerPattern == "/title/tt", nextChar.isASCII, nextChar.isNumber {
                return true
            }
            searchStart = lowerPath.index(after: range.lowerBound)
        }
        return false
    }

    public static func pathMatchesAnyPattern(path: String, patterns: [String], regexOnly: Bool = false) -> Bool {
        guard path.count <= maxPathLength else { return false }
        let lowerPath = path.lowercased()
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty, pattern.count <= WebChannelDescriptor.maxHistoryPatternLength else { continue }
            if pattern.hasPrefix("/") {
                if !regexOnly, segmentPatternMatches(lowerPath: lowerPath, lowerPattern: pattern.lowercased()) {
                    return true
                }
            } else if pattern.count <= WebChannelDescriptor.maxHistoryRegexLength,
                      let regex = compiledRegex(for: pattern) {
                let range = NSRange(path.startIndex..<path.endIndex, in: path)
                if regex.firstMatch(in: path, options: [], range: range) != nil {
                    return true
                }
            }
        }
        return false
    }

    private static let commonSiteSuffixes: [String] = [
        "YouTube Music", "YouTube", "bilibili", "哔哩哔哩", "iQIYI", "爱奇艺",
        "Tencent Video", "腾讯视频", "Youku", "优酷", "MangoTV", "芒果TV",
        "Twitch", "Spotify", "Apple TV+", "Apple TV", "Apple Music",
        "Disney+", "Hulu", "Max", "Crunchyroll", "Paramount+", "SoundCloud",
        "Douyin", "抖音", "Ximalaya", "喜马拉雅", "QQ Music", "QQ音乐",
        "NetEase Cloud Music", "网易云音乐"
    ]

    public static func cleanTitle(_ raw: String, channelName: String, extraSuffixes: [String]) -> String {
        var title = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        // Strip leading tab notification counters such as "(3) ".
        if let match = title.range(of: #"^\(\d+\)\s+"#, options: .regularExpression) {
            title = String(title[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let suffixes = ([channelName] + extraSuffixes).filter { !$0.isEmpty }
        var didStrip = true
        while didStrip {
            didStrip = false
            for suffix in suffixes {
                for separator in [" - ", " | ", " — ", " – ", " : ", " · "] {
                    let tail = separator + suffix
                    if title.lowercased().hasSuffix(tail.lowercased()) {
                        title = String(title.dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        didStrip = true
                    }
                }
            }
            for rawTail in ["_哔哩哔哩_bilibili", "-哔哩哔哩", "_bilibili"] {
                if title.lowercased().hasSuffix(rawTail.lowercased()) {
                    title = String(title.dropLast(rawTail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    didStrip = true
                }
            }
            if title.lowercased().hasPrefix("watch ") && title.count > 6 {
                title = String(title.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                didStrip = true
            }
            if title.lowercased().hasSuffix(": watch online") {
                title = String(title.dropLast(": watch online".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                didStrip = true
            }
        }
        if title.isEmpty || title.lowercased() == channelName.lowercased() {
            return channelName
        }
        return title
    }

    /// Formats episode/artist subtitle metadata cleanly with `channelName`, never duplicating `channelName`.
    public static func cleanSubtitle(_ raw: String?, channelName: String, title: String) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let cleanChannel = channelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty,
              collapsed.lowercased() != cleanChannel.lowercased(),
              collapsed.lowercased() != title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        let capped = String(collapsed.prefix(160))
        if cleanChannel.isEmpty || capped.localizedCaseInsensitiveContains(cleanChannel) {
            return capped
        }
        return "\(capped) · \(cleanChannel)"
    }

    public static func validatedHTTPSImageURL(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = WebChannelNavigationPolicy.validatedHTTPSURL(trimmed) else {
            return nil
        }
        return url.absoluteString
    }
}
