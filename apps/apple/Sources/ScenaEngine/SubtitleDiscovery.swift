import Foundation

public struct DiscoveredSubtitle: Equatable, Sendable, Identifiable {
    public var id: String { url.standardizedFileURL.path }
    public let url: URL
    public let format: SubtitleFormat
    public let tag: String?
    public let languageCode: String?
    public let displayName: String
    public let isExactStemMatch: Bool
    public let isFuzzyEpisodeMatch: Bool

    public init(
        url: URL,
        format: SubtitleFormat,
        tag: String?,
        languageCode: String?,
        displayName: String,
        isExactStemMatch: Bool,
        isFuzzyEpisodeMatch: Bool = false
    ) {
        self.url = url
        self.format = format
        self.tag = tag
        self.languageCode = languageCode
        self.displayName = displayName
        self.isExactStemMatch = isExactStemMatch
        self.isFuzzyEpisodeMatch = isFuzzyEpisodeMatch
    }
}

public enum SubtitleDiscovery {
    private static let qualifierTokens: Set<String> = [
        "forced", "sdh", "cc", "hi", "default", "full", "commentary"
    ]
    private static let subfolderNamesLowercased: Set<String> = ["subs", "subtitles"]

    /// Discovers local sibling and `Subs/` / `Subtitles/` sidecar files matching `<stem>.{ext}` or `<stem>.<tag>.{ext}`.
    public static func discover(
        for videoURL: URL,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [DiscoveredSubtitle] {
        guard videoURL.isFileURL else { return [] }
        let fm = FileManager.default
        let parentDir = videoURL.deletingLastPathComponent()
        let videoStem = videoURL.deletingPathExtension().lastPathComponent
        guard !videoStem.isEmpty else { return [] }

        var searchDirs: [URL] = [parentDir]
        if let siblingEntries = try? fm.contentsOfDirectory(
            at: parentDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in siblingEntries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true,
                      subfolderNamesLowercased.contains(entry.lastPathComponent.lowercased()) else {
                    continue
                }
                searchDirs.append(entry)
            }
        }

        let loweredStem = videoStem.lowercased()
        let videoEpisode = extractEpisodeKey(from: videoStem)
        var seenPaths = Set<String>()
        var matches: [DiscoveredSubtitle] = []

        for dir in searchDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for file in files {
                guard let format = SubtitleFormat.from(url: file) else { continue }
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey])
                if values?.isRegularFile == false { continue }
                let standardizedPath = file.standardizedFileURL.path
                guard seenPaths.insert(standardizedPath).inserted else { continue }

                let fileBase = file.deletingPathExtension().lastPathComponent
                let loweredBase = fileBase.lowercased()

                let isExact = (loweredBase == loweredStem)
                let hasTaggedPrefix = loweredBase.hasPrefix("\(loweredStem).")
                var isFuzzy = false
                var fuzzyTag: String?
                if !isExact && !hasTaggedPrefix,
                   let videoEpisode,
                   let subEpisode = extractEpisodeKey(from: fileBase),
                   subEpisode.token == videoEpisode.token,
                   !videoEpisode.prefix.isEmpty,
                   subEpisode.prefix == videoEpisode.prefix {
                    isFuzzy = true
                    fuzzyTag = subEpisode.trailingTag
                }
                guard isExact || hasTaggedPrefix || isFuzzy else { continue }

                let tag: String?
                if isExact {
                    tag = nil
                } else if hasTaggedPrefix {
                    tag = String(fileBase.dropFirst(videoStem.count + 1))
                } else {
                    tag = fuzzyTag
                }
                let inferred = inferMetadata(tag: tag, fileURL: file, format: format)
                matches.append(
                    DiscoveredSubtitle(
                        url: file,
                        format: format,
                        tag: tag,
                        languageCode: inferred.languageCode,
                        displayName: inferred.displayName,
                        isExactStemMatch: isExact,
                        isFuzzyEpisodeMatch: isFuzzy
                    )
                )
            }
        }

        return matches.sorted { lhs, rhs in
            if lhs.isFuzzyEpisodeMatch != rhs.isFuzzyEpisodeMatch {
                return !lhs.isFuzzyEpisodeMatch
            }
            let lhsRank = preferenceRank(for: lhs, preferredLanguages: preferredLanguages)
            let rhsRank = preferenceRank(for: rhs, preferredLanguages: preferredLanguages)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.isExactStemMatch != rhs.isExactStemMatch {
                return lhs.isExactStemMatch
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    /// Picks the best sidecar candidate for automatic loading when no embedded legible track is active.
    public static func autoLoadCandidate(
        from discovered: [DiscoveredSubtitle],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> DiscoveredSubtitle? {
        guard !discovered.isEmpty else { return nil }
        let sorted = discovered.sorted { lhs, rhs in
            if lhs.isFuzzyEpisodeMatch != rhs.isFuzzyEpisodeMatch {
                return !lhs.isFuzzyEpisodeMatch
            }
            let lhsRank = preferenceRank(for: lhs, preferredLanguages: preferredLanguages)
            let rhsRank = preferenceRank(for: rhs, preferredLanguages: preferredLanguages)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.isExactStemMatch != rhs.isExactStemMatch {
                return lhs.isExactStemMatch
            }
            return lhs.url.lastPathComponent.localizedCaseInsensitiveCompare(rhs.url.lastPathComponent) == .orderedAscending
        }
        return sorted.first
    }

    private struct EpisodeKey {
        let prefix: String
        let token: String
        let trailingTag: String?
    }

    private static let episodeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|[.\s_-])(S\d{1,3}E\d{1,3})(?:$|[.\s_-])"#,
        options: [.caseInsensitive]
    )

    private static func extractEpisodeKey(from stem: String) -> EpisodeKey? {
        guard let regex = episodeRegex else { return nil }
        let nsRange = NSRange(stem.startIndex..<stem.endIndex, in: stem)
        guard let match = regex.firstMatch(in: stem, options: [], range: nsRange),
              let tokenRange = Range(match.range(at: 1), in: stem) else {
            return nil
        }
        let rawPrefix = String(stem[..<tokenRange.lowerBound])
        let normalizedPrefix = rawPrefix
            .lowercased()
            .replacingOccurrences(of: #"[\s._-]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPrefix.isEmpty else { return nil }

        let token = String(stem[tokenRange]).uppercased()
        let rawSuffix = String(stem[tokenRange.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
        return EpisodeKey(
            prefix: normalizedPrefix,
            token: token,
            trailingTag: rawSuffix.isEmpty ? nil : rawSuffix
        )
    }

    public static func inferDisplayMetadata(for url: URL) -> (displayName: String, languageCode: String?) {
        let format = SubtitleFormat.from(url: url) ?? .srt
        let base = url.deletingPathExtension().lastPathComponent
        let segments = base.split(separator: ".").map(String.init)
        if segments.count >= 2 {
            let tail = segments.suffix(min(2, segments.count - 1)).joined(separator: ".")
            let inferred = inferMetadata(tag: tail, fileURL: url, format: format)
            if inferred.languageCode != nil {
                return inferred
            }
        }
        return (displayName: "\(base) (\(format.rawValue.uppercased()))", languageCode: nil)
    }

    private static func inferMetadata(
        tag: String?,
        fileURL: URL,
        format: SubtitleFormat
    ) -> (displayName: String, languageCode: String?) {
        let formatLabel = format.rawValue.uppercased()
        guard let tag, !tag.isEmpty else {
            return (
                displayName: "\(fileURL.deletingPathExtension().lastPathComponent) (\(formatLabel))",
                languageCode: nil
            )
        }
        let tokens = tag.split(separator: ".").map(String.init)
        var detectedLanguageCode: String?
        var qualifiers: [String] = []

        for token in tokens {
            let lowered = token.lowercased()
            if qualifierTokens.contains(lowered) {
                qualifiers.append(token.uppercased())
            } else if detectedLanguageCode == nil {
                if let normalized = TrackLanguageFormatter.normalizedLanguageTag(token) {
                    detectedLanguageCode = normalized
                }
            }
        }

        if let code = detectedLanguageCode {
            let langName = TrackLanguageFormatter.languageName(for: code) ?? code
            let qualifierSuffix = qualifiers.isEmpty ? "" : " · \(qualifiers.joined(separator: " "))"
            return (
                displayName: "\(langName)\(qualifierSuffix) (\(formatLabel))",
                languageCode: code
            )
        }

        return (
            displayName: "\(tag) (\(formatLabel))",
            languageCode: nil
        )
    }

    private static func preferenceRank(for item: DiscoveredSubtitle, preferredLanguages: [String]) -> Int {
        if let code = item.languageCode?.lowercased() {
            let baseCode = code.split(separator: "-").first.map(String.init) ?? code
            for (index, prefRaw) in preferredLanguages.enumerated() {
                let pref = prefRaw.lowercased()
                let prefBase = pref.split(separator: "-").first.map(String.init) ?? pref
                if pref == code || normalizedEquivalent(pref) == normalizedEquivalent(code) {
                    return index * 2
                }
                if prefBase == baseCode && !baseCode.isEmpty {
                    return index * 2 + 1
                }
            }
            return 100
        }
        if item.isFuzzyEpisodeMatch {
            return 200 + (item.languageCode == nil ? 50 : 0)
        }
        return item.isExactStemMatch ? 50 : 120
    }

    private static func normalizedEquivalent(_ tag: String) -> String {
        switch tag.lowercased() {
        case "zh-cn", "zh-sg", "zh-hans", "chs", "sc":
            return "zh-hans"
        case "zh-tw", "zh-hk", "zh-mo", "zh-hant", "cht", "tc":
            return "zh-hant"
        default:
            return tag.lowercased()
        }
    }
}
