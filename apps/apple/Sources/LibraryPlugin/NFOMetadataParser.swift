import Foundation
import RatingsCore

public enum NFORootKind: String, Codable, Sendable, Equatable {
    case movie
    case tvshow
    case episodedetails
}

public struct NFORatingEntry: Codable, Sendable, Equatable {
    public let source: String
    public let value: Double
    public let votes: Int?
    public let isDefault: Bool

    public init(source: String, value: Double, votes: Int? = nil, isDefault: Bool = false) {
        self.source = source
        self.value = value
        self.votes = votes
        self.isDefault = isDefault
    }
}

public struct NFOCastMember: Codable, Sendable, Equatable {
    public let name: String
    public let role: String?

    public init(name: String, role: String? = nil) {
        self.name = name
        self.role = role
    }
}

public struct NFOMetadata: Codable, Sendable, Equatable {
    public let rootKind: NFORootKind
    public let title: String?
    public let originalTitle: String?
    public let year: Int?
    public let plot: String?
    public let legacyRating: Double?
    public let ratings: [NFORatingEntry]
    public let imdbID: String?
    public let tmdbID: Int?
    public let doubanID: String?
    public let genres: [String]
    public let cast: [NFOCastMember]
    public let season: Int?
    public let episode: Int?
    public let runtimeMinutes: Int?
    public let thumbURLs: [URL]
    public let fanartURLs: [URL]

    public func mergingShowDefaults(from show: NFOMetadata) -> NFOMetadata {
        NFOMetadata(
            rootKind: rootKind,
            title: title ?? show.title,
            originalTitle: originalTitle ?? show.originalTitle,
            year: year ?? show.year,
            plot: plot ?? show.plot,
            legacyRating: legacyRating ?? show.legacyRating,
            ratings: ratings.isEmpty ? show.ratings : ratings,
            imdbID: imdbID ?? show.imdbID,
            tmdbID: tmdbID ?? show.tmdbID,
            doubanID: doubanID ?? show.doubanID,
            genres: genres.isEmpty ? show.genres : genres,
            cast: cast.isEmpty ? show.cast : cast,
            season: season,
            episode: episode,
            runtimeMinutes: runtimeMinutes ?? show.runtimeMinutes,
            thumbURLs: thumbURLs.isEmpty ? show.thumbURLs : thumbURLs,
            fanartURLs: fanartURLs.isEmpty ? show.fanartURLs : fanartURLs
        )
    }
}

public enum NFOParserError: Error, LocalizedError, Equatable, Sendable {
    case payloadTooLarge(Int)
    case forbiddenXMLDirective
    case malformedXML(String)
    case unsupportedRoot(String)

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge(let count):
            return "NFO file exceeds the 2 MB safety limit (\(count) bytes)."
        case .forbiddenXMLDirective:
            return "NFO XML contains forbidden DOCTYPE or ENTITY declarations."
        case .malformedXML(let detail):
            return "Failed to parse NFO XML: \(detail)."
        case .unsupportedRoot(let root):
            return "Unsupported NFO root element: <\(root)>."
        }
    }
}

/// XXE-hardened Kodi/Emby `.nfo` XML parser supporting `<movie>`, `<tvshow>`, and `<episodedetails>`.
public enum NFOMetadataParser {
    public static let maxNFOBytes = 2 * 1024 * 1024
    public static let maxCastCount = 30

    public static func parse(data: Data) throws -> NFOMetadata {
        guard data.count <= maxNFOBytes else {
            throw NFOParserError.payloadTooLarge(data.count)
        }
        if let bridge = ScenaCoreBridge.shared {
            let res: [String: Any]
            do {
                res = try bridge.dispatch(
                    op: "media.parse_nfo",
                    payload: ["dataBase64": data.base64EncodedString()]
                )
            } catch let err as ScenaCoreError {
                switch err.code {
                case "payloadTooLarge":
                    throw NFOParserError.payloadTooLarge(data.count)
                case "forbiddenXMLDirective":
                    throw NFOParserError.forbiddenXMLDirective
                case "unsupportedRoot":
                    throw NFOParserError.unsupportedRoot(extractTagName(from: err.message) ?? "none")
                default:
                    throw NFOParserError.malformedXML(err.message)
                }
            }
            let jsonData = try JSONSerialization.data(withJSONObject: res, options: [])
            do {
                return try JSONDecoder().decode(NFOMetadata.self, from: jsonData)
            } catch {
                throw NFOParserError.malformedXML(error.localizedDescription)
            }
        }
        return try parseFallback(data: data)
    }

    private static func extractTagName(from message: String) -> String? {
        guard let open = message.firstIndex(of: "<"),
              let close = message[message.index(after: open)...].firstIndex(of: ">") else {
            return nil
        }
        return String(message[message.index(after: open)..<close])
    }

    private static func parseFallback(data: Data) throws -> NFOMetadata {
        guard data.count <= maxNFOBytes else {
            throw NFOParserError.payloadTooLarge(data.count)
        }
        try rejectForbiddenXMLDirectives(in: data)

        let delegate = NFOXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = delegate.parseErrorMessage ?? parser.parserError?.localizedDescription ?? "unknown XML error"
            throw NFOParserError.malformedXML(reason)
        }
        return try delegate.buildMetadata()
    }

    public static func parseFile(at fileURL: URL, libraryRoot: URL) throws -> NFOMetadata? {
        guard let safeURL = SidecarArtworkResolver.canonicalContainedFile(fileURL, inside: libraryRoot) else {
            return nil
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: safeURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxNFOBytes else {
            throw NFOParserError.payloadTooLarge(size)
        }
        let data = try Data(contentsOf: safeURL)
        return try parse(data: data)
    }

    /// Looks up `.nfo` metadata following Kodi/Emby precedence, strictly contained inside `libraryRoot`.
    /// Returns both optional episode/movie metadata and optional show-level `tvshow.nfo` metadata.
    public static func lookupNFO(
        for mediaURL: URL,
        kind: MediaItemKind,
        libraryRoot: URL
    ) -> (item: NFOMetadata?, show: NFOMetadata?) {
        let dir = mediaURL.deletingLastPathComponent()
        let stem = mediaURL.deletingPathExtension().lastPathComponent
        let stemNFO = dir.appendingPathComponent("\(stem).nfo")
        let itemDirect = (try? parseFile(at: stemNFO, libraryRoot: libraryRoot)) ?? nil

        switch kind {
        case .movie:
            if let itemDirect { return (itemDirect, nil) }
            let movieNFO = dir.appendingPathComponent("movie.nfo")
            let fallback = (try? parseFile(at: movieNFO, libraryRoot: libraryRoot)) ?? nil
            return (fallback, nil)

        case .episode:
            let sameDirShow = (try? parseFile(at: dir.appendingPathComponent("tvshow.nfo"), libraryRoot: libraryRoot)) ?? nil
            let parentDir = dir.deletingLastPathComponent()
            let parentShow = sameDirShow ?? ((try? parseFile(at: parentDir.appendingPathComponent("tvshow.nfo"), libraryRoot: libraryRoot)) ?? nil)
            return (itemDirect, parentShow)

        case .audio, .unknown:
            return (itemDirect, nil)
        }
    }

    // Mirrors PodcastFeedParser.rejectForbiddenXMLDirectives across UTF-8, UTF-16 LE/BE, and Latin-1.
    static func rejectForbiddenXMLDirectives(in data: Data) throws {
        for lowered in decodedDirectiveCandidates(from: data) {
            if lowered.contains("<!doctype") || lowered.contains("<!entity") {
                throw NFOParserError.forbiddenXMLDirective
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
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            results.append(latin1.lowercased())
        }
        return results
    }
}

private final class NFOXMLDelegate: NSObject, XMLParserDelegate {
    var parseErrorMessage: String?

    private var elementStack: [String] = []
    private var rootName: String?
    private var textBuffer = ""

    private var title: String?
    private var originalTitle: String?
    private var year: Int?
    private var fallbackDateYear: Int?
    private var plot: String?
    private var outline: String?
    private var legacyRating: Double?
    private var ratings: [NFORatingEntry] = []
    private var imdbID: String?
    private var tmdbID: Int?
    private var doubanID: String?
    private var genres: [String] = []
    private var cast: [NFOCastMember] = []
    private var season: Int?
    private var episode: Int?
    private var runtimeMinutes: Int?
    private var thumbURLs: [URL] = []
    private var fanartURLs: [URL] = []

    // Current compound element buffers
    private var currentRatingName: String?
    private var currentRatingDefault = false
    private var currentRatingValue: Double?
    private var currentRatingVotes: Int?
    private var currentUniqueIDType: String?
    private var currentActorName: String?
    private var currentActorRole: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if elementStack.isEmpty {
            rootName = lower
        }
        elementStack.append(lower)
        textBuffer = ""

        if lower == "rating" && parentElement == "ratings" {
            currentRatingName = attributeDict["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            currentRatingDefault = attributeDict["default"]?.lowercased() == "true"
            currentRatingValue = nil
            currentRatingVotes = nil
        } else if lower == "uniqueid" && elementStack.count == 2 {
            currentUniqueIDType = attributeDict["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        } else if lower == "actor" && elementStack.count == 2 {
            currentActorName = nil
            currentActorRole = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let lower = elementName.lowercased()
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let depth = elementStack.count
        let parent = parentElement

        if depth == 2 {
            handleTopLevelField(lower, value: trimmed)
            if lower == "uniqueid" {
                currentUniqueIDType = nil
            }
        } else if depth == 3 && parent == "actor" {
            if lower == "name", !trimmed.isEmpty { currentActorName = trimmed }
            if lower == "role", !trimmed.isEmpty { currentActorRole = trimmed }
        } else if depth == 3 && parent == "fanart" && lower == "thumb" {
            if let url = MediaIdentityNormalizer.validatedHTTPSURL(trimmed) {
                fanartURLs.append(url)
            }
        } else if depth == 3 && parent == "ratings" && lower == "rating" {
            if let name = currentRatingName, !name.isEmpty,
               let val = currentRatingValue, (0...10).contains(val) {
                ratings.append(NFORatingEntry(source: name, value: val, votes: currentRatingVotes, isDefault: currentRatingDefault))
            }
            currentRatingName = nil
            currentRatingValue = nil
            currentRatingVotes = nil
            currentRatingDefault = false
        } else if depth == 4 && parent == "rating" {
            if lower == "value", let val = Double(trimmed), val.isFinite {
                currentRatingValue = val
            } else if lower == "votes" {
                currentRatingVotes = parseVotes(trimmed)
            }
        }

        if depth == 2 && lower == "actor",
           cast.count < NFOMetadataParser.maxCastCount,
           let name = currentActorName, !name.isEmpty {
            cast.append(NFOCastMember(name: name, role: currentActorRole))
        }

        if !elementStack.isEmpty { elementStack.removeLast() }
        textBuffer = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        parseErrorMessage = parseError.localizedDescription
    }

    func buildMetadata() throws -> NFOMetadata {
        guard let rootName, let rootKind = NFORootKind(rawValue: rootName) else {
            throw NFOParserError.unsupportedRoot(rootName ?? "none")
        }
        let resolvedPlot = plot ?? outline
        return NFOMetadata(
            rootKind: rootKind,
            title: title,
            originalTitle: originalTitle,
            year: year ?? fallbackDateYear,
            plot: resolvedPlot,
            legacyRating: legacyRating,
            ratings: ratings,
            imdbID: imdbID,
            tmdbID: tmdbID,
            doubanID: doubanID,
            genres: genres,
            cast: cast,
            season: season,
            episode: episode,
            runtimeMinutes: runtimeMinutes,
            thumbURLs: thumbURLs,
            fanartURLs: fanartURLs
        )
    }

    private var parentElement: String? {
        guard elementStack.count >= 2 else { return nil }
        return elementStack[elementStack.count - 2]
    }

    private func handleTopLevelField(_ tag: String, value: String) {
        guard !value.isEmpty else { return }
        switch tag {
        case "title":
            if title == nil { title = value }
        case "originaltitle":
            if originalTitle == nil { originalTitle = value }
        case "year":
            if let y = Int(value), (1888...2200).contains(y) { year = y }
        case "premiered", "aired", "releasedate":
            if fallbackDateYear == nil, value.count >= 4, let y = Int(value.prefix(4)), (1888...2200).contains(y) {
                fallbackDateYear = y
            }
        case "plot":
            if plot == nil { plot = value }
        case "outline":
            if outline == nil { outline = value }
        case "rating":
            if let val = Double(value), val.isFinite, (0...10).contains(val) { legacyRating = val }
        case "uniqueid":
            switch currentUniqueIDType {
            case "imdb":
                if imdbID == nil { imdbID = MediaIdentityNormalizer.extractIMDbID(from: value) }
            case "tmdb":
                if tmdbID == nil { tmdbID = Int(value) }
            case "douban":
                if doubanID == nil { doubanID = MediaIdentityNormalizer.extractDoubanID(from: value) }
            default:
                break
            }
            currentUniqueIDType = nil
        case "id":
            if imdbID == nil { imdbID = MediaIdentityNormalizer.extractIMDbID(from: value) }
        case "genre":
            if !genres.contains(value) { genres.append(value) }
        case "season":
            if let s = Int(value), (0...99).contains(s) { season = s }
        case "episode":
            if let e = Int(value), (0...9999).contains(e) { episode = e }
        case "runtime":
            let digits = value.prefix { $0.isNumber }
            if let r = Int(digits), r > 0, r < 2000 { runtimeMinutes = r }
        case "thumb":
            if let url = MediaIdentityNormalizer.validatedHTTPSURL(value) {
                thumbURLs.append(url)
            }
        default:
            break
        }
    }

    private func parseVotes(_ raw: String) -> Int? {
        let cleaned = raw.replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard let v = Int(cleaned), v >= 0 else { return nil }
        return v
    }
}
