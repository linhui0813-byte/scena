import Foundation
import RatingsCore

public enum PodcastFeedError: Error, LocalizedError, Equatable, Sendable {
    case invalidFeedURL(String)
    case insecureScheme(String)
    case payloadTooLarge(Int)
    case forbiddenXMLDirective
    case malformedXML(String)
    case missingChannel

    public var errorDescription: String? {
        switch self {
        case .invalidFeedURL(let raw):
            return "Invalid podcast feed URL: '\(raw)'."
        case .insecureScheme(let raw):
            return "Podcast feeds and media URLs must use https:// ('\(raw)')."
        case .payloadTooLarge(let size):
            return "Podcast feed exceeds the 5 MB limit (\(size) bytes)."
        case .forbiddenXMLDirective:
            return "Podcast XML contains forbidden DOCTYPE or ENTITY declarations."
        case .malformedXML(let detail):
            return "Failed to parse podcast XML: \(detail)."
        case .missingChannel:
            return "Podcast RSS feed is missing a <channel> element."
        }
    }
}

public enum PodcastFeedParser {
    public static let maxFeedBytes = 5 * 1024 * 1024

    /// Validates an HTTPS feed URL (rejects `http://`, `file://`, and empty hosts).
    public static func validatedHTTPSURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host,
              !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    /// Parses RSS 2.0 + `itunes:*` podcast feed XML with strict XXE protection and a 5 MB cap.
    /// Production feeds enforce HTTPS-only enclosure/artwork URLs; local fixture loading explicitly
    /// opts into `allowLocalFileURLs: true` for deterministic offline testing.
    public static func parse(
        data: Data,
        feedURL: String,
        allowLocalFileURLs: Bool = false
    ) throws -> PodcastShow {
        guard data.count <= maxFeedBytes else {
            throw PodcastFeedError.payloadTooLarge(data.count)
        }
        if let bridge = ScenaCoreBridge.shared {
            let res: [String: Any]
            do {
                res = try bridge.dispatch(
                    op: "podcast.parse_feed",
                    payload: [
                        "dataBase64": data.base64EncodedString(),
                        "feedURL": feedURL,
                        "allowLocalFileURLs": allowLocalFileURLs
                    ]
                )
            } catch let err as ScenaCoreError {
                switch err.code {
                case "payloadTooLarge":
                    throw PodcastFeedError.payloadTooLarge(data.count)
                case "invalidFeedURL":
                    throw PodcastFeedError.invalidFeedURL(feedURL)
                case "insecureScheme":
                    throw PodcastFeedError.insecureScheme(feedURL)
                case "forbiddenXMLDirective":
                    throw PodcastFeedError.forbiddenXMLDirective
                case "missingChannel":
                    throw PodcastFeedError.missingChannel
                default:
                    throw PodcastFeedError.malformedXML(err.message)
                }
            }
            guard let id = res["id"] as? String,
                  let resolvedFeedURL = res["feedURL"] as? String,
                  let title = res["title"] as? String,
                  let rawEpisodes = res["episodes"] as? [[String: Any]] else {
                throw PodcastFeedError.malformedXML("Core returned invalid podcast show JSON.")
            }
            let episodes: [PodcastEpisode] = rawEpisodes.compactMap { ep in
                guard let epID = ep["id"] as? String,
                      let showID = ep["showID"] as? String,
                      let guid = ep["guid"] as? String,
                      let epTitle = ep["title"] as? String,
                      let audioURL = ep["audioURL"] as? String else {
                    return nil
                }
                let pubDate = (ep["pubDateEpoch"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                let duration = (ep["duration"] as? NSNumber)?.doubleValue
                return PodcastEpisode(
                    id: epID,
                    showID: showID,
                    guid: guid,
                    title: epTitle,
                    summary: (ep["summary"] as? String) ?? "",
                    pubDate: pubDate,
                    duration: duration,
                    audioURL: audioURL,
                    artworkURL: ep["artworkURL"] as? String,
                    showNotes: ep["showNotes"] as? String,
                    linkURL: ep["linkURL"] as? String
                )
            }
            return PodcastShow(
                id: id,
                feedURL: resolvedFeedURL,
                title: title,
                author: (res["author"] as? String) ?? "",
                summary: (res["summary"] as? String) ?? "",
                artworkURL: res["artworkURL"] as? String,
                websiteURL: res["websiteURL"] as? String,
                lastRefreshedAt: Date(),
                episodes: episodes
            )
        }
        return try parseFallback(data: data, feedURL: feedURL, allowLocalFileURLs: allowLocalFileURLs)
    }

    private static func parseFallback(
        data: Data,
        feedURL: String,
        allowLocalFileURLs: Bool
    ) throws -> PodcastShow {
        guard data.count <= maxFeedBytes else {
            throw PodcastFeedError.payloadTooLarge(data.count)
        }
        if allowLocalFileURLs {
            guard let url = URL(string: feedURL), url.scheme != nil else {
                throw PodcastFeedError.invalidFeedURL(feedURL)
            }
        } else {
            guard validatedHTTPSURL(feedURL) != nil else {
                throw PodcastFeedError.insecureScheme(feedURL)
            }
        }
        try rejectForbiddenXMLDirectives(in: data)

        let delegate = RSSXMLDelegate(feedURL: feedURL, allowLocalFileURLs: allowLocalFileURLs)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = delegate.parseErrorMessage ?? parser.parserError?.localizedDescription ?? "unknown XML error"
            throw PodcastFeedError.malformedXML(reason)
        }
        guard delegate.didSeeChannel else {
            throw PodcastFeedError.missingChannel
        }
        return delegate.buildShow()
    }

    /// Explicit local fixture loader permitting `file://` URLs strictly for offline tests and previews.
    public static func parseLocalFixture(fileURL: URL) throws -> PodcastShow {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxFeedBytes else {
            throw PodcastFeedError.payloadTooLarge(size)
        }
        let data = try Data(contentsOf: fileURL)
        return try parse(data: data, feedURL: fileURL.absoluteString, allowLocalFileURLs: true)
    }

    private static let dateFormatterLock = NSLock()
    private static let rfc2822Formatters: [DateFormatter] = {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        ]
        return formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
    }()
    private nonisolated(unsafe) static let isoFractionalFormatter: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso
    }()
    private nonisolated(unsafe) static let isoBasicFormatter: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso
    }()

    static func rejectForbiddenXMLDirectives(in data: Data) throws {
        // Inspect UTF-8, UTF-16 (BOM or NUL-padded), and ISO-Latin-1 lowering for DOCTYPE / ENTITY.
        let candidates = decodedDirectiveCandidates(from: data)
        for lowered in candidates {
            if lowered.contains("<!doctype") || lowered.contains("<!entity") {
                throw PodcastFeedError.forbiddenXMLDirective
            }
        }
    }

    private static func decodedDirectiveCandidates(from data: Data) -> [String] {
        var results: [String] = []
        let bytes = [UInt8](data.prefix(4))
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
            if let s = String(data: data, encoding: .utf16LittleEndian) {
                results.append(s.lowercased())
            }
            return results
        }
        if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
            if let s = String(data: data, encoding: .utf16BigEndian) {
                results.append(s.lowercased())
            }
            return results
        }
        if data.prefix(256).contains(0) {
            if let s = String(data: data, encoding: .utf16LittleEndian) {
                results.append(s.lowercased())
            }
            if let s = String(data: data, encoding: .utf16BigEndian) {
                results.append(s.lowercased())
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            results.append(utf8.lowercased())
        } else if let latin1 = String(data: data, encoding: .isoLatin1) {
            results.append(latin1.lowercased())
        }
        return results
    }

    public static func parseDuration(_ raw: String?) -> Double? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let direct = Double(trimmed), direct.isFinite, direct >= 0 {
            return direct
        }
        let parts = trimmed.split(separator: ":").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return nil
        }
        switch parts.count {
        case 1:
            return parts[0]
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return nil
        }
    }

    public static func parseRFC2822Date(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        dateFormatterLock.lock()
        defer { dateFormatterLock.unlock() }
        for formatter in rfc2822Formatters {
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        if let date = isoFractionalFormatter.date(from: trimmed) { return date }
        return isoBasicFormatter.date(from: trimmed)
    }

    private static let scriptStyleRegex = try? NSRegularExpression(
        pattern: "<(script|style)\\b[^>]*>[\\s\\S]*?</\\1>",
        options: [.caseInsensitive]
    )
    private static let breakTagRegex = try? NSRegularExpression(
        pattern: "<br\\s*/?>|</(?:p|div|li|h[1-6]|tr)>",
        options: [.caseInsensitive]
    )
    private static let listItemTagRegex = try? NSRegularExpression(
        pattern: "<li\\b[^>]*>",
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
    private static let numericEntityRegex = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);", options: [])
    private static let whitespaceRegex = try? NSRegularExpression(pattern: "\\s+", options: [])

    public static func stripHTML(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var output = removeScriptsAndTags(raw, preserveBreaks: false)
        output = decodeHTMLEntities(output)
        if let wsRegex = whitespaceRegex {
            output = wsRegex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: " "
            )
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func stripHTMLPreservingParagraphs(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var output = removeScriptsAndTags(raw, preserveBreaks: true)
        output = decodeHTMLEntities(output)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = output.components(separatedBy: "\n").map { line -> String in
            let collapsed = line.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
            return collapsed.trimmingCharacters(in: .whitespaces)
        }
        var result: [String] = []
        var emptyStreak = 0
        for line in lines {
            if line.isEmpty {
                emptyStreak += 1
                if !result.isEmpty && emptyStreak <= 1 {
                    result.append("")
                }
            } else {
                emptyStreak = 0
                result.append(line)
            }
        }
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removeScriptsAndTags(_ raw: String, preserveBreaks: Bool) -> String {
        var output = raw
        if let scriptStyleRegex {
            output = scriptStyleRegex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: ""
            )
        }
        if preserveBreaks {
            if let listItemTagRegex {
                output = listItemTagRegex.stringByReplacingMatches(
                    in: output,
                    range: NSRange(output.startIndex..., in: output),
                    withTemplate: "• "
                )
            }
            if let breakTagRegex {
                output = breakTagRegex.stringByReplacingMatches(
                    in: output,
                    range: NSRange(output.startIndex..., in: output),
                    withTemplate: "\n"
                )
            }
        }
        if let htmlTagRegex {
            output = htmlTagRegex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: preserveBreaks ? "" : " "
            )
        }
        return output
    }

    private static func decodeHTMLEntities(_ raw: String) -> String {
        var output = raw
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
        if let numericEntityRegex {
            let matches = numericEntityRegex.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: output),
                      let codeRange = Range(match.range(at: 1), in: output) else { continue }
                let token = String(output[codeRange])
                let scalarValue: UInt32?
                if token.lowercased().hasPrefix("x") {
                    scalarValue = UInt32(token.dropFirst(), radix: 16)
                } else {
                    scalarValue = UInt32(token, radix: 10)
                }
                if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                    output.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
        }
        return output.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func allowedMediaURL(_ raw: String?, allowLocalFileURLs: Bool) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let https = validatedHTTPSURL(trimmed) {
            return https.absoluteString
        }
        if allowLocalFileURLs, let url = URL(string: trimmed), url.isFileURL {
            return url.absoluteString
        }
        return nil
    }

    private final class RSSXMLDelegate: NSObject, XMLParserDelegate {
        struct DraftEpisode {
            var guid: String = ""
            var title: String = ""
            var summary: String = ""
            var contentEncoded: String = ""
            var pubDateRaw: String = ""
            var durationRaw: String = ""
            var audioURL: String = ""
            var artworkURL: String?
            var linkURL: String?
        }

        let feedURL: String
        let allowLocalFileURLs: Bool
        var didSeeChannel = false
        var parseErrorMessage: String?

        private var showTitle = ""
        private var showAuthor = ""
        private var showSummary = ""
        private var showArtworkURL: String?
        private var showWebsiteURL: String?
        private var episodes: [DraftEpisode] = []

        private var inChannel = false
        private var inItem = false
        private var inImage = false
        private var currentItem = DraftEpisode()
        private var currentText = ""

        init(feedURL: String, allowLocalFileURLs: Bool) {
            self.feedURL = feedURL
            self.allowLocalFileURLs = allowLocalFileURLs
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.lowercased()
            currentText = ""

            if name == "channel" {
                didSeeChannel = true
                inChannel = true
                return
            }
            guard inChannel else { return }

            if name == "item" {
                inItem = true
                currentItem = DraftEpisode()
                return
            }

            if inItem {
                if name == "enclosure" {
                    if let url = attributeDict["url"],
                       let validated = PodcastFeedParser.allowedMediaURL(url, allowLocalFileURLs: allowLocalFileURLs) {
                        currentItem.audioURL = validated
                    }
                } else if name == "itunes:image" {
                    if let href = attributeDict["href"],
                       let validated = PodcastFeedParser.allowedMediaURL(href, allowLocalFileURLs: allowLocalFileURLs) {
                        currentItem.artworkURL = validated
                    }
                }
            } else {
                if name == "image" {
                    inImage = true
                } else if name == "itunes:image" {
                    if let href = attributeDict["href"],
                       let validated = PodcastFeedParser.allowedMediaURL(href, allowLocalFileURLs: allowLocalFileURLs) {
                        showArtworkURL = validated
                    }
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText.append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let str = String(data: CDATABlock, encoding: .utf8) {
                currentText.append(str)
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let name = elementName.lowercased()
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

            if name == "item" && inItem {
                if !currentItem.audioURL.isEmpty {
                    episodes.append(currentItem)
                }
                inItem = false
                currentItem = DraftEpisode()
                currentText = ""
                return
            }

            if name == "channel" {
                inChannel = false
                currentText = ""
                return
            }

            guard inChannel else {
                currentText = ""
                return
            }

            if inItem {
                switch name {
                case "guid":
                    if !trimmed.isEmpty { currentItem.guid = trimmed }
                case "title":
                    if !trimmed.isEmpty { currentItem.title = trimmed }
                case "description", "itunes:summary":
                    if !trimmed.isEmpty && currentItem.summary.isEmpty {
                        currentItem.summary = trimmed
                    }
                case "content:encoded":
                    if !trimmed.isEmpty { currentItem.contentEncoded = trimmed }
                case "pubdate":
                    if !trimmed.isEmpty { currentItem.pubDateRaw = trimmed }
                case "itunes:duration":
                    if !trimmed.isEmpty { currentItem.durationRaw = trimmed }
                case "link":
                    if currentItem.linkURL == nil,
                       let validated = PodcastFeedParser.allowedMediaURL(trimmed, allowLocalFileURLs: allowLocalFileURLs) {
                        currentItem.linkURL = validated
                    }
                default:
                    break
                }
            } else if inImage {
                if name == "url", showArtworkURL == nil,
                   let validated = PodcastFeedParser.allowedMediaURL(trimmed, allowLocalFileURLs: allowLocalFileURLs) {
                    showArtworkURL = validated
                } else if name == "image" {
                    inImage = false
                }
            } else {
                switch name {
                case "title":
                    if showTitle.isEmpty && !trimmed.isEmpty { showTitle = trimmed }
                case "itunes:author", "author":
                    if showAuthor.isEmpty && !trimmed.isEmpty { showAuthor = trimmed }
                case "description", "itunes:summary":
                    if showSummary.isEmpty && !trimmed.isEmpty { showSummary = trimmed }
                case "link":
                    if showWebsiteURL == nil,
                       let validated = PodcastFeedParser.validatedHTTPSURL(trimmed)?.absoluteString {
                        showWebsiteURL = validated
                    }
                default:
                    break
                }
            }
            currentText = ""
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            parseErrorMessage = parseError.localizedDescription
        }

        func buildShow() -> PodcastShow {
            let showID = PodcastShow.makeID(feedURL: feedURL)
            let resolvedTitle = showTitle.isEmpty ? (URL(string: feedURL)?.host ?? "Podcast") : showTitle
            var seenGUIDs = Set<String>()
            var dedupedEpisodes: [PodcastEpisode] = []
            dedupedEpisodes.reserveCapacity(episodes.count)
            for draft in episodes {
                let guid = draft.guid.isEmpty ? draft.audioURL : draft.guid
                guard seenGUIDs.insert(guid).inserted else { continue }
                let compactSummary = PodcastFeedParser.stripHTML(draft.summary.isEmpty ? draft.contentEncoded : draft.summary)
                let cleanedSummaryNotes = PodcastFeedParser.stripHTMLPreservingParagraphs(draft.summary)
                let cleanedContentNotes = PodcastFeedParser.stripHTMLPreservingParagraphs(draft.contentEncoded)
                let richestNotes: String?
                if cleanedContentNotes.count >= cleanedSummaryNotes.count && !cleanedContentNotes.isEmpty {
                    richestNotes = cleanedContentNotes
                } else if !cleanedSummaryNotes.isEmpty {
                    richestNotes = cleanedSummaryNotes
                } else {
                    richestNotes = nil
                }
                dedupedEpisodes.append(
                    PodcastEpisode(
                        showID: showID,
                        guid: guid,
                        title: draft.title.isEmpty ? "Untitled Episode" : draft.title,
                        summary: compactSummary,
                        pubDate: PodcastFeedParser.parseRFC2822Date(draft.pubDateRaw),
                        duration: PodcastFeedParser.parseDuration(draft.durationRaw),
                        audioURL: draft.audioURL,
                        artworkURL: draft.artworkURL ?? showArtworkURL,
                        showNotes: richestNotes,
                        linkURL: draft.linkURL
                    )
                )
            }
            let builtEpisodes = dedupedEpisodes.sorted { lhs, rhs in
                switch (lhs.pubDate, rhs.pubDate) {
                case let (l?, r?): return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return false
                }
            }

            return PodcastShow(
                id: showID,
                feedURL: feedURL,
                title: resolvedTitle,
                author: showAuthor,
                summary: PodcastFeedParser.stripHTML(showSummary),
                artworkURL: showArtworkURL,
                websiteURL: showWebsiteURL,
                lastRefreshedAt: Date(),
                episodes: builtEpisodes
            )
        }
    }
}
