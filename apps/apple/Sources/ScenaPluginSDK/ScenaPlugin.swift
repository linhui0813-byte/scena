import Foundation
import SwiftUI
import WebChannelCore

public struct HistoryCoverRequest: Sendable, Equatable {
    public let entryID: String
    public let sourcePluginID: String
    public let resumeTarget: String
    public let title: String
    public let subtitle: String?
    public let existingArtwork: String?

    public init(
        entryID: String,
        sourcePluginID: String,
        resumeTarget: String,
        title: String,
        subtitle: String? = nil,
        existingArtwork: String? = nil
    ) {
        self.entryID = entryID
        self.sourcePluginID = sourcePluginID
        self.resumeTarget = resumeTarget
        self.title = title
        self.subtitle = subtitle
        self.existingArtwork = existingArtwork
    }
}

public enum HistoryCoverSource: Sendable, Equatable {
    case localFile(URL)
    case remoteHTTPS(URL, referer: URL?)
    case catalogLookup(title: String, year: Int?, isCNChannel: Bool)
}

public struct HistoryCoverCandidate: Sendable, Equatable {
    public let source: HistoryCoverSource
    public let aspect: WebChannelCoverAspect
    public let provenance: String
    public let priority: Int

    public init(
        source: HistoryCoverSource,
        aspect: WebChannelCoverAspect,
        provenance: String,
        priority: Int
    ) {
        self.source = source
        self.aspect = aspect
        self.provenance = provenance
        self.priority = priority
    }
}

@MainActor
public protocol ScenaPlugin: AnyObject {
    var manifest: PluginManifest { get }
    func activate(context: PluginHostContext) throws
    func deactivate()
    func mediaDidChange(url: URL?)
    func playbackPositionDidUpdate(url: URL, time: Double, duration: Double)
    func makeMediaSourceView() -> AnyView?
    func makeWorkspaceStageView() -> AnyView?
    func makeSettingsTab() -> PluginSettingsTab?
    func makeSidebarSections() -> [SidebarSectionContribution]
    func makePlayerOverlayView() -> AnyView?
    func makeInspectorPane() -> PluginInspectorPane?
    func webChannelDescriptor() -> WebChannelDescriptor?
    func inspectMedia(url: URL, duration: Double) async -> MediaInspectResult?
    func resolveURL(_ url: URL, maxHeight: Int) async throws -> ResolvedMediaResult?
    func providedLibraryFolders() -> [URL]
    func providedLibraryItems() -> [URL]
    func resolveHistoryCovers(for request: HistoryCoverRequest) async -> [HistoryCoverCandidate]
}

public extension ScenaPlugin {
    func activate(context: PluginHostContext) throws {}
    func deactivate() {}
    func mediaDidChange(url: URL?) {}
    func playbackPositionDidUpdate(url: URL, time: Double, duration: Double) {}
    func makeMediaSourceView() -> AnyView? { nil }
    func makeWorkspaceStageView() -> AnyView? { nil }
    func makeSettingsTab() -> PluginSettingsTab? { nil }
    func makeSidebarSections() -> [SidebarSectionContribution] { [] }
    func makePlayerOverlayView() -> AnyView? { nil }
    func makeInspectorPane() -> PluginInspectorPane? { nil }
    func webChannelDescriptor() -> WebChannelDescriptor? { nil }
    func inspectMedia(url: URL, duration: Double) async -> MediaInspectResult? { nil }
    func resolveURL(_ url: URL, maxHeight: Int) async throws -> ResolvedMediaResult? { nil }
    func providedLibraryFolders() -> [URL] { [] }
    func providedLibraryItems() -> [URL] { [] }
    func resolveHistoryCovers(for request: HistoryCoverRequest) async -> [HistoryCoverCandidate] { [] }
}
