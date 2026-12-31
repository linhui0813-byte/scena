import Foundation

/// Supported interface languages for Scena across all platforms.
public enum UILanguageOption: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }

    /// Parses a persisted or CLI language identifier into a supported option, defaulting to `.system`.
    public static func parse(_ raw: String?) -> UILanguageOption {
        guard let normalized = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-"),
              !normalized.isEmpty else {
            return .system
        }
        if normalized == "en" || normalized == "en-us" || normalized.hasPrefix("en-") {
            return .english
        }
        if normalized == "zh"
            || normalized == "zh-hans"
            || normalized == "zh-cn"
            || normalized.hasPrefix("zh-hans-")
            || normalized.hasPrefix("zh-cn-") {
            return .simplifiedChinese
        }
        return .system
    }

    /// Localized display label (autonyms remain constant across interface languages).
    public var displayName: String {
        switch self {
        case .system: return ScenaLocalized.settingsLanguageSystem
        case .english: return ScenaLocalized.settingsLanguageEnglish
        case .simplifiedChinese: return ScenaLocalized.settingsLanguageChineseSimplified
        }
    }

    /// Locale injected into SwiftUI's environment for localized formatting and string lookup.
    public var locale: Locale {
        switch self {
        case .system: return Locale.autoupdatingCurrent
        case .english: return Locale(identifier: "en")
        case .simplifiedChinese: return Locale(identifier: "zh-Hans")
        }
    }
}
