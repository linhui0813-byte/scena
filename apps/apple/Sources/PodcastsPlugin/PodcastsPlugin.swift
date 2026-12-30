import Foundation
import ScenaDesignSystem
import ScenaPluginSDK
import SwiftUI
import WebChannelCore

@MainActor
public final class PodcastsPlugin: ScenaPlugin {
    nonisolated public static let pluginID = "com.scenaplayer.plugin.podcasts"
    nonisolated public static let stageSidebarID = "\(pluginID).stage"

    public let manifest = PluginManifest(
        id: PodcastsPlugin.pluginID,
        name: "Podcasts",
        version: "1.0.0",
        summary: "Open-RSS podcasts player with iTunes directory search, OPML import/export, offline episode downloads, and Voice Clarity EQ.",
        kind: .inProcess,
        capabilities: [.workspaceStage],
        permissions: ["files.read", "files.write", "network.outbound"],
        author: "Scena"
    )

    public let store: PodcastStore
    public var onPlayEpisode: (@MainActor (PodcastEpisode, PodcastShow) -> Void)?
    public var onApplyVoiceClarity: (@MainActor () -> Void)?

    public init(storageDirectory: URL) {
        self.store = PodcastStore(storageDirectory: storageDirectory)
    }

    public func makeSidebarSections() -> [SidebarSectionContribution] {
        let unplayed = store.totalUnplayedCount
        return [
            SidebarSectionContribution(
                id: "\(Self.pluginID).section",
                pluginID: Self.pluginID,
                title: ScenaLocalized.navWatch,
                items: [
                    SidebarNavItem(
                        id: Self.stageSidebarID,
                        title: ScenaLocalized.navPodcasts,
                        systemImage: "dot.radiowaves.left.and.right",
                        badgeCount: unplayed > 0 ? unplayed : nil,
                        onSelect: {}
                    )
                ]
            )
        ]
    }

    public func makeWorkspaceStageView() -> AnyView? {
        AnyView(
            PodcastsStageView(
                store: store,
                onPlayEpisode: { [weak self] ep, show in
                    self?.onPlayEpisode?(ep, show)
                },
                onApplyVoiceClarity: { [weak self] in
                    self?.onApplyVoiceClarity?()
                }
            )
        )
    }

    public func resolveHistoryCovers(for request: HistoryCoverRequest) async -> [HistoryCoverCandidate] {
        let target = request.resumeTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return [] }
        for show in store.shows {
            for episode in show.episodes {
                let matchesLocal = episode.localFilePath.map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
                        == URL(fileURLWithPath: target).resolvingSymlinksInPath().standardizedFileURL.path
                } ?? false
                if matchesLocal || episode.audioURL == target {
                    let rawURL = episode.artworkURL ?? show.artworkURL
                    if let rawURL, let url = WebChannelNavigationPolicy.validatedHTTPSURL(rawURL) {
                        return [
                            HistoryCoverCandidate(
                                source: .remoteHTTPS(url, referer: nil),
                                aspect: .square,
                                provenance: "media_session",
                                priority: 90
                            )
                        ]
                    }
                    return []
                }
            }
        }
        if let rawExisting = request.existingArtwork,
           let url = WebChannelNavigationPolicy.validatedHTTPSURL(rawExisting) {
            return [
                HistoryCoverCandidate(
                    source: .remoteHTTPS(url, referer: nil),
                    aspect: .square,
                    provenance: "media_session",
                    priority: 70
                )
            ]
        }
        return []
    }
}
