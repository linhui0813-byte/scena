import Foundation

/// Cleanup, release-tag extraction, year-as-title guards, and Chinese numeral helpers
/// shared by `MediaFilenameParser`.
enum MediaFilenameCleanup {
    static let minValidYear = 1888

    private static let leadingBracketRegex = try! NSRegularExpression(
        pattern: #"^(?:\s*(?:\[[^\]]{1,40}\]|【[^】]{1,40}】))+\s*"#
    )
    private static let trailingBracketRegex = try! NSRegularExpression(
        pattern: #"(?:\s*(?:\[[^\]]{1,40}\]|【[^】]{1,40}】))+\s*$"#
    )
    private static let parenYearRegex = try! NSRegularExpression(pattern: #"\((\d{4})\)"#)
    private static let yearTokenRegex = try! NSRegularExpression(pattern: #"(?:^|[\s._\-])(\d{4})(?=$|[\s._\-\)])"#)
    private static let releaseTagBoundaryRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[\s._\-\(\[])(2160p|4k|uhd|1080p|1080i|720p|480p|576p|bluray|blu-ray|bdrip|brrip|remux|web-?dl|webrip|hdtv|dvdrip|dvdscr|cam|tc|ts|hdcam|x264|x265|h\.?264|h\.?265|hevc|avc|av1|vp9|xvid|10bit|8bit|hdr10\+?|hdr|dolby[\s._\-]?vision|dovi|hlg|dts-?hd|dts|truehd|atmos|eac3|ddp\s*5\.1|dd5\.1|ac3|aac|flac|opus|mp3|proper|repack|extended|uncut|unrated|directors?\.cut|chs|cht|gb|big5|dual[\s._\-]?audio|multi|国语|粤语|中字|双语)(?=$|[\s._\-\]\)])"#
    )
    private static let trailingGroupRegex = try! NSRegularExpression(pattern: #"\s*-[A-Za-z0-9]{2,20}$"#)
    private static let seasonFolderRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:season[\s._\-]*(\d{1,2})|s(\d{1,2})|第\s*([0-9零〇一二三四五六七八九十百]{1,4})\s*季)$"#
    )

    static func extractTitleAndYear(from raw: String, maxYear: Int) -> (title: String, year: Int?) {
        let head = stripReleaseTail(raw)
        let nsRange = NSRange(head.startIndex..., in: head)

        // Prefer last parenthesized year: "2001 A Space Odyssey (1968)" or "1917 (2019)".
        if let lastParen = parenYearRegex.matches(in: head, range: nsRange).last,
           let y = intGroup(1, in: lastParen, text: head),
           (minValidYear...maxYear).contains(y),
           let range = Range(lastParen.range, in: head) {
            var withoutYear = head
            withoutYear.replaceSubrange(range, with: " ")
            let title = normalizeSeparators(withoutYear)
            if !title.isEmpty { return (title, y) }
        }

        // Otherwise keep the LAST valid year that leaves a non-empty title prefix.
        for match in yearTokenRegex.matches(in: head, range: nsRange).reversed() {
            guard let y = intGroup(1, in: match, text: head),
                  (minValidYear...maxYear).contains(y),
                  let gRange = Range(match.range(at: 1), in: head) else { continue }
            let prefix = normalizeSeparators(String(head[..<gRange.lowerBound]))
            if !prefix.isEmpty { return (prefix, y) }
        }
        return (normalizeSeparators(head), nil)
    }

    static func extractStandaloneYear(from raw: String, maxYear: Int) -> Int? {
        let nsRange = NSRange(raw.startIndex..., in: raw)
        for m in yearTokenRegex.matches(in: raw, range: nsRange) {
            if let y = intGroup(1, in: m, text: raw), (minValidYear...maxYear).contains(y) { return y }
        }
        return nil
    }

    static func isOnlyYear(_ text: String, maxYear: Int) -> Bool {
        text.count == 4 && (Int(text).map { (minValidYear...maxYear).contains($0) } ?? false)
    }

    static func stripReleaseTail(_ text: String) -> String {
        guard let m = firstMatch(releaseTagBoundaryRegex, in: text),
              let range = Range(m.range, in: text) else { return text }
        return String(text[..<range.lowerBound])
    }

    static func stripOuterBrackets(_ text: String) -> String {
        var result = leadingBracketRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )
        result = trailingBracketRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: ""
        )
        if firstMatch(releaseTagBoundaryRegex, in: result) != nil {
            result = trailingGroupRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: ""
            )
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeSeparators(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        let chars = Array(text)
        for i in chars.indices {
            let ch = chars[i]
            if ch == "_" {
                output.append(" ")
            } else if ch == "." {
                let prevIsDigit = i > 0 && chars[i - 1].isNumber
                let nextIsDigit = i + 1 < chars.count && chars[i + 1].isNumber
                output.append(prevIsDigit && nextIsDigit ? "." : " ")
            } else {
                output.append(ch)
            }
        }
        return output
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-–—_:·()[]【】 "))
    }

    static func extractSourceTags(from raw: String) -> [String] {
        let lower = raw.lowercased()
        let rules: [(String, [String])] = [
            ("4K", ["2160p", "4k", "uhd"]),
            ("1080p", ["1080p", "1080i"]),
            ("720p", ["720p"]),
            ("480p", ["480p"]),
            ("HDR", ["hdr10+", "hdr10", "hdr", "hlg"]),
            ("DV", ["dolby.vision", "dolby vision", "dolby_vision", "dovi", "dv"]),
            ("BluRay", ["bluray", "blu-ray", "bdrip", "brrip", "remux"]),
            ("WEB-DL", ["web-dl", "webdl"]),
            ("WEBRip", ["webrip"]),
            ("HDTV", ["hdtv"]),
            ("HEVC", ["hevc", "x265", "h.265", "h265"]),
            ("AVC", ["avc", "x264", "h.264", "h264"]),
            ("AV1", ["av1"]),
            ("Atmos", ["atmos"]),
            ("TrueHD", ["truehd"]),
            ("DTS-HD", ["dts-hd", "dtshd"])
        ]
        var tags: [String] = []
        for (label, needles) in rules where needles.contains(where: { matchesToken(needle: $0, in: lower) }) {
            tags.append(label)
        }
        return tags
    }

    static func parseSeasonFolder(_ name: String) -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = firstMatch(seasonFolderRegex, in: trimmed) else { return nil }
        if let s = intGroup(1, in: m, text: trimmed) { return s }
        if let s = intGroup(2, in: m, text: trimmed) { return s }
        if let sStr = stringGroup(3, in: m, text: trimmed) { return parseArabicOrChineseNumber(sStr) }
        return nil
    }

    static func parseArabicOrChineseNumber(_ raw: String) -> Int? {
        if let direct = Int(raw) { return direct }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var total = 0
        var current = 0
        for ch in raw {
            if let d = digits[ch] {
                current = d
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
            } else if ch == "百" {
                total += (current == 0 ? 1 : current) * 100
                current = 0
            } else {
                return nil
            }
        }
        let result = total + current
        return result > 0 ? result : nil
    }

    static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    static func stringGroup(_ index: Int, in match: NSTextCheckingResult, text: String) -> String? {
        guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return nil }
        return String(text[range])
    }

    static func intGroup(_ index: Int, in match: NSTextCheckingResult, text: String) -> Int? {
        stringGroup(index, in: match, text: text).flatMap(Int.init)
    }

    private static func matchesToken(needle: String, in haystack: String) -> Bool {
        var searchStart = haystack.startIndex
        while let found = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let beforeOK = found.lowerBound == haystack.startIndex
                || !(haystack[haystack.index(before: found.lowerBound)].isASCII && (haystack[haystack.index(before: found.lowerBound)].isLetter || haystack[haystack.index(before: found.lowerBound)].isNumber))
            let afterOK = found.upperBound == haystack.endIndex
                || !(haystack[found.upperBound].isASCII && (haystack[found.upperBound].isLetter || haystack[found.upperBound].isNumber))
            if beforeOK && afterOK { return true }
            searchStart = found.upperBound
        }
        return false
    }
}
