import Foundation

public enum TrackLanguageFormatter {
    private static let unknownCodes: Set<String> = [
        "", "und", "unk", "unknown", "mul", "zxx", "qaa"
    ]

    private static let languageAliases: [String: String] = [
        "chs": "zh-Hans",
        "sc": "zh-Hans",
        "hans": "zh-Hans",
        "gb": "zh-Hans",
        "zh-cn": "zh-Hans",
        "zh-sg": "zh-Hans",
        "zh-hans": "zh-Hans",
        "cht": "zh-Hant",
        "tc": "zh-Hant",
        "hant": "zh-Hant",
        "big5": "zh-Hant",
        "zh-tw": "zh-Hant",
        "zh-hk": "zh-Hant",
        "zh-mo": "zh-Hant",
        "zh-hant": "zh-Hant",
        "chi": "zh",
        "zho": "zh",
        "zh": "zh",
        "eng": "en",
        "en": "en",
        "jpn": "ja",
        "jp": "ja",
        "ja": "ja",
        "kor": "ko",
        "kr": "ko",
        "ko": "ko",
        "fra": "fr",
        "fre": "fr",
        "fr": "fr",
        "deu": "de",
        "ger": "de",
        "de": "de",
        "spa": "es",
        "es": "es",
        "ita": "it",
        "it": "it",
        "por": "pt",
        "pt": "pt",
        "rus": "ru",
        "ru": "ru"
    ]

    private static let codecLabels: [String: String] = [
        "avc1": "H.264",
        "avc3": "H.264",
        "h264": "H.264",
        "hvc1": "HEVC",
        "hev1": "HEVC",
        "hevc": "HEVC",
        "h265": "HEVC",
        "av01": "AV1",
        "av1": "AV1",
        "vp09": "VP9",
        "vp9": "VP9",
        "vp08": "VP8",
        "vp8": "VP8",
        "dvh1": "Dolby Vision",
        "dvhe": "Dolby Vision",
        "apch": "ProRes",
        "apcn": "ProRes",
        "apcs": "ProRes",
        "apco": "ProRes",
        "ap4h": "ProRes",
        "mp4a": "AAC",
        "aac": "AAC",
        "ac-3": "AC-3",
        "ac3": "AC-3",
        "ec-3": "E-AC-3",
        "eac3": "E-AC-3",
        "alac": "ALAC",
        "flac": "FLAC",
        "opus": "Opus",
        "mp3": "MP3",
        ".mp3": "MP3",
        "lpcm": "PCM",
        "tx3g": "Timed Text",
        "c608": "CEA-608",
        "c708": "CEA-708",
        "wvtt": "WebVTT"
    ]

    /// Maps aliases (`chs`, `cht`, `chi`, `zho`, `eng`, `jpn`, `kor`, ...) to canonical tags, or nil if unknown/`und`.
    public static func normalizedLanguageTag(_ rawCode: String?) -> String? {
        guard let rawCode else { return nil }
        let cleaned = rawCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !unknownCodes.contains(cleaned) else { return nil }
        if let alias = languageAliases[cleaned] {
            return alias
        }
        // Only accept plausible BCP-47 / ISO language tags when not in alias table
        if cleaned.range(of: #"^[a-z]{2,3}(?:-[a-z]{2,4})?$"#, options: .regularExpression) != nil {
            if Locale.current.localizedString(forLanguageCode: cleaned) != nil {
                return cleaned
            }
        }
        return nil
    }

    /// Returns a human-readable localized name for a language tag, never returning raw `"UND"`.
    public static func languageName(for rawCode: String?, locale: Locale = .current) -> String? {
        guard let normalized = normalizedLanguageTag(rawCode) else { return nil }
        switch normalized {
        case "zh-Hans":
            return locale.localizedString(forIdentifier: "zh-Hans") ?? "Simplified Chinese"
        case "zh-Hant":
            return locale.localizedString(forIdentifier: "zh-Hant") ?? "Traditional Chinese"
        default:
            return locale.localizedString(forLanguageCode: normalized)
                ?? locale.localizedString(forIdentifier: normalized)
        }
    }

    /// Returns a clean human-readable codec name (`avc1` -> `H.264`, `hvc1` -> `HEVC`), never raw FourCC.
    public static func codecLabel(for rawCodec: String?) -> String? {
        guard let rawCodec else { return nil }
        let cleaned = rawCodec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty, cleaned != "unknown" else { return nil }
        return codecLabels[cleaned]
    }

    /// Returns a concise resolution tier (`4K`, `1440p`, `1080p`, `720p`, `480p`, or `Np`).
    public static func resolutionTier(width: Int?, height: Int?) -> String? {
        let w = width ?? 0
        let h = height ?? 0
        guard w > 0 || h > 0 else { return nil }
        if w >= 3840 || h >= 2160 { return "4K" }
        if w >= 2560 || h >= 1440 { return "1440p" }
        if w >= 1920 || h >= 1080 { return "1080p" }
        if w >= 1280 || h >= 720 { return "720p" }
        if w >= 854 || h >= 480 { return "480p" }
        return h > 0 ? "\(h)p" : "\(w)px"
    }

    /// Formats the Cinema HUD metadata subtitle (e.g. `"1080p · H.264"`), never exposing `"AVFoundation"`.
    public static func mediaSummaryLabel(
        info: MediaInfo?,
        tracks: [MediaTrack],
        fallbackBackendLabel: String? = nil
    ) -> String {
        var parts: [String] = []
        if let tier = resolutionTier(width: info?.resolutionWidth, height: info?.resolutionHeight) {
            parts.append(tier)
        }
        if let videoCodec = tracks.first(where: { $0.kind == .video })?.codec {
            let trimmed = videoCodec.trimmingCharacters(in: .whitespacesAndNewlines)
            if let label = codecLabel(for: trimmed) {
                parts.append(label)
            } else if !trimmed.isEmpty, trimmed.lowercased() != "unknown" {
                parts.append(trimmed)
            }
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        if let container = info?.container, !container.isEmpty {
            return container
        }
        return fallbackBackendLabel ?? "Media"
    }
}
