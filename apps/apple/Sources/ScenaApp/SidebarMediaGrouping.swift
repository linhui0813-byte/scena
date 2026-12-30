import Foundation
import LibraryPlugin
import PodcastsPlugin
import ScenaDesignSystem
import ScenaEngine
import ScenaPluginSDK
import SwiftUI
import TubeWallPlugin
import WebChannelCore

public enum EnjoyMediaDomain: String, CaseIterable, Identifiable, Sendable {
    case all, video, audio, reading

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return ScenaLocalized.historyFilterAll
        case .video: return ScenaLocalized.historyFilterVideo
        case .audio: return ScenaLocalized.historyFilterAudio
        case .reading: return ScenaLocalized.historyFilterReading
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "clock.arrow.circlepath"
        case .video: return "film"
        case .audio: return "waveform"
        case .reading: return "book"
        }
    }

    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "flac", "aac", "wav", "aiff", "caf", "alac", "ogg", "opus"
    ]
    static let readingExtensions: Set<String> = ["epub", "pdf", "azw3", "mobi"]

    public static func classify(
        entry: WatchHistoryEntry,
        channelCategory: WebChannelCategory? = nil
    ) -> EnjoyMediaDomain {
        if entry.sourceKind == .webChannel {
            let category = channelCategory
                ?? WebChannelCategory.infer(id: entry.sourcePluginID, homeURL: entry.resumeTarget)
            switch category {
            case .reading: return .reading
            case .music: return .audio
            case .international, .cn, .custom: return .video
            }
        }
        if entry.sourcePluginID == PodcastsPlugin.pluginID
            || entry.sourcePluginID.lowercased().contains("podcast") {
            return .audio
        }
        if entry.sourceKind == .tubeWall { return .video }

        let ext = fileExtension(for: entry)
        if audioExtensions.contains(ext) { return .audio }
        if readingExtensions.contains(ext) { return .reading }
        return .video
    }

    private static func fileExtension(for entry: WatchHistoryEntry) -> String {
        if entry.isLocalFile {
            return URL(fileURLWithPath: entry.resumeTarget).pathExtension.lowercased()
        }
        if let parsed = URL(string: entry.resumeTarget), !parsed.pathExtension.isEmpty {
            return parsed.pathExtension.lowercased()
        }
        return URL(fileURLWithPath: entry.resumeTarget).pathExtension.lowercased()
    }
}

@MainActor
public struct SidebarGroupedSections {
    public let libraryItems: [SidebarNavItem]
    public let videoStageItems: [SidebarNavItem]
    public let videoChannelItems: [SidebarNavItem]
    public let audioStageItems: [SidebarNavItem]
    public let audioChannelItems: [SidebarNavItem]
    public let readingChannelItems: [SidebarNavItem]
    public let otherChannelItems: [SidebarNavItem]
    public let secretChannelItems: [SidebarNavItem]

    public var showsVideoSection: Bool { !videoStageItems.isEmpty || !videoChannelItems.isEmpty }
    public var showsAudioSection: Bool { !audioStageItems.isEmpty || !audioChannelItems.isEmpty }
    public var showsReadingSection: Bool { !readingChannelItems.isEmpty }
    public var showsOtherSection: Bool { !otherChannelItems.isEmpty }
    public var showsSecretSection: Bool { !secretChannelItems.isEmpty }

    public init(
        watchPlugins: [SidebarNavItem],
        channelItems: [SidebarNavItem],
        categoryForChannelSidebarID: (String) -> WebChannelCategory,
        isSecretChannelSidebarID: (String) -> Bool = { _ in false },
        isSecretModeRevealed: Bool = false
    ) {
        let podcastsStageID = "\(PodcastsPlugin.pluginID).stage"
        var library: [SidebarNavItem] = []
        var videoStages: [SidebarNavItem] = []
        var audioStages: [SidebarNavItem] = []

        for item in watchPlugins where !item.isAction {
            if item.id == TubeWallPlugin.stageSidebarID {
                videoStages.append(item)
            } else if item.id == podcastsStageID {
                audioStages.append(item)
            } else if item.id == LibraryPlugin.allVideosSidebarID {
                library.append(SidebarNavItem(
                    id: item.id,
                    title: ScenaLocalized.navLocalMedia,
                    systemImage: item.systemImage,
                    badgeCount: item.badgeCount,
                    isAction: item.isAction,
                    isDestructiveContextLabel: item.isDestructiveContextLabel,
                    onSelect: item.onSelect,
                    onContextAction: item.onContextAction
                ))
            } else {
                library.append(item)
            }
        }

        var videoChannels: [SidebarNavItem] = []
        var audioChannels: [SidebarNavItem] = []
        var readingChannels: [SidebarNavItem] = []
        var otherChannels: [SidebarNavItem] = []
        var secretChannels: [SidebarNavItem] = []

        for item in channelItems where !item.isAction {
            if isSecretChannelSidebarID(item.id) {
                if isSecretModeRevealed {
                    secretChannels.append(item)
                }
                continue
            }
            switch categoryForChannelSidebarID(item.id) {
            case .international, .cn: videoChannels.append(item)
            case .music: audioChannels.append(item)
            case .reading: readingChannels.append(item)
            case .custom: otherChannels.append(item)
            }
        }

        self.libraryItems = library
        self.videoStageItems = videoStages
        self.videoChannelItems = videoChannels
        self.audioStageItems = audioStages
        self.audioChannelItems = audioChannels
        self.readingChannelItems = readingChannels
        self.otherChannelItems = otherChannels
        self.secretChannelItems = secretChannels
    }

    public func orderedShortcutEntries(recentlyEnjoyedTitle: String) -> [(id: String, title: String)] {
        var result: [(id: String, title: String)] = [
            (id: AppModel.recentlyWatchedSidebarID, title: recentlyEnjoyedTitle)
        ]
        for bucket in [
            libraryItems, videoStageItems, videoChannelItems,
            audioStageItems, audioChannelItems, readingChannelItems, otherChannelItems
        ] {
            for item in bucket { result.append((id: item.id, title: item.title)) }
        }
        return result
    }
}

struct EnjoyDomainFilterStrip: View {
    @Binding var selectedDomain: EnjoyMediaDomain
    let counts: [EnjoyMediaDomain: Int]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ScenaTokens.Space.sm) {
                ForEach(EnjoyMediaDomain.allCases) { domain in
                    let selected = (selectedDomain == domain)
                    let count = counts[domain] ?? 0
                    Button { selectedDomain = domain } label: {
                        HStack(spacing: ScenaTokens.Space.xs) {
                            Image(systemName: domain.systemImage)
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .accessibilityHidden(true)
                            Text(domain.title)
                                .font(.system(size: ScenaTokens.FontSize.caption, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                                    .foregroundStyle(
                                        selected
                                            ? AnyShapeStyle(Color.white.opacity(ScenaTokens.Opacity.wallRimActive))
                                            : AnyShapeStyle(.secondary)
                                    )
                            }
                        }
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, ScenaTokens.Space.wallFilterChipPadH)
                        .frame(height: ScenaTokens.Space.wallFilterChipHeight)
                        .background(
                            selected ? Color.accentColor : Color.primary.opacity(ScenaTokens.Opacity.subtleFill),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
        }
        .padding(.horizontal, ScenaTokens.Space.lg)
        .padding(.vertical, ScenaTokens.Space.sm)
    }
}
