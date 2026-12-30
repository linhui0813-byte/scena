import Foundation
import SwiftUI
import ScenaDesignSystem
import ScenaPluginSDK
import WebChannelCore

@MainActor
public final class LibraryPlugin: ScenaPlugin {
    nonisolated public static let pluginID = "com.scenaplayer.plugin.library"
    nonisolated public static let allVideosSidebarID = "\(pluginID).allVideos"

    nonisolated public static func sourceSidebarID(for path: String) -> String {
        let standardized = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        return "\(pluginID).source.\(standardized)"
    }

    public let manifest = PluginManifest(
        id: LibraryPlugin.pluginID,
        name: "Local Library",
        version: "1.0.0",
        summary: "Browse local video folders, search instantly, generate poster thumbnails, and resume playback positions.",
        kind: .inProcess,
        capabilities: [.mediaSource],
        permissions: ["files.read"],
        author: "Scena"
    )

    public let store = LibraryStore()

    public init() {}

    public func activate(context: PluginHostContext) throws {
        store.attach(context: context)
    }

    public func deactivate() {
        store.detach()
    }

    public func playbackPositionDidUpdate(url: URL, time: Double, duration: Double) {
        store.updatePlaybackPosition(url: url, time: time, duration: duration)
    }

    public func makeSidebarSections() -> [SidebarSectionContribution] {
        let totalCount = store.items.count

        let watchSection = SidebarSectionContribution(
            id: "\(Self.pluginID).watch",
            pluginID: Self.pluginID,
            title: ScenaLocalized.navWatch,
            items: [
                SidebarNavItem(
                    id: Self.allVideosSidebarID,
                    title: ScenaLocalized.navLibrary,
                    systemImage: "film.stack",
                    badgeCount: totalCount > 0 ? totalCount : nil,
                    onSelect: { [store] in
                        store.selectedFilter = .allVideos
                        store.selectedFolderPath = nil
                    }
                )
            ]
        )

        return [watchSection]
    }

    public func makeMediaSourceView() -> AnyView? {
        AnyView(LibraryMediaSourceView(store: store))
    }

    public func providedLibraryFolders() -> [URL] {
        store.folderURLs
    }

    public func providedLibraryItems() -> [URL] {
        store.items.map(\.url)
    }

    public func resolveHistoryCovers(for request: HistoryCoverRequest) async -> [HistoryCoverCandidate] {
        guard request.resumeTarget.hasPrefix("/") else { return [] }
        let fileURL = URL(fileURLWithPath: request.resumeTarget).resolvingSymlinksInPath().standardizedFileURL
        let item = store.items.first {
            $0.url.resolvingSymlinksInPath().standardizedFileURL.path == fileURL.path
        }
        let isAudio = item?.mediaKind == .audio
            || LibraryStore.mediaKind(forExtension: fileURL.pathExtension) == .audio
        let preferredAspect: WebChannelCoverAspect = isAudio ? .square : .poster
        var candidates: [HistoryCoverCandidate] = []

        if let posterURL = item?.posterURL,
           FileManager.default.fileExists(atPath: posterURL.path) {
            candidates.append(
                HistoryCoverCandidate(
                    source: .localFile(posterURL),
                    aspect: preferredAspect,
                    provenance: "official_poster",
                    priority: 100
                )
            )
        } else if let root = store.folderURLs.first(where: { SidecarArtworkResolver.isContained(directory: fileURL.deletingLastPathComponent(), inside: $0) }) {
            let sidecars = SidecarArtworkResolver.resolve(
                for: fileURL,
                libraryRoot: root,
                isEpisode: item?.parsedKind == .episode
            )
            if let posterURL = sidecars.posterURL {
                candidates.append(
                    HistoryCoverCandidate(
                        source: .localFile(posterURL),
                        aspect: preferredAspect,
                        provenance: "official_poster",
                        priority: 100
                    )
                )
            }
        }

        if isAudio, FileManager.default.fileExists(atPath: fileURL.path) {
            let meta = await EmbeddedMetadataReader.read(from: fileURL)
            if meta.hasEmbeddedArtwork {
                candidates.append(
                    HistoryCoverCandidate(
                        source: .localFile(fileURL),
                        aspect: .square,
                        provenance: "media_session",
                        priority: 85
                    )
                )
            }
        }

        return candidates.sorted { $0.priority > $1.priority }
    }
}
