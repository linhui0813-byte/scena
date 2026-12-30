import Foundation

public enum SubtitleFormat: String, Sendable, Codable, CaseIterable {
    case srt
    case vtt
    case ass
    case ssa

    public static let supportedExtensions: Set<String> = Set(allCases.map(\.rawValue))

    public static func from(url: URL) -> SubtitleFormat? {
        SubtitleFormat(rawValue: url.pathExtension.lowercased())
    }

    public static func isSubtitleFile(_ url: URL) -> Bool {
        from(url: url) != nil
    }
}

public struct SubtitleCue: Sendable, Equatable, Identifiable {
    public let id: Int
    public let startTime: Double
    public let endTime: Double
    public let text: String

    public init(id: Int, startTime: Double, endTime: Double, text: String) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
    }
}

public enum SubtitleSelection: Equatable, Sendable, Hashable {
    case off
    case embedded(String)
    case external(String)

    public var isActive: Bool {
        if case .off = self { return false }
        return true
    }
}

public struct AudioTrackOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let languageCode: String?
    public let isSelected: Bool

    public init(id: String, displayName: String, languageCode: String? = nil, isSelected: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.isSelected = isSelected
    }
}

public struct EmbeddedSubtitleOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let languageCode: String?
    public let isDefault: Bool
    public let isForced: Bool

    public init(
        id: String,
        displayName: String,
        languageCode: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.isDefault = isDefault
        self.isForced = isForced
    }
}

public struct ExternalSubtitleTrack: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let displayName: String
    public let languageCode: String?
    public let format: SubtitleFormat
    public let cues: [SubtitleCue]
    public let isLoaded: Bool

    public init(
        id: String? = nil,
        url: URL,
        displayName: String,
        languageCode: String? = nil,
        format: SubtitleFormat,
        cues: [SubtitleCue],
        isLoaded: Bool = true
    ) {
        self.id = id ?? url.standardizedFileURL.path
        self.url = url
        self.displayName = displayName
        self.languageCode = languageCode
        self.format = format
        self.cues = cues
        self.isLoaded = isLoaded
    }

    /// Standard player offset convention: positive offset delays subtitles (shows cues later).
    public func cueText(at playbackTime: Double, offset: Double = 0) -> String? {
        SubtitleParser.cueText(in: cues, at: playbackTime - offset)
    }
}

public enum SubtitleFontFamily: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case pingFangSC
    case hiraginoSans
    case rounded
    case serif
    case monospaced

    public var id: String { rawValue }
}

public enum SubtitleFontWeight: String, CaseIterable, Codable, Sendable, Identifiable {
    case regular
    case medium
    case semibold
    case bold

    public var id: String { rawValue }
}

public enum SubtitleTextColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case white
    case cinemaYellow
    case cyan

    public var id: String { rawValue }
}

public enum SubtitleBackdropStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case cinemaShadow
    case translucentPill
    case highContrastBox

    public var id: String { rawValue }
}

public enum SubtitleVerticalPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case bottom
    case lower
    case top

    public var id: String { rawValue }
}

public enum SubtitleSizePreset: String, CaseIterable, Sendable, Identifiable {
    case small
    case medium
    case large
    case extraLarge

    public var id: String { rawValue }

    public var pointSize: Double {
        switch self {
        case .small: return 24
        case .medium: return 34
        case .large: return 44
        case .extraLarge: return 54
        }
    }
}

public struct SubtitleAppearance: Codable, Equatable, Sendable {
    public static let minFontSize: Double = 18
    public static let maxFontSize: Double = 64
    public static let minScaledFontSize: Double = 16
    public static let maxScaledFontSize: Double = 96
    public static let minCompactFontSize: Double = 11
    public static let maxCompactFontSize: Double = 16
    public static let minVerticalMarginPercent: Double = 2
    public static let maxVerticalMarginPercent: Double = 20
    public static let referenceStageHeight: Double = 760

    public static let `default` = SubtitleAppearance(
        fontSize: 34,
        fontFamily: .system,
        fontWeight: .semibold,
        textColor: .white,
        backdropStyle: .cinemaShadow,
        verticalPosition: .bottom,
        verticalMarginPercent: 5
    )

    public var fontSize: Double {
        didSet { fontSize = Self.clampFontSize(fontSize) }
    }
    public var fontFamily: SubtitleFontFamily
    public var fontWeight: SubtitleFontWeight
    public var textColor: SubtitleTextColor
    public var backdropStyle: SubtitleBackdropStyle
    public var verticalPosition: SubtitleVerticalPosition
    public var verticalMarginPercent: Double {
        didSet { verticalMarginPercent = Self.clampVerticalMarginPercent(verticalMarginPercent) }
    }

    public init(
        fontSize: Double = 34,
        fontFamily: SubtitleFontFamily = .system,
        fontWeight: SubtitleFontWeight = .semibold,
        textColor: SubtitleTextColor = .white,
        backdropStyle: SubtitleBackdropStyle = .cinemaShadow,
        verticalPosition: SubtitleVerticalPosition = .bottom,
        verticalMarginPercent: Double = 5
    ) {
        self.fontSize = Self.clampFontSize(fontSize)
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.textColor = textColor
        self.backdropStyle = backdropStyle
        self.verticalPosition = verticalPosition
        self.verticalMarginPercent = Self.clampVerticalMarginPercent(verticalMarginPercent)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? Self.default.fontSize
        let rawFamily = try container.decodeIfPresent(String.self, forKey: .fontFamily)
        let rawWeight = try container.decodeIfPresent(String.self, forKey: .fontWeight)
        let rawColor = try container.decodeIfPresent(String.self, forKey: .textColor)
        let rawBackdrop = try container.decodeIfPresent(String.self, forKey: .backdropStyle)
        let rawPosition = try container.decodeIfPresent(String.self, forKey: .verticalPosition)
        let rawMargin = try container.decodeIfPresent(Double.self, forKey: .verticalMarginPercent) ?? Self.default.verticalMarginPercent

        self.init(
            fontSize: rawSize,
            fontFamily: rawFamily.flatMap(SubtitleFontFamily.init(rawValue:)) ?? Self.default.fontFamily,
            fontWeight: rawWeight.flatMap(SubtitleFontWeight.init(rawValue:)) ?? Self.default.fontWeight,
            textColor: rawColor.flatMap(SubtitleTextColor.init(rawValue:)) ?? Self.default.textColor,
            backdropStyle: rawBackdrop.flatMap(SubtitleBackdropStyle.init(rawValue:)) ?? Self.default.backdropStyle,
            verticalPosition: rawPosition.flatMap(SubtitleVerticalPosition.init(rawValue:)) ?? Self.default.verticalPosition,
            verticalMarginPercent: rawMargin
        )
    }

    public static func clampFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return Self.default.fontSize }
        return min(maxFontSize, max(minFontSize, value)).rounded()
    }

    public static func clampVerticalMarginPercent(_ value: Double) -> Double {
        guard value.isFinite else { return Self.default.verticalMarginPercent }
        return min(maxVerticalMarginPercent, max(minVerticalMarginPercent, value))
    }

    /// Viewport-proportional Cinema font size anchored to a 760pt reference stage height.
    public func scaledFontSize(forStageHeight stageHeight: Double) -> Double {
        let safeHeight = stageHeight.isFinite && stageHeight > 0 ? stageHeight : Self.referenceStageHeight
        let scaled = Self.clampFontSize(fontSize) * (safeHeight / Self.referenceStageHeight)
        return min(Self.maxScaledFontSize, max(Self.minScaledFontSize, scaled))
    }

    /// Compact Mini-Player font size keeping 2-line cues well within ~18% of window height.
    public func compactMiniPlayerFontSize() -> Double {
        let scaled = Self.clampFontSize(fontSize) * 0.36
        return min(Self.maxCompactFontSize, max(Self.minCompactFontSize, scaled))
    }

    public var matchingSizePreset: SubtitleSizePreset? {
        SubtitleSizePreset.allCases.first { abs($0.pointSize - fontSize) < 0.5 }
    }
}
