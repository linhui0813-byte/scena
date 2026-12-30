import Darwin
import Foundation
import Observation
import SwiftUI
import ScenaDesignSystem

public struct JSONRPCRequest<Params: Encodable & Sendable>: Encodable, Sendable {
    public let jsonrpc: String
    public let id: Int
    public let method: String
    public let params: Params

    public init(id: Int = 1, method: String, params: Params) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct MediaInspectParams: Encodable, Sendable, Equatable {
    public let path: String
    public let duration: Double

    public init(path: String, duration: Double) {
        self.path = path
        self.duration = duration
    }
}

public struct URLResolveParams: Encodable, Sendable, Equatable {
    public let url: String
    public let maxHeight: Int

    public init(url: String, maxHeight: Int = 1080) {
        self.url = url
        self.maxHeight = maxHeight
    }
}

public struct ExternalOverlayMarker: Codable, Sendable, Equatable {
    public let time: Double
    public let normalizedX: Double
    public let intensity: Double
    public let label: String

    public init(time: Double, normalizedX: Double, intensity: Double, label: String) {
        self.time = time
        self.normalizedX = normalizedX
        self.intensity = intensity
        self.label = label
    }
}

public struct ExternalTimelineOverlay: Codable, Sendable, Equatable {
    public let kind: String
    public let points: [Double]
    public let markers: [ExternalOverlayMarker]?

    public init(kind: String, points: [Double], markers: [ExternalOverlayMarker]? = nil) {
        self.kind = kind
        self.points = points
        self.markers = markers
    }
}

public struct ExternalMetadataRow: Codable, Sendable, Equatable {
    public let label: String
    public let value: String
    public let openURL: String?

    public init(label: String, value: String, openURL: String? = nil) {
        self.label = label
        self.value = value
        self.openURL = openURL
    }
}

public struct ExternalInspectorItem: Codable, Sendable, Equatable {
    public let label: String
    public let title: String?
    public let detail: String?
    public let intensity: Double?
    public let seekTo: Double?

    public init(
        label: String,
        title: String? = nil,
        detail: String? = nil,
        intensity: Double? = nil,
        seekTo: Double? = nil
    ) {
        self.label = label
        self.title = title
        self.detail = detail
        self.intensity = intensity
        self.seekTo = seekTo
    }
}

public struct ExternalInspectorSection: Codable, Sendable, Equatable {
    public let title: String
    public let kind: String
    public let caption: String?
    public let rows: [ExternalMetadataRow]?
    public let items: [ExternalInspectorItem]?

    public init(
        title: String,
        kind: String,
        caption: String? = nil,
        rows: [ExternalMetadataRow]? = nil,
        items: [ExternalInspectorItem]? = nil
    ) {
        self.title = title
        self.kind = kind
        self.caption = caption
        self.rows = rows
        self.items = items
    }

    public var hasContent: Bool {
        if let rows, !rows.isEmpty { return true }
        if let items, !items.isEmpty { return true }
        return false
    }
}

public struct ExternalInspectorPayload: Codable, Sendable, Equatable {
    public let title: String
    public let systemImage: String?
    public let caption: String?
    public let items: [ExternalInspectorItem]?
    public let sections: [ExternalInspectorSection]?

    public init(
        title: String,
        systemImage: String? = nil,
        caption: String? = nil,
        items: [ExternalInspectorItem]? = nil,
        sections: [ExternalInspectorSection]? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.caption = caption
        self.items = items
        self.sections = sections
    }

    public var hasDisplayableContent: Bool {
        if let sections, sections.contains(where: \.hasContent) {
            return true
        }
        if let items, !items.isEmpty {
            return true
        }
        return false
    }
}

public struct MediaInspectResult: Codable, Sendable, Equatable {
    public let overlay: ExternalTimelineOverlay?
    public let inspector: ExternalInspectorPayload?

    public init(overlay: ExternalTimelineOverlay? = nil, inspector: ExternalInspectorPayload? = nil) {
        self.overlay = overlay
        self.inspector = inspector
    }
}

public struct ResolvedMediaResult: Codable, Sendable, Equatable {
    public let streamURL: String
    public let title: String?
    public let duration: Double?
    public let thumbnailURL: String?
    public let httpHeaders: [String: String]?
    public let overlay: ExternalTimelineOverlay?
    public let inspector: ExternalInspectorPayload?

    public init(
        streamURL: String,
        title: String? = nil,
        duration: Double? = nil,
        thumbnailURL: String? = nil,
        httpHeaders: [String: String]? = nil,
        overlay: ExternalTimelineOverlay? = nil,
        inspector: ExternalInspectorPayload? = nil
    ) {
        self.streamURL = streamURL
        self.title = title
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.httpHeaders = httpHeaders
        self.overlay = overlay
        self.inspector = inspector
    }
}

public struct JSONRPCErrorObject: Codable, Sendable, Equatable {
    public let code: Int?
    public let message: String

    public init(code: Int? = nil, message: String) {
        self.code = code
        self.message = message
    }
}

public struct JSONRPCResponse<Result: Decodable & Sendable>: Decodable, Sendable {
    public let jsonrpc: String?
    public let id: Int?
    public let result: Result?
    public let error: JSONRPCErrorObject?
}

public enum ExternalPluginError: Error, LocalizedError, Equatable {
    case missingExecutable
    case executableOutsidePluginDirectory(String)
    case executableNotFound(String)
    case executableNotExecutable(String)
    case timeout(TimeInterval)
    case cancelled
    case launchFailed(String)
    case nonZeroExit(Int32, String)
    case invalidResponse(String)
    case rpcError(String)

    public var errorDescription: String? {
        switch self {
        case .missingExecutable:
            return "Plugin manifest does not declare an executablePath."
        case .executableOutsidePluginDirectory(let path):
            return "Plugin executable path '\(path)' escapes the plugin directory."
        case .executableNotFound(let path):
            return "Plugin executable not found at '\(path)'."
        case .executableNotExecutable(let path):
            return "Plugin executable at '\(path)' is not executable."
        case .timeout(let seconds):
            return "Plugin timed out after \(Int(seconds.rounded()))s."
        case .cancelled:
            return "Plugin request was cancelled."
        case .launchFailed(let message):
            return "Failed to launch plugin process: \(message)"
        case .nonZeroExit(let status, let stderr):
            return stderr.isEmpty
                ? "Plugin exited with status \(status)."
                : "Plugin exited with status \(status): \(stderr)"
        case .invalidResponse(let detail):
            return "Invalid JSON-RPC response from plugin: \(detail)"
        case .rpcError(let message):
            return "Plugin RPC error: \(message)"
        }
    }
}

@MainActor
@Observable
public final class ExternalPluginState {
    public var overlay: ExternalTimelineOverlay?
    public var inspector: ExternalInspectorPayload?
    public var isInspecting: Bool = false
    public var errorMessage: String?

    public init() {}
}

private final class BoundedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - storage.count
        if remaining > 0 {
            storage.append(chunk.prefix(remaining))
        }
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private struct InspectionCacheKey: Hashable {
    let path: String
    let mtime: Date?
    let sidecarMtime: Date?
    let sidecarSize: Int64?
    let durationTenths: Int
}

/// Real external JSON-RPC 2.0 stdio plugin host executing `media.inspect` and `url.resolve` off the main thread.
@MainActor
public final class ExternalStdioPlugin: ScenaPlugin {
    public static let defaultTimeout: TimeInterval = 3.0
    public static let defaultURLResolveTimeout: TimeInterval = 35.0
    nonisolated private static let maxStdoutBytes = 4 * 1024 * 1024
    nonisolated private static let maxStderrBytes = 64 * 1024
    nonisolated private static let subprocessQueue = DispatchQueue(
        label: "com.scenaplayer.subprocess.stdio",
        qos: .utility,
        attributes: .concurrent
    )
    nonisolated private static let pipeReadChunkBytes = 65536
    private static let maxCachedResolutions = 16
    private static let maxCachedInspections = 64

    public let manifest: PluginManifest
    public let manifestURL: URL
    public let pluginDirectoryURL: URL
    public let timeout: TimeInterval
    public let urlResolveTimeout: TimeInterval
    public let state = ExternalPluginState()

    private weak var context: PluginHostContext?
    private var requestGeneration: Int = 0
    private var sidecarInspectID: Int = 100_000
    private var inspectionTask: Task<Void, Never>?
    private var inspectionCancelFlag: CancellationFlag?
    private var activeResolveFlags: [UUID: CancellationFlag] = [:]
    private var resolvedCache: [String: (overlay: ExternalTimelineOverlay?, inspector: ExternalInspectorPayload?)] = [:]
    private var resolvedCacheOrder: [String] = []
    private var inspectionCache: [InspectionCacheKey: MediaInspectResult] = [:]
    private var inspectionCacheOrder: [InspectionCacheKey] = []

    public init(
        manifest: PluginManifest,
        manifestURL: URL,
        pluginDirectoryURL: URL? = nil,
        timeout: TimeInterval = ExternalStdioPlugin.defaultTimeout,
        urlResolveTimeout: TimeInterval = ExternalStdioPlugin.defaultURLResolveTimeout
    ) {
        self.manifest = manifest
        self.manifestURL = manifestURL
        self.pluginDirectoryURL = pluginDirectoryURL ?? manifestURL.deletingLastPathComponent()
        self.timeout = max(0.1, timeout)
        self.urlResolveTimeout = max(0.1, urlResolveTimeout)
    }

    public func activate(context: PluginHostContext) throws {
        self.context = context
        _ = try Self.resolveExecutableURL(
            executablePath: manifest.executablePath,
            pluginDirectoryURL: pluginDirectoryURL
        )
        state.errorMessage = nil
        context.reportError(nil)
    }

    public func deactivate() {
        requestGeneration += 1
        inspectionCancelFlag?.cancel()
        inspectionCancelFlag = nil
        inspectionTask?.cancel()
        inspectionTask = nil
        for flag in activeResolveFlags.values {
            flag.cancel()
        }
        activeResolveFlags.removeAll()
        state.overlay = nil
        state.inspector = nil
        state.isInspecting = false
        state.errorMessage = nil
        context = nil
    }

    public func mediaDidChange(url: URL?) {
        requestGeneration += 1
        let generation = requestGeneration
        inspectionCancelFlag?.cancel()
        inspectionCancelFlag = nil
        inspectionTask?.cancel()
        inspectionTask = nil

        guard manifest.capabilities.contains(.playerOverlay) || manifest.capabilities.contains(.inspectorPane) else {
            state.overlay = nil
            state.inspector = nil
            state.isInspecting = false
            state.errorMessage = nil
            context?.reportError(nil)
            return
        }

        guard let url else {
            state.overlay = nil
            state.inspector = nil
            state.isInspecting = false
            state.errorMessage = nil
            context?.reportError(nil)
            return
        }

        if let cached = resolvedCache[url.absoluteString] {
            state.overlay = cached.overlay
            state.inspector = cached.inspector
            state.isInspecting = false
            state.errorMessage = nil
            context?.reportError(nil)
            return
        }

        if !url.isFileURL {
            // Remote streams without cached url.resolve payloads have no local sidecar path to inspect.
            state.overlay = nil
            state.inspector = nil
            state.isInspecting = false
            state.errorMessage = nil
            context?.reportError(nil)
            return
        }

        let execURL: URL
        do {
            execURL = try Self.resolveExecutableURL(
                executablePath: manifest.executablePath,
                pluginDirectoryURL: pluginDirectoryURL
            )
        } catch {
            applyError(error.localizedDescription)
            return
        }

        let duration = context?.playbackSnapshot.duration ?? 0
        let pluginDir = pluginDirectoryURL
        let pluginID = manifest.id
        let requestID = generation
        let timeoutSeconds = timeout

        state.overlay = nil
        state.inspector = nil
        state.errorMessage = nil
        state.isInspecting = true

        let cancelFlag = CancellationFlag()
        inspectionCancelFlag = cancelFlag
        let task = Task { @MainActor [weak self] in
            let outcome = await withCheckedContinuation { continuation in
                Self.subprocessQueue.async {
                    let result = Self.invokeMediaInspect(
                        executableURL: execURL,
                        workingDirectoryURL: pluginDir,
                        pluginID: pluginID,
                        requestID: requestID,
                        mediaPath: url.path,
                        duration: duration,
                        timeout: timeoutSeconds,
                        cancellationFlag: cancelFlag
                    )
                    continuation.resume(returning: result)
                }
            }
            guard !Task.isCancelled && !cancelFlag.isCancelled else { return }
            guard let self, self.requestGeneration == generation else { return }
            self.state.isInspecting = false
            self.inspectionTask = nil
            self.inspectionCancelFlag = nil
            switch outcome {
            case .success(let result):
                self.state.overlay = Self.sanitizeOverlay(result.overlay)
                self.state.inspector = Self.sanitizeInspector(result.inspector)
                self.state.errorMessage = nil
                self.context?.reportError(nil)
            case .failure(let error):
                if error == .cancelled { return }
                self.applyError(error.localizedDescription)
            }
        }
        inspectionTask = task
    }

    /// Side-effect-free inspection query for multi-tile plugins (does not overwrite main Cinema player HUD/Inspector state).
    public func inspectMedia(url: URL, duration: Double) async -> MediaInspectResult? {
        guard manifest.capabilities.contains(.playerOverlay) else { return nil }
        if let cachedResolved = resolvedCache[url.absoluteString] {
            return MediaInspectResult(overlay: cachedResolved.overlay, inspector: cachedResolved.inspector)
        }
        guard url.isFileURL else { return nil }
        let standardizedURL = url.standardizedFileURL
        let standardizedPath = standardizedURL.path
        let sidecarPath = standardizedURL.deletingPathExtension().appendingPathExtension("info.json").path
        let durationTenths = Int((max(0, duration) * 10).rounded())
        let cacheKey = await withCheckedContinuation { continuation in
            Self.subprocessQueue.async {
                let fm = FileManager.default
                let mtime = (try? fm.attributesOfItem(atPath: standardizedPath)[.modificationDate]) as? Date
                let sidecarAttrs = try? fm.attributesOfItem(atPath: sidecarPath)
                let sidecarMtime = sidecarAttrs?[.modificationDate] as? Date
                let sidecarSize = (sidecarAttrs?[.size] as? NSNumber)?.int64Value
                continuation.resume(returning: InspectionCacheKey(
                    path: standardizedPath,
                    mtime: mtime,
                    sidecarMtime: sidecarMtime,
                    sidecarSize: sidecarSize,
                    durationTenths: durationTenths
                ))
            }
        }
        if let cached = inspectionCache[cacheKey] {
            inspectionCacheOrder.removeAll { $0 == cacheKey }
            inspectionCacheOrder.append(cacheKey)
            return cached
        }
        guard let execURL = try? Self.resolveExecutableURL(
            executablePath: manifest.executablePath,
            pluginDirectoryURL: pluginDirectoryURL
        ) else {
            return nil
        }
        sidecarInspectID += 1
        let requestID = sidecarInspectID
        let pluginDir = pluginDirectoryURL
        let pluginID = manifest.id
        let timeoutSeconds = timeout
        let cancelFlag = CancellationFlag()

        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.subprocessQueue.async {
                    let result = Self.invokeMediaInspect(
                        executableURL: execURL,
                        workingDirectoryURL: pluginDir,
                        pluginID: pluginID,
                        requestID: requestID,
                        mediaPath: standardizedPath,
                        duration: duration,
                        timeout: timeoutSeconds,
                        cancellationFlag: cancelFlag
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }

        guard case .success(let raw) = outcome else { return nil }
        let sanitized = MediaInspectResult(
            overlay: Self.sanitizeOverlay(raw.overlay),
            inspector: Self.sanitizeInspector(raw.inspector)
        )
        inspectionCache[cacheKey] = sanitized
        inspectionCacheOrder.removeAll { $0 == cacheKey }
        inspectionCacheOrder.append(cacheKey)
        while inspectionCacheOrder.count > Self.maxCachedInspections {
            let evicted = inspectionCacheOrder.removeFirst()
            inspectionCache.removeValue(forKey: evicted)
        }
        return sanitized
    }

    public func resolveURL(_ url: URL, maxHeight: Int = 1080) async throws -> ResolvedMediaResult? {
        guard manifest.capabilities.contains(.urlResolver) else { return nil }
        guard let validatedInput = Self.validatedHTTPURL(url.absoluteString) else {
            throw ExternalPluginError.invalidResponse("Only http:// and https:// URLs are supported.")
        }

        let execURL = try Self.resolveExecutableURL(
            executablePath: manifest.executablePath,
            pluginDirectoryURL: pluginDirectoryURL
        )

        sidecarInspectID += 1
        let requestID = sidecarInspectID
        let pluginDir = pluginDirectoryURL
        let pluginID = manifest.id
        let timeoutSeconds = urlResolveTimeout
        let clampedHeight = max(144, min(4320, maxHeight))

        let resolveToken = UUID()
        let cancelFlag = CancellationFlag()
        activeResolveFlags[resolveToken] = cancelFlag
        defer { activeResolveFlags.removeValue(forKey: resolveToken) }

        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.subprocessQueue.async {
                    let result = Self.invokeURLResolve(
                        executableURL: execURL,
                        workingDirectoryURL: pluginDir,
                        pluginID: pluginID,
                        requestID: requestID,
                        urlString: validatedInput.absoluteString,
                        maxHeight: clampedHeight,
                        timeout: timeoutSeconds,
                        cancellationFlag: cancelFlag
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }

        try Task.checkCancellation()

        switch outcome {
        case .success(let raw):
            guard let sanitized = Self.sanitizeResolvedMedia(raw) else {
                throw ExternalPluginError.invalidResponse("Resolved streamURL must be a valid http:// or https:// URL.")
            }
            cacheResolvedPayload(
                for: sanitized.streamURL,
                overlay: sanitized.overlay,
                inspector: sanitized.inspector
            )
            return sanitized
        case .failure(.cancelled):
            throw CancellationError()
        case .failure(let error):
            throw error
        }
    }

    private func cacheResolvedPayload(
        for streamURL: String,
        overlay: ExternalTimelineOverlay?,
        inspector: ExternalInspectorPayload?
    ) {
        resolvedCache[streamURL] = (overlay: overlay, inspector: inspector)
        resolvedCacheOrder.removeAll { $0 == streamURL }
        resolvedCacheOrder.append(streamURL)
        while resolvedCacheOrder.count > Self.maxCachedResolutions {
            let evicted = resolvedCacheOrder.removeFirst()
            resolvedCache.removeValue(forKey: evicted)
        }
    }

    /// Awaits any in-flight `media.inspect` subprocess call (used by deterministic tests).
    public func waitForPendingInspection() async {
        while let task = inspectionTask {
            await task.value
        }
    }

    public func makePlayerOverlayView() -> AnyView? {
        guard manifest.capabilities.contains(.playerOverlay) else { return nil }
        guard let overlay = state.overlay,
              overlay.kind == "timelineCurve",
              overlay.points.count >= 2 else {
            return nil
        }
        return AnyView(
            TimelineCurveOverlayView(
                overlay: overlay,
                accessibilityTitle: manifest.name
            ) { [weak self] fraction in
                guard let self else { return }
                let duration = self.context?.playbackSnapshot.duration ?? 0
                if duration > 0 {
                    self.context?.seek(to: fraction * duration)
                }
            }
        )
    }

    public func makeInspectorPane() -> PluginInspectorPane? {
        guard manifest.capabilities.contains(.inspectorPane) else { return nil }
        return PluginInspectorPane(
            id: "\(manifest.id).inspector",
            pluginID: manifest.id,
            title: state.inspector?.title ?? manifest.name,
            systemImage: state.inspector?.systemImage ?? "sidebar.trailing",
            view: AnyView(
                ExternalInspectorPaneView(
                    manifest: manifest,
                    state: state,
                    onSeekTime: { [weak self] seconds in
                        self?.context?.seek(to: seconds)
                    },
                    onSeekFraction: { [weak self] fraction in
                        guard let self else { return }
                        let duration = self.context?.playbackSnapshot.duration ?? 0
                        if duration > 0 {
                            self.context?.seek(to: fraction * duration)
                        }
                    }
                )
            )
        )
    }

    private func applyError(_ message: String) {
        state.overlay = nil
        state.inspector = nil
        state.isInspecting = false
        state.errorMessage = message
        context?.reportError(message)
    }

    public nonisolated static func resolveExecutableURL(
        executablePath: String?,
        pluginDirectoryURL: URL
    ) throws -> URL {
        guard let raw = executablePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("\0") else {
            throw ExternalPluginError.missingExecutable
        }
        guard !raw.hasPrefix("/") else {
            throw ExternalPluginError.executableOutsidePluginDirectory(raw)
        }

        let baseDir = pluginDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let candidate = baseDir.appendingPathComponent(raw).resolvingSymlinksInPath().standardizedFileURL
        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : baseDir.path + "/"
        guard candidate.path.hasPrefix(basePrefix) else {
            throw ExternalPluginError.executableOutsidePluginDirectory(raw)
        }

        var isDir: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ExternalPluginError.executableNotFound(raw)
        }
        guard fm.isExecutableFile(atPath: candidate.path) else {
            throw ExternalPluginError.executableNotExecutable(raw)
        }
        return candidate
    }

    public nonisolated static func validatedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.url
    }

    nonisolated private static func sanitizeOverlay(_ overlay: ExternalTimelineOverlay?) -> ExternalTimelineOverlay? {
        guard let overlay, overlay.kind == "timelineCurve" else { return nil }
        let clampedPoints = overlay.points
            .filter(\.isFinite)
            .map { max(0, min(1, $0)) }
        guard clampedPoints.count >= 2 else { return nil }
        let clampedMarkers = overlay.markers?.compactMap { marker -> ExternalOverlayMarker? in
            guard marker.time.isFinite, marker.normalizedX.isFinite, marker.intensity.isFinite else {
                return nil
            }
            return ExternalOverlayMarker(
                time: max(0, marker.time),
                normalizedX: max(0, min(1, marker.normalizedX)),
                intensity: max(0, min(1, marker.intensity)),
                label: marker.label
            )
        }
        return ExternalTimelineOverlay(kind: overlay.kind, points: clampedPoints, markers: clampedMarkers)
    }

    nonisolated private static func sanitizeInspectorItem(_ item: ExternalInspectorItem) -> ExternalInspectorItem {
        let clampedIntensity = item.intensity.flatMap { $0.isFinite ? max(0, min(1, $0)) : nil }
        let clampedSeek = item.seekTo.flatMap { $0.isFinite ? max(0, $0) : nil }
        return ExternalInspectorItem(
            label: item.label,
            title: item.title,
            detail: item.detail,
            intensity: clampedIntensity,
            seekTo: clampedSeek
        )
    }

    nonisolated private static func sanitizeInspector(_ inspector: ExternalInspectorPayload?) -> ExternalInspectorPayload? {
        guard let inspector else { return nil }
        let cleanItems = inspector.items?.map(sanitizeInspectorItem)
        let cleanSections = inspector.sections?.compactMap { section -> ExternalInspectorSection? in
            switch section.kind {
            case "metadata":
                let cleanRows = section.rows?.compactMap { row -> ExternalMetadataRow? in
                    let label = row.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty, !value.isEmpty else { return nil }
                    let validOpenURL = row.openURL.flatMap { validatedHTTPURL($0)?.absoluteString }
                    return ExternalMetadataRow(label: label, value: value, openURL: validOpenURL)
                }
                guard let cleanRows, !cleanRows.isEmpty else { return nil }
                return ExternalInspectorSection(
                    title: section.title,
                    kind: section.kind,
                    caption: section.caption,
                    rows: cleanRows
                )
            case "timelineList", "intensityList":
                let sectionItems = section.items?.map(sanitizeInspectorItem)
                guard let sectionItems, !sectionItems.isEmpty else { return nil }
                return ExternalInspectorSection(
                    title: section.title,
                    kind: section.kind,
                    caption: section.caption,
                    items: sectionItems
                )
            default:
                return nil
            }
        }
        return ExternalInspectorPayload(
            title: inspector.title,
            systemImage: inspector.systemImage,
            caption: inspector.caption,
            items: cleanItems,
            sections: cleanSections?.isEmpty == true ? nil : cleanSections
        )
    }

    nonisolated private static func sanitizeResolvedMedia(_ raw: ResolvedMediaResult) -> ResolvedMediaResult? {
        guard let validURL = validatedHTTPURL(raw.streamURL) else { return nil }
        let cleanTitle = raw.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDuration = raw.duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let cleanThumb: String? = raw.thumbnailURL.flatMap { candidate in
            guard let url = validatedHTTPURL(candidate),
                  url.scheme?.lowercased() == "https" else {
                return nil
            }
            return url.absoluteString
        }
        let cleanHeaders: [String: String]? = raw.httpHeaders.flatMap { headers in
            var filtered: [String: String] = [:]
            for (k, v) in headers {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                let val = v.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, !val.isEmpty,
                      !key.contains("\r"), !key.contains("\n"),
                      !val.contains("\r"), !val.contains("\n") else {
                    continue
                }
                filtered[key] = val
            }
            return filtered.isEmpty ? nil : filtered
        }
        return ResolvedMediaResult(
            streamURL: validURL.absoluteString,
            title: cleanTitle?.isEmpty == true ? nil : cleanTitle,
            duration: cleanDuration,
            thumbnailURL: cleanThumb,
            httpHeaders: cleanHeaders,
            overlay: sanitizeOverlay(raw.overlay),
            inspector: sanitizeInspector(raw.inspector)
        )
    }

    nonisolated static func invokeMediaInspect(
        executableURL: URL,
        workingDirectoryURL: URL,
        pluginID: String,
        requestID: Int,
        mediaPath: String,
        duration: Double,
        timeout: TimeInterval,
        cancellationFlag: CancellationFlag? = nil
    ) -> Result<MediaInspectResult, ExternalPluginError> {
        let params = MediaInspectParams(path: mediaPath, duration: duration.isFinite ? max(0, duration) : 0)
        return invokeJSONRPC(
            executableURL: executableURL,
            workingDirectoryURL: workingDirectoryURL,
            pluginID: pluginID,
            requestID: requestID,
            method: "media.inspect",
            params: params,
            timeout: timeout,
            allowEmptyResult: true,
            cancellationFlag: cancellationFlag
        )
    }

    nonisolated static func invokeURLResolve(
        executableURL: URL,
        workingDirectoryURL: URL,
        pluginID: String,
        requestID: Int,
        urlString: String,
        maxHeight: Int,
        timeout: TimeInterval,
        cancellationFlag: CancellationFlag? = nil
    ) -> Result<ResolvedMediaResult, ExternalPluginError> {
        let params = URLResolveParams(url: urlString, maxHeight: maxHeight)
        return invokeJSONRPC(
            executableURL: executableURL,
            workingDirectoryURL: workingDirectoryURL,
            pluginID: pluginID,
            requestID: requestID,
            method: "url.resolve",
            params: params,
            timeout: timeout,
            allowEmptyResult: false,
            cancellationFlag: cancellationFlag
        )
    }

    nonisolated private static func waitForExit(
        pid: pid_t,
        timeout: TimeInterval,
        exitStatus: inout Int32
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            var rawStatus: Int32 = 0
            let waited = waitpid(pid, &rawStatus, WNOHANG)
            if waited == pid {
                exitStatus = decodeWaitStatus(rawStatus)
                return true
            }
            if waited < 0 && errno != EINTR {
                return true
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                return false
            }
            Thread.sleep(forTimeInterval: min(0.01, remaining))
        }
    }

    nonisolated private static func decodeWaitStatus(_ rawStatus: Int32) -> Int32 {
        let signalPart = rawStatus & 0x7F
        if signalPart == 0 {
            return (rawStatus >> 8) & 0xFF
        }
        return 128 + signalPart
    }

    nonisolated private static func terminateSpawnedProcessGroup(
        pid: pid_t,
        ownsProcessGroup: Bool,
        reapedStatus: inout Int32
    ) {
        let hostPGID = getpgrp()
        let hostPID = getpid()
        let canSignalGroup = ownsProcessGroup && pid > 0 && pid != hostPID && pid != hostPGID && getpgid(pid) == pid
        if canSignalGroup {
            _ = kill(-pid, SIGTERM)
        } else if pid > 0 && pid != hostPID {
            _ = kill(pid, SIGTERM)
        }
        if !waitForExit(pid: pid, timeout: 0.25, exitStatus: &reapedStatus) {
            if canSignalGroup {
                _ = kill(-pid, SIGKILL)
            } else if pid > 0 && pid != hostPID {
                _ = kill(pid, SIGKILL)
            }
            _ = waitForExit(pid: pid, timeout: 0.5, exitStatus: &reapedStatus)
        } else if canSignalGroup {
            // Unconditionally SIGKILL the process group (ignoring ESRCH) so descendants
            // outliving a leader that exited on SIGTERM cannot survive or keep pipes open.
            _ = kill(-pid, SIGKILL)
        }
    }

    nonisolated private static func makePipe(cloexec: Bool = true) -> (readFD: Int32, writeFD: Int32)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        if cloexec {
            _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
            _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        }
        return (fds[0], fds[1])
    }

    nonisolated private static func invokeJSONRPC<Params: Encodable & Sendable, ResponseResult: Decodable & Sendable>(
        executableURL: URL,
        workingDirectoryURL: URL,
        pluginID: String,
        requestID: Int,
        method: String,
        params: Params,
        timeout: TimeInterval,
        allowEmptyResult: Bool,
        cancellationFlag: CancellationFlag? = nil
    ) -> Result<ResponseResult, ExternalPluginError> {
        let request = JSONRPCRequest(id: requestID, method: method, params: params)
        let encodedRequest: Data
        do {
            var data = try JSONEncoder().encode(request)
            data.append(0x0A)
            encodedRequest = data
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }

        guard let stdinPipe = makePipe(),
              let stdoutPipe = makePipe(),
              let stderrPipe = makePipe() else {
            return .failure(.launchFailed("Failed to create stdio pipes."))
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_adddup2(&fileActions, stdinPipe.readFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe.writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrPipe.writeFD, STDERR_FILENO)
        _ = workingDirectoryURL.path.withCString { dirPtr in
            posix_spawn_file_actions_addchdir(&fileActions, dirPtr)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Atomic process group creation before exec avoids macOS post-spawn setpgid EACCES.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let envDict = sanitizedEnvironment(pluginID: pluginID)
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(executableURL.path), nil]
        defer {
            for ptr in argv { free(ptr) }
        }
        var envp: [UnsafeMutablePointer<CChar>?] = envDict.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer {
            for ptr in envp { free(ptr) }
        }

        var childPID: pid_t = 0
        let spawnRC = executableURL.path.withCString { exePtr in
            argv.withUnsafeMutableBufferPointer { argvBuf in
                envp.withUnsafeMutableBufferPointer { envpBuf in
                    posix_spawn(&childPID, exePtr, &fileActions, &attr, argvBuf.baseAddress, envpBuf.baseAddress)
                }
            }
        }

        // Parent closes child-side fds immediately so EOF propagates properly.
        close(stdinPipe.readFD)
        close(stdoutPipe.writeFD)
        close(stderrPipe.writeFD)

        guard spawnRC == 0, childPID > 0 else {
            close(stdinPipe.writeFD)
            close(stdoutPipe.readFD)
            close(stderrPipe.readFD)
            let msg = String(cString: strerror(spawnRC))
            return .failure(.launchFailed(msg))
        }

        let ownsProcessGroup = true
        ChildProcessRegistry.register(pgid: childPID)
        defer {
            ChildProcessRegistry.unregister(pgid: childPID)
        }

        let stdinHandle = FileHandle(fileDescriptor: stdinPipe.writeFD, closeOnDealloc: true)
        let stdoutHandle = FileHandle(fileDescriptor: stdoutPipe.readFD, closeOnDealloc: true)
        let stderrHandle = FileHandle(fileDescriptor: stderrPipe.readFD, closeOnDealloc: true)

        let stdoutBuffer = BoundedDataBuffer(limit: maxStdoutBytes)
        let stderrBuffer = BoundedDataBuffer(limit: maxStderrBytes)
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        subprocessQueue.async {
            defer {
                try? stdoutHandle.close()
                ioGroup.leave()
            }
            while true {
                do {
                    guard let chunk = try stdoutHandle.read(upToCount: pipeReadChunkBytes), !chunk.isEmpty else {
                        break
                    }
                    stdoutBuffer.append(chunk)
                } catch {
                    break
                }
            }
        }

        ioGroup.enter()
        subprocessQueue.async {
            defer {
                try? stderrHandle.close()
                ioGroup.leave()
            }
            while true {
                do {
                    guard let chunk = try stderrHandle.read(upToCount: pipeReadChunkBytes), !chunk.isEmpty else {
                        break
                    }
                    stderrBuffer.append(chunk)
                } catch {
                    break
                }
            }
        }

        let stdinFD = stdinHandle.fileDescriptor
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, 1)
        subprocessQueue.async {
            defer { try? stdinHandle.close() }
            try? stdinHandle.write(contentsOf: encodedRequest)
        }

        let deadline = Date().addingTimeInterval(timeout)
        var didExit = false
        var wasCancelled = false
        var exitStatus: Int32 = -1
        while true {
            if cancellationFlag?.isCancelled == true || Task.isCancelled {
                wasCancelled = true
                break
            }
            var rawStatus: Int32 = 0
            let waited = waitpid(childPID, &rawStatus, WNOHANG)
            if waited == childPID {
                exitStatus = decodeWaitStatus(rawStatus)
                didExit = true
                break
            }
            if waited < 0 && errno != EINTR {
                didExit = true
                break
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                break
            }
            Thread.sleep(forTimeInterval: min(0.02, remaining))
        }

        if wasCancelled {
            terminateSpawnedProcessGroup(pid: childPID, ownsProcessGroup: ownsProcessGroup, reapedStatus: &exitStatus)
            _ = ioGroup.wait(timeout: .now() + 1.0)
            return .failure(.cancelled)
        }

        if !didExit {
            terminateSpawnedProcessGroup(pid: childPID, ownsProcessGroup: ownsProcessGroup, reapedStatus: &exitStatus)
            _ = ioGroup.wait(timeout: .now() + 1.0)
            return .failure(.timeout(timeout))
        }

        _ = ioGroup.wait(timeout: .now() + 1.0)

        let stderrText = String(data: stderrBuffer.snapshot(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if exitStatus != 0 {
            return .failure(.nonZeroExit(exitStatus, stderrText))
        }

        let rawStdout = stdoutBuffer.snapshot()
        guard let stdoutText = String(data: rawStdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !stdoutText.isEmpty else {
            return .failure(.invalidResponse("empty stdout"))
        }

        let response: JSONRPCResponse<ResponseResult>
        do {
            response = try JSONDecoder().decode(JSONRPCResponse<ResponseResult>.self, from: Data(stdoutText.utf8))
        } catch let fullDecodeError {
            guard let lastLine = stdoutText.split(whereSeparator: \.isNewline).last,
                  let fallback = try? JSONDecoder().decode(JSONRPCResponse<ResponseResult>.self, from: Data(lastLine.utf8)) else {
                return .failure(.invalidResponse(fullDecodeError.localizedDescription))
            }
            response = fallback
        }

        if let rpcErr = response.error {
            return .failure(.rpcError(rpcErr.message))
        }
        if let respID = response.id, respID != requestID {
            return .failure(.invalidResponse("mismatched id \(respID)"))
        }
        if let result = response.result {
            return .success(result)
        }
        if allowEmptyResult, let empty = MediaInspectResult() as? ResponseResult {
            return .success(empty)
        }
        return .failure(.invalidResponse("missing result payload"))
    }

    nonisolated static func sanitizedEnvironment(
        pluginID: String,
        sourceEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let allowedKeys = [
            "PATH", "HOME", "USER", "TMPDIR", "LANG", "LC_ALL",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "no_proxy"
        ]
        var env: [String: String] = [:]
        for key in allowedKeys {
            if let value = sourceEnvironment[key], !value.isEmpty {
                env[key] = value
            }
        }
        var pathEntries = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
        for brewDir in ["/opt/homebrew/bin", "/usr/local/bin"] where !pathEntries.contains(brewDir) {
            pathEntries.append(brewDir)
        }
        env["PATH"] = pathEntries.joined(separator: ":")
        env["SCENA_PLUGIN_ID"] = pluginID
        return env
    }
}

public struct TimelineCurveOverlayView: View {
    let overlay: ExternalTimelineOverlay
    let accessibilityTitle: String
    let onSeekFraction: (Double) -> Void

    @State private var renderedWidth: CGFloat = 0

    public init(
        overlay: ExternalTimelineOverlay,
        accessibilityTitle: String = "Timeline",
        onSeekFraction: @escaping (Double) -> Void
    ) {
        self.overlay = overlay
        self.accessibilityTitle = accessibilityTitle
        self.onSeekFraction = onSeekFraction
    }

    public var body: some View {
        Canvas { context, size in
            let pts = overlay.points
            guard pts.count >= 2, size.width > 0, size.height > 0 else { return }

            let dotRadius = ScenaTokens.Space.curveMarkerDot * 0.5
            let padX = dotRadius
            let padTop = dotRadius + ScenaTokens.Space.strokeCurve
            let padBottom = ScenaTokens.Space.strokeCurve
            let usableWidth = max(1, size.width - padX * 2)
            let usableHeight = max(1, size.height - padTop - padBottom)
            let baselineY = size.height - padBottom

            let denom = CGFloat(pts.count - 1)
            let curvePoints: [CGPoint] = pts.enumerated().map { idx, value in
                let x = padX + (CGFloat(idx) / denom) * usableWidth
                let y = baselineY - CGFloat(max(0, min(1, value))) * usableHeight
                return CGPoint(x: x, y: y)
            }

            var fillPath = Path()
            fillPath.move(to: CGPoint(x: curvePoints[0].x, y: baselineY))
            fillPath.addLine(to: curvePoints[0])
            for idx in 1..<curvePoints.count {
                let prev = curvePoints[idx - 1]
                let cur = curvePoints[idx]
                let midX = (prev.x + cur.x) * 0.5
                fillPath.addCurve(
                    to: cur,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: cur.y)
                )
            }
            fillPath.addLine(to: CGPoint(x: curvePoints[curvePoints.count - 1].x, y: baselineY))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [
                        ScenaTokens.Palette.curveAccent.opacity(ScenaTokens.Opacity.curveFill),
                        ScenaTokens.Palette.curveAccent.opacity(0)
                    ]),
                    startPoint: CGPoint(x: 0, y: padTop),
                    endPoint: CGPoint(x: 0, y: baselineY)
                )
            )

            var strokePath = Path()
            strokePath.move(to: curvePoints[0])
            for idx in 1..<curvePoints.count {
                let prev = curvePoints[idx - 1]
                let cur = curvePoints[idx]
                let midX = (prev.x + cur.x) * 0.5
                strokePath.addCurve(
                    to: cur,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: cur.y)
                )
            }
            context.stroke(
                strokePath,
                with: .color(ScenaTokens.Palette.curveAccent.opacity(ScenaTokens.Opacity.curveStroke)),
                lineWidth: ScenaTokens.Space.strokeCurve
            )

            for marker in overlay.markers ?? [] {
                let nx = max(0, min(1, marker.normalizedX))
                let sampledYValue = Self.interpolate(at: nx, points: pts)
                let px = padX + CGFloat(nx) * usableWidth
                let py = baselineY - CGFloat(sampledYValue) * usableHeight
                let dotRect = CGRect(
                    x: px - dotRadius,
                    y: py - dotRadius,
                    width: ScenaTokens.Space.curveMarkerDot,
                    height: ScenaTokens.Space.curveMarkerDot
                )
                context.fill(Path(ellipseIn: dotRect), with: .color(ScenaTokens.Palette.curveAccent))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ScenaTokens.Space.timelineCurveHeight)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            renderedWidth = newWidth
        }
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture()
                .onEnded { value in
                    guard renderedWidth > 0 else { return }
                    let fraction = max(0, min(1, Double(value.location.x / renderedWidth)))
                    onSeekFraction(fraction)
                }
        )
        .accessibilityLabel("\(accessibilityTitle) curve, \(overlay.markers?.count ?? 0) markers")
    }

    private static func interpolate(at fraction: Double, points: [Double]) -> Double {
        guard !points.isEmpty else { return 0 }
        guard points.count >= 2 else { return max(0, min(1, points[0])) }
        let scaled = max(0, min(1, fraction)) * Double(points.count - 1)
        let low = Int(floor(scaled))
        let high = min(points.count - 1, low + 1)
        let t = scaled - Double(low)
        let v = points[low] * (1 - t) + points[high] * t
        return max(0, min(1, v))
    }
}

public struct ExternalInspectorPaneView: View {
    let manifest: PluginManifest
    let state: ExternalPluginState
    let onSeekTime: (Double) -> Void
    let onSeekFraction: (Double) -> Void

    public init(
        manifest: PluginManifest,
        state: ExternalPluginState,
        onSeekTime: @escaping (Double) -> Void,
        onSeekFraction: @escaping (Double) -> Void
    ) {
        self.manifest = manifest
        self.state = state
        self.onSeekTime = onSeekTime
        self.onSeekFraction = onSeekFraction
    }

    public var body: some View {
        ZStack(alignment: .top) {
            ScenaTokens.Palette.controlBackground

            Group {
                if state.isInspecting && state.inspector == nil && state.overlay == nil {
                    VStack(spacing: ScenaTokens.Space.sm) {
                        ProgressView()
                        Text(ScenaLocalized.inspectorInspecting)
                            .font(.system(size: ScenaTokens.FontSize.footnote))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage = state.errorMessage {
                    ContentUnavailableView {
                        Label(manifest.name, systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    }
                } else if let inspector = state.inspector, (inspector.hasDisplayableContent || state.overlay != nil) {
                    if let sections = inspector.sections?.filter(\.hasContent), !sections.isEmpty {
                        let hasIntensitySection = sections.contains { $0.kind == "intensityList" }
                        List {
                            if !hasIntensitySection,
                               let overlay = state.overlay,
                               overlay.kind == "timelineCurve",
                               overlay.points.count >= 2 {
                                Section(ScenaLocalized.pluginInspectorTimelineCurve) {
                                    curvePreviewBlock(overlay: overlay, title: inspector.title, caption: inspector.caption, systemImage: inspector.systemImage)
                                }
                            }

                            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                                inspectorSectionView(section, inspector: inspector)
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                    } else {
                        legacyInspectorContent(inspector)
                    }
                } else {
                    ContentUnavailableView {
                        Label(ScenaLocalized.inspectorNoPluginData, systemImage: manifest.capabilities.first?.systemImage ?? "puzzlepiece.extension")
                    } description: {
                        Text(ScenaLocalized.inspectorNoPluginDataDetail)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func inspectorSectionView(
        _ section: ExternalInspectorSection,
        inspector: ExternalInspectorPayload
    ) -> some View {
        switch section.kind {
        case "metadata":
            if let rows = section.rows, !rows.isEmpty {
                Section {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        metadataRow(row)
                    }
                } header: {
                    Text(section.title)
                } footer: {
                    if let caption = section.caption, !caption.isEmpty {
                        Text(caption)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case "timelineList":
            if let items = section.items, !items.isEmpty {
                Section {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        timelineRow(item)
                    }
                } header: {
                    Text(section.title)
                } footer: {
                    if let caption = section.caption, !caption.isEmpty {
                        Text(caption)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case "intensityList":
            if let items = section.items, !items.isEmpty {
                Section {
                    if let overlay = state.overlay, overlay.kind == "timelineCurve", overlay.points.count >= 2 {
                        curvePreviewBlock(
                            overlay: overlay,
                            title: section.title,
                            caption: section.caption ?? inspector.caption,
                            systemImage: inspector.systemImage
                        )
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        intensityRow(item)
                    }
                } header: {
                    Text(section.title)
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func curvePreviewBlock(
        overlay: ExternalTimelineOverlay,
        title: String,
        caption: String?,
        systemImage: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
            TimelineCurveOverlayView(
                overlay: overlay,
                accessibilityTitle: title,
                onSeekFraction: onSeekFraction
            )
            .padding(.vertical, ScenaTokens.Space.xs)
            if let caption, !caption.isEmpty {
                Label(caption, systemImage: systemImage ?? "waveform.path.ecg")
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, ScenaTokens.Space.xs)
    }

    @ViewBuilder
    private func legacyInspectorContent(_ inspector: ExternalInspectorPayload) -> some View {
        VStack(alignment: .leading, spacing: ScenaTokens.Space.sm) {
            if let overlay = state.overlay, overlay.kind == "timelineCurve", overlay.points.count >= 2 {
                VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                    Text(ScenaLocalized.pluginInspectorTimelineCurve)
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TimelineCurveOverlayView(
                        overlay: overlay,
                        accessibilityTitle: inspector.title,
                        onSeekFraction: onSeekFraction
                    )
                    .padding(.vertical, ScenaTokens.Space.xs)
                    if let caption = inspector.caption, !caption.isEmpty {
                        Label(caption, systemImage: inspector.systemImage ?? "waveform.path.ecg")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, ScenaTokens.Space.base)
                .padding(.top, ScenaTokens.Space.md)
            }

            if let items = inspector.items, !items.isEmpty {
                List {
                    Section {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            intensityRow(item)
                        }
                    } header: {
                        Text(inspector.title)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            } else {
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func metadataRow(_ row: ExternalMetadataRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ScenaTokens.Space.sm) {
            Text(row.label)
                .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: ScenaTokens.Space.metadataLabelWidth, alignment: .leading)
                .lineLimit(1)

            Text(row.value)
                .font(.system(size: ScenaTokens.FontSize.footnote))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let rawURL = row.openURL, let validURL = ExternalStdioPlugin.validatedHTTPURL(rawURL) {
                Button {
                    NSWorkspace.shared.open(validURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: ScenaTokens.FontSize.footnote))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: ScenaTokens.Space.controlSm, height: ScenaTokens.Space.controlSm)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(validURL.absoluteString)
                .accessibilityLabel("Open \(row.label)")
            }
        }
        .padding(.vertical, ScenaTokens.Space.badgePadV)
    }

    @ViewBuilder
    private func timelineRow(_ item: ExternalInspectorItem) -> some View {
        let primaryText = item.title ?? item.detail ?? ""
        let content = HStack(spacing: ScenaTokens.Space.sm) {
            Text(item.label)
                .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.accentColor)
                .frame(width: ScenaTokens.Space.timeLabelWidth, alignment: .leading)

            Text(primaryText)
                .font(.system(size: ScenaTokens.FontSize.footnote))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if item.seekTo != nil {
                Image(systemName: "arrow.up.right.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, ScenaTokens.Space.rowPadV)
        .contentShape(Rectangle())

        if let seekTo = item.seekTo {
            Button {
                onSeekTime(seekTo)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(item.label), \(primaryText)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.label), \(primaryText)")
        }
    }

    @ViewBuilder
    private func intensityRow(_ item: ExternalInspectorItem) -> some View {
        let detailText = item.detail ?? item.title ?? ""
        let content = HStack(spacing: ScenaTokens.Space.sm) {
            Text(item.label)
                .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold).monospacedDigit())
                .foregroundStyle(ScenaTokens.Palette.curveAccent)
                .frame(width: ScenaTokens.Space.timeLabelWidth, alignment: .leading)

            if let intensity = item.intensity {
                let clamped = max(0, min(1, intensity))
                let barWidth = max(ScenaTokens.Space.xs, ScenaTokens.Space.intensityBarMaxWidth * clamped)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(ScenaTokens.Opacity.subtleFill))
                    Capsule()
                        .fill(ScenaTokens.Palette.curveAccent)
                        .frame(width: barWidth)
                }
                .frame(width: ScenaTokens.Space.intensityBarMaxWidth, height: ScenaTokens.Space.intensityBarHeight)
            }

            Spacer()

            if !detailText.isEmpty {
                Text(detailText)
                    .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if item.seekTo != nil {
                Image(systemName: "arrow.up.right.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, ScenaTokens.Space.rowPadV)
        .contentShape(Rectangle())

        if let seekTo = item.seekTo {
            Button {
                onSeekTime(seekTo)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(item.label), \(detailText)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.label), \(detailText)")
        }
    }
}
