import Foundation

public struct PlaybackSnapshot: Sendable, Equatable {
    public let currentURL: URL?
    public let title: String
    public let isPlaying: Bool
    public let currentTime: Double
    public let duration: Double
    public let rate: Double
    public let volume: Double
    public let isMuted: Bool
    public let backendName: String

    public init(
        currentURL: URL? = nil,
        title: String = "No Media",
        isPlaying: Bool = false,
        currentTime: Double = 0,
        duration: Double = 0,
        rate: Double = 1.0,
        volume: Double = 0.85,
        isMuted: Bool = false,
        backendName: String = "AVFoundation"
    ) {
        self.currentURL = currentURL
        self.title = title
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = duration
        self.rate = rate
        self.volume = volume
        self.isMuted = isMuted
        self.backendName = backendName
    }
}

/// Isolated per-plugin JSON persistence store under `plugin-settings/<plugin-id>.json`.
public final class PluginSettingsStore: Sendable {
    public let fileURL: URL

    public init(directoryURL: URL, pluginID: String) {
        let safeID = pluginID.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        self.fileURL = directoryURL.appendingPathComponent("\(safeID).json")
    }

    public func load<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func save<T: Encodable>(_ value: T) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: fileURL, options: .atomic)
    }
}

@MainActor
public struct PluginHostActions {
    public var open: @MainActor (URL, Double?) -> Void
    public var seek: @MainActor (Double) -> Void
    public var togglePlayPause: @MainActor () -> Void
    public var skip: @MainActor (Double) -> Void
    public var setStatusMessage: @MainActor (String?) -> Void
    public var reportError: @MainActor (String?) -> Void
    public var inspectMedia: @MainActor (URL, Double) async -> MediaInspectResult?
    public var resolveURL: @MainActor (URL, Int) async throws -> ResolvedMediaResult?
    public var libraryFolders: @MainActor () -> [URL]
    public var libraryItems: @MainActor () -> [URL]
    public var isPathHidden: @MainActor (String) -> Bool
    public var hideFolder: @MainActor (String) -> Void
    public var playbackStateForPath: @MainActor (String) -> (position: Double, duration: Double, isCompleted: Bool, lastWatchedAt: Date?)?
    public var setWatchedState: @MainActor (URL, Bool, Double) -> Void
    public var openInVideoWall: @MainActor (URL) -> Void
    public var importLegacyPositions: @MainActor ([String: Double], [String: Double]) -> Void

    public init(
        open: @escaping @MainActor (URL, Double?) -> Void = { _, _ in },
        seek: @escaping @MainActor (Double) -> Void = { _ in },
        togglePlayPause: @escaping @MainActor () -> Void = {},
        skip: @escaping @MainActor (Double) -> Void = { _ in },
        setStatusMessage: @escaping @MainActor (String?) -> Void = { _ in },
        reportError: @escaping @MainActor (String?) -> Void = { _ in },
        inspectMedia: @escaping @MainActor (URL, Double) async -> MediaInspectResult? = { _, _ in nil },
        resolveURL: @escaping @MainActor (URL, Int) async throws -> ResolvedMediaResult? = { _, _ in nil },
        libraryFolders: @escaping @MainActor () -> [URL] = { [] },
        libraryItems: @escaping @MainActor () -> [URL] = { [] },
        isPathHidden: @escaping @MainActor (String) -> Bool = { _ in false },
        hideFolder: @escaping @MainActor (String) -> Void = { _ in },
        playbackStateForPath: @escaping @MainActor (String) -> (position: Double, duration: Double, isCompleted: Bool, lastWatchedAt: Date?)? = { _ in nil },
        setWatchedState: @escaping @MainActor (URL, Bool, Double) -> Void = { _, _, _ in },
        openInVideoWall: @escaping @MainActor (URL) -> Void = { _ in },
        importLegacyPositions: @escaping @MainActor ([String: Double], [String: Double]) -> Void = { _, _ in }
    ) {
        self.open = open
        self.seek = seek
        self.togglePlayPause = togglePlayPause
        self.skip = skip
        self.setStatusMessage = setStatusMessage
        self.reportError = reportError
        self.inspectMedia = inspectMedia
        self.resolveURL = resolveURL
        self.libraryFolders = libraryFolders
        self.libraryItems = libraryItems
        self.isPathHidden = isPathHidden
        self.hideFolder = hideFolder
        self.playbackStateForPath = playbackStateForPath
        self.setWatchedState = setWatchedState
        self.openInVideoWall = openInVideoWall
        self.importLegacyPositions = importLegacyPositions
    }
}

/// Narrow capability-scoped facade passed to each plugin upon activation.
@MainActor
public final class PluginHostContext {
    public let pluginID: String
    public let settingsStore: PluginSettingsStore
    private let snapshotProvider: @MainActor () -> PlaybackSnapshot
    private let actions: PluginHostActions

    public init(
        pluginID: String,
        settingsDirectoryURL: URL,
        snapshotProvider: @escaping @MainActor () -> PlaybackSnapshot,
        actions: PluginHostActions
    ) {
        self.pluginID = pluginID
        self.settingsStore = PluginSettingsStore(directoryURL: settingsDirectoryURL, pluginID: pluginID)
        self.snapshotProvider = snapshotProvider
        self.actions = actions
    }

    public var playbackSnapshot: PlaybackSnapshot {
        snapshotProvider()
    }

    public func open(url: URL, startAt: Double? = nil) {
        actions.open(url, startAt)
    }

    public func seek(to seconds: Double) {
        actions.seek(seconds)
    }

    public func togglePlayPause() {
        actions.togglePlayPause()
    }

    public func skip(by seconds: Double) {
        actions.skip(seconds)
    }

    public func setStatusMessage(_ message: String?) {
        actions.setStatusMessage(message)
    }

    public func reportError(_ message: String?) {
        actions.reportError(message)
    }

    /// Queries active `.playerOverlay` plugins (e.g. `yt-dlp`) for timeline activity curves & peak markers.
    public func inspectMedia(url: URL, duration: Double) async -> MediaInspectResult? {
        await actions.inspectMedia(url, duration)
    }

    /// Resolves a remote web URL through active `.urlResolver` plugins (e.g. `yt-dlp`).
    public func resolveURL(_ url: URL, maxHeight: Int = 1080) async throws -> ResolvedMediaResult? {
        try await actions.resolveURL(url, maxHeight)
    }

    /// Read-only list of folders configured in active `.mediaSource` plugins (e.g. Local Library).
    public func libraryFolders() -> [URL] {
        actions.libraryFolders()
    }

    /// Read-only list of video URLs indexed by active `.mediaSource` plugins (e.g. Local Library).
    public func libraryItems() -> [URL] {
        actions.libraryItems()
    }

    public func isPathHidden(_ path: String) -> Bool {
        actions.isPathHidden(path)
    }

    public func hideFolder(_ path: String) {
        actions.hideFolder(path)
    }

    public func playbackState(for url: URL) -> (position: Double, duration: Double, isCompleted: Bool, lastWatchedAt: Date?)? {
        actions.playbackStateForPath(url.standardizedFileURL.path)
    }

    public func setWatched(_ watched: Bool, for url: URL, duration: Double) {
        actions.setWatchedState(url, watched, duration)
    }

    public func openInVideoWall(url: URL) {
        actions.openInVideoWall(url)
    }

    public func importLegacyPositions(_ positions: [String: Double], durations: [String: Double]) {
        actions.importLegacyPositions(positions, durations)
    }
}
