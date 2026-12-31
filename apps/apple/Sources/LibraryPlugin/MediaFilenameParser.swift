import Foundation
import RatingsCore

public enum MediaItemKind: String, Codable, Sendable, Equatable {
    case movie
    case episode
    case audio
    case unknown
}

public struct ParsedMediaFilename: Sendable, Equatable {
    public let kind: MediaItemKind
    public let title: String
    public let year: Int?
    public let season: Int?
    public let episode: Int?
    public let episodeEnd: Int?
    public let episodeTitle: String?
    public let sourceTags: [String]

    public init(
        kind: MediaItemKind,
        title: String,
        year: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        episodeEnd: Int? = nil,
        episodeTitle: String? = nil,
        sourceTags: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.episodeEnd = episodeEnd
        self.episodeTitle = episodeTitle
        self.sourceTags = sourceTags
    }
}

/// Pure, deterministic, zero-I/O filename parser supporting Movies, TV episodes, CJK/bilingual
/// titles, Chinese numerals, parent-folder season inference, and release-tag stripping.
public enum MediaFilenameParser {
    public static let audioExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aiff", "m4b", "caf", "alac", "aac", "ogg", "opus"
    ]
    private static let sxxEyyRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[\s._\-\[\(【\p{Han}])S(\d{1,2})[\s._\-]?E(\d{1,3})(?:[\s._\-]?E(\d{1,3}))?(?=$|[\s._\-\]\)\】\p{Han}])"#
    )
    private static let nxnnRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[\s._\-\[\(【])(\d{1,2})x(\d{1,3})(?:[\s._\-]?x?(\d{1,3}))?(?=$|[\s._\-\]\)】])"#
    )
    private static let cjkSeasonEpRegex = try! NSRegularExpression(
        pattern: #"第\s*([0-9零〇一二三四五六七八九十百]{1,4})\s*季[\s._\-]*第\s*([0-9零〇一二三四五六七八九十百]{1,4})\s*[集话期]"#
    )
    private static let cjkEpOnlyRegex = try! NSRegularExpression(
        pattern: #"第\s*([0-9零〇一二三四五六七八九十百]{1,4})\s*[集话期]"#
    )
    private static let epTokenRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[\s._\-\[\(【\p{Han}])(?:EP\.?|E)(\d{1,3})(?:[\s._\-]?(?:EP\.?|E)(\d{1,3}))?(?=$|[\s._\-\]\)】\p{Han}])"#
    )
    private static let leadingEpNumberRegex = try! NSRegularExpression(
        pattern: #"^(\d{1,3})(?:[\s._\-]+(.*))?$"#
    )

    public static func parse(
        fileURL: URL,
        currentYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    ) -> ParsedMediaFilename {
        if let bridge = ScenaCoreBridge.shared {
            do {
                let res = try bridge.dispatch(
                    op: "media.parse_filename",
                    payload: ["path": fileURL.path, "currentYear": currentYear]
                )
                if let rawKind = res["kind"] as? String,
                   let kind = MediaItemKind(rawValue: rawKind),
                   let title = res["title"] as? String {
                    let year = (res["year"] as? NSNumber)?.intValue
                    let season = (res["season"] as? NSNumber)?.intValue
                    let episode = (res["episode"] as? NSNumber)?.intValue
                    let episodeEnd = (res["episodeEnd"] as? NSNumber)?.intValue
                    let episodeTitle = res["episodeTitle"] as? String
                    let sourceTags = (res["sourceTags"] as? [String]) ?? []
                    return ParsedMediaFilename(
                        kind: kind,
                        title: title,
                        year: year,
                        season: season,
                        episode: episode,
                        episodeEnd: episodeEnd,
                        episodeTitle: episodeTitle,
                        sourceTags: sourceTags
                    )
                }
            } catch {
                fputs("[MediaFilenameParser] media.parse_filename failed: \(error.localizedDescription)\n", stderr)
            }
        }
        return parseFallback(fileURL: fileURL, currentYear: currentYear)
    }

    private static func parseFallback(
        fileURL: URL,
        currentYear: Int
    ) -> ParsedMediaFilename {
        let ext = fileURL.pathExtension.lowercased()
        let rawStem = fileURL.deletingPathExtension().lastPathComponent
        let maxYear = currentYear + 1

        if audioExtensions.contains(ext) {
            let cleaned = MediaFilenameCleanup.normalizeSeparators(rawStem)
            return ParsedMediaFilename(kind: .audio, title: cleaned.isEmpty ? rawStem : cleaned)
        }

        let parentName = fileURL.deletingLastPathComponent().lastPathComponent
        let grandParentName = fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let folderSeason = MediaFilenameCleanup.parseSeasonFolder(parentName)
        let sourceTags = MediaFilenameCleanup.extractSourceTags(from: rawStem)
        let stripped = MediaFilenameCleanup.stripOuterBrackets(rawStem)

        if let tv = matchSxxEyy(in: stripped, parentSeason: folderSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: sourceTags) { return tv }
        if let tv = matchNxNN(in: stripped, parentSeason: folderSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: sourceTags) { return tv }
        if let tv = matchCJK(in: stripped, parentSeason: folderSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: sourceTags) { return tv }
        if let tv = matchEP(in: stripped, parentSeason: folderSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: sourceTags) { return tv }
        if let folderSeason, let tv = matchFolderFallback(stem: stripped, season: folderSeason, showFolderName: grandParentName, maxYear: maxYear, tags: sourceTags) { return tv }

        let (movieTitle, movieYear) = MediaFilenameCleanup.extractTitleAndYear(from: stripped, maxYear: maxYear)
        let finalTitle = movieTitle.isEmpty ? MediaFilenameCleanup.normalizeSeparators(rawStem) : movieTitle
        return ParsedMediaFilename(kind: .movie, title: finalTitle.isEmpty ? rawStem : finalTitle, year: movieYear, sourceTags: sourceTags)
    }

    private static func matchSxxEyy(
        in text: String,
        parentSeason: Int?,
        parentName: String,
        grandParentName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename? {
        guard let m = MediaFilenameCleanup.firstMatch(sxxEyyRegex, in: text),
              let s = MediaFilenameCleanup.intGroup(1, in: m, text: text),
              let e = MediaFilenameCleanup.intGroup(2, in: m, text: text),
              (0...99).contains(s), (0...999).contains(e) else { return nil }
        let eEnd = MediaFilenameCleanup.intGroup(3, in: m, text: text).flatMap { $0 > e ? $0 : nil }
        return buildEpisode(text: text, matchRange: firstIndex(of: "s", in: m, text: text), season: s, episode: e, episodeEnd: eEnd, parentSeason: parentSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: tags)
    }

    private static func matchNxNN(
        in text: String,
        parentSeason: Int?,
        parentName: String,
        grandParentName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename? {
        guard let m = MediaFilenameCleanup.firstMatch(nxnnRegex, in: text),
              let s = MediaFilenameCleanup.intGroup(1, in: m, text: text),
              let e = MediaFilenameCleanup.intGroup(2, in: m, text: text),
              (1...99).contains(s), (0...999).contains(e),
              let g1 = Range(m.range(at: 1), in: text),
              let full = Range(m.range, in: text) else { return nil }
        let eEnd = MediaFilenameCleanup.intGroup(3, in: m, text: text).flatMap { $0 > e ? $0 : nil }
        return buildEpisode(text: text, matchRange: g1.lowerBound..<full.upperBound, season: s, episode: e, episodeEnd: eEnd, parentSeason: parentSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: tags)
    }

    private static func matchCJK(
        in text: String,
        parentSeason: Int?,
        parentName: String,
        grandParentName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename? {
        if let m = MediaFilenameCleanup.firstMatch(cjkSeasonEpRegex, in: text),
           let sStr = MediaFilenameCleanup.stringGroup(1, in: m, text: text),
           let eStr = MediaFilenameCleanup.stringGroup(2, in: m, text: text),
           let s = MediaFilenameCleanup.parseArabicOrChineseNumber(sStr),
           let e = MediaFilenameCleanup.parseArabicOrChineseNumber(eStr),
           let range = Range(m.range, in: text) {
            return buildEpisode(text: text, matchRange: range, season: s, episode: e, episodeEnd: nil, parentSeason: parentSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: tags)
        }
        if let m = MediaFilenameCleanup.firstMatch(cjkEpOnlyRegex, in: text),
           let eStr = MediaFilenameCleanup.stringGroup(1, in: m, text: text),
           let e = MediaFilenameCleanup.parseArabicOrChineseNumber(eStr),
           let range = Range(m.range, in: text) {
            return buildEpisode(text: text, matchRange: range, season: parentSeason ?? 1, episode: e, episodeEnd: nil, parentSeason: parentSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: tags)
        }
        return nil
    }

    private static func matchEP(
        in text: String,
        parentSeason: Int?,
        parentName: String,
        grandParentName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename? {
        for m in epTokenRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let full = Range(m.range, in: text),
                  let digits = Range(m.range(at: 1), in: text),
                  let e = Int(text[digits]), (0...999).contains(e) else { continue }
            let tokenStart = firstIndex(of: "e", in: m, text: text).lowerBound
            if tokenStart > text.startIndex {
                let prev = text[text.index(before: tokenStart)]
                if prev.isASCII && (prev.isLetter || prev.isNumber) { continue }
            }
            if full.upperBound < text.endIndex {
                let next = text[full.upperBound]
                if next.isASCII && (next.isLetter || next.isNumber) { continue }
            }
            let eEnd = MediaFilenameCleanup.intGroup(2, in: m, text: text).flatMap { $0 > e ? $0 : nil }
            return buildEpisode(text: text, matchRange: tokenStart..<full.upperBound, season: parentSeason ?? 1, episode: e, episodeEnd: eEnd, parentSeason: parentSeason, parentName: parentName, grandParentName: grandParentName, maxYear: maxYear, tags: tags)
        }
        return nil
    }

    private static func matchFolderFallback(
        stem: String,
        season: Int,
        showFolderName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename? {
        guard let m = MediaFilenameCleanup.firstMatch(leadingEpNumberRegex, in: stem),
              let eStr = MediaFilenameCleanup.stringGroup(1, in: m, text: stem),
              eStr.count <= 3,
              let e = Int(eStr), (0...999).contains(e) else { return nil }
        let rawEp = MediaFilenameCleanup.stringGroup(2, in: m, text: stem).map(MediaFilenameCleanup.stripReleaseTail)
        let epTitle = rawEp.map(MediaFilenameCleanup.normalizeSeparators).flatMap { $0.isEmpty ? nil : $0 }
        let (showTitle, showYear) = MediaFilenameCleanup.extractTitleAndYear(from: MediaFilenameCleanup.stripOuterBrackets(showFolderName), maxYear: maxYear)
        guard !showTitle.isEmpty else { return nil }
        return ParsedMediaFilename(kind: .episode, title: showTitle, year: showYear, season: season, episode: e, episodeEnd: nil, episodeTitle: epTitle, sourceTags: tags)
    }

    private static func buildEpisode(
        text: String,
        matchRange: Range<String.Index>,
        season: Int,
        episode: Int,
        episodeEnd: Int?,
        parentSeason: Int?,
        parentName: String,
        grandParentName: String,
        maxYear: Int,
        tags: [String]
    ) -> ParsedMediaFilename {
        let before = String(text[..<matchRange.lowerBound])
        let after = String(text[matchRange.upperBound...])
        var (showTitle, showYear) = MediaFilenameCleanup.extractTitleAndYear(from: before, maxYear: maxYear)
        let folderCandidate = parentSeason != nil ? grandParentName : parentName
        if showTitle.isEmpty {
            let (ft, fy) = MediaFilenameCleanup.extractTitleAndYear(from: MediaFilenameCleanup.stripOuterBrackets(folderCandidate), maxYear: maxYear)
            showTitle = ft
            if showYear == nil { showYear = fy }
        } else if showYear == nil {
            let (ft, fy) = MediaFilenameCleanup.extractTitleAndYear(from: MediaFilenameCleanup.stripOuterBrackets(folderCandidate), maxYear: maxYear)
            if ft.caseInsensitiveCompare(showTitle) == .orderedSame { showYear = fy }
        }
        if showYear == nil { showYear = MediaFilenameCleanup.extractStandaloneYear(from: after, maxYear: maxYear) }
        let tail = MediaFilenameCleanup.normalizeSeparators(MediaFilenameCleanup.stripReleaseTail(after))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-–—_:· "))
        let epTitle = (tail.isEmpty || MediaFilenameCleanup.isOnlyYear(tail, maxYear: maxYear)) ? nil : tail
        return ParsedMediaFilename(kind: .episode, title: showTitle.isEmpty ? "Unknown Show" : showTitle, year: showYear, season: season, episode: episode, episodeEnd: episodeEnd, episodeTitle: epTitle, sourceTags: tags)
    }

    private static func firstIndex(of letter: String, in match: NSTextCheckingResult, text: String) -> Range<String.Index> {
        let full = Range(match.range, in: text)!
        var idx = full.lowerBound
        while idx < full.upperBound {
            if text[idx].lowercased() == letter { return idx..<full.upperBound }
            idx = text.index(after: idx)
        }
        return full
    }
}
