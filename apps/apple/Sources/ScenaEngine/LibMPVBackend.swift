import Foundation

/// Dynamic libmpv backend wrapper. Probes libmpv availability honestly while failing closed
/// on video rendering until the Metal/render-context bridge is implemented.
@MainActor
public final class LibMPVBackend: MediaEngine {
    nonisolated public static let supportsVideoRendering = false
    public let backendKind: BackendKind = .libmpv
    public weak var delegate: MediaEngineDelegate?

    private let searchPaths: [String]
    private var loader: LibMPVLoader?
    private var cachedAvailability: LibMPVAvailability?
    private var didProbe: Bool = false
    private nonisolated(unsafe) var mpvHandle: OpaquePointer?

    public var availability: LibMPVAvailability {
        loadIfNeeded().1
    }

    public init(searchPaths: [String] = LibMPVLoader.defaultSearchPaths()) {
        self.searchPaths = searchPaths
    }

    @discardableResult
    private func loadIfNeeded() -> (LibMPVLoader?, LibMPVAvailability) {
        if didProbe, let cachedAvailability {
            return (loader, cachedAvailability)
        }
        didProbe = true
        let result = LibMPVLoader.loadWithAvailability(searchPaths: searchPaths)
        self.loader = result.loader
        self.cachedAvailability = result.availability
        return result
    }

    deinit {
        if let loader, let handle = mpvHandle {
            loader.terminateDestroyFn(handle)
        }
    }

    public func load(
        url: URL,
        autoPlay: Bool,
        rate: Double,
        volume: Double,
        isMuted: Bool,
        httpHeaders: [String: String]? = nil,
        startAt: Double? = nil
    ) {
        stop()
        let ext = url.pathExtension.lowercased()
        let info = MediaInfo(
            url: url,
            title: url.deletingPathExtension().lastPathComponent,
            container: ext.uppercased(),
            duration: 0,
            fileSizeBytes: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        )
        delegate?.engineDidUpdateMetadata(info: info, tracks: [])
        delegate?.engineDidUpdatePlaying(false)
        let label = ext.isEmpty ? "this format" : ".\(ext)"
        delegate?.engineDidEncounterError(
            "In-app playback for \(label) is not yet available. Use Open in Default App to play it externally."
        )
    }

    public func play(rate: Double) {}
    public func pause() {}
    public func seek(to seconds: Double) {}
    public func setRate(_ rate: Double) {}
    public func setVolume(_ volume: Double) {}
    public func setMuted(_ isMuted: Bool) {}

    public func stop() {
        if let loader, let handle = mpvHandle {
            loader.terminateDestroyFn(handle)
            mpvHandle = nil
        }
        delegate?.engineDidUpdatePlaying(false)
    }
}
