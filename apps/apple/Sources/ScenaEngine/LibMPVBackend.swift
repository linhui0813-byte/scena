import AppKit
import CoreGraphics
import Foundation
import ImageIO
import os
import QuartzCore

/// Thread-safe coalesced wakeup box for `mpv_set_wakeup_callback`.
private final class MPVWakeupCallbackBox: @unchecked Sendable {
    private struct State {
        var active: Bool = true
        var scheduled: Bool = false
        var handler: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init(handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.handler = handler }
    }

    func fire() {
        let handler: (@Sendable () -> Void)? = state.withLock { st in
            guard st.active, !st.scheduled else { return nil }
            st.scheduled = true
            return st.handler
        }
        handler?()
    }

    func markDrainComplete() {
        state.withLock { $0.scheduled = false }
    }

    func deactivate() {
        state.withLock { st in
            st.active = false
            st.scheduled = false
            st.handler = nil
        }
    }
}

/// Weak `@MainActor` reference box so `@Sendable` render bridge closures stay Swift 6 strict-concurrency clean.
private final class MPVBackendWeakBox: @unchecked Sendable {
    @MainActor weak var value: LibMPVBackend?
}

private let mpvWakeupThunk: LibMPVLoader.WakeupCallbackFn = { rawCtx in
    guard let rawCtx else { return }
    let box = Unmanaged<MPVWakeupCallbackBox>.fromOpaque(rawCtx).takeUnretainedValue()
    box.fire()
}

/// Full dynamic `libmpv` playback engine for macOS with `CAOpenGLLayer` GPU primary rendering
/// (`MPV_RENDER_API_TYPE_OPENGL`) and automatic `MPV_RENDER_API_TYPE_SW` fallback.
@MainActor
public final class LibMPVBackend: MediaEngine {
    nonisolated public static let supportsVideoRendering = true
    nonisolated public static let surfaceDetachedNotification = Notification.Name("ScenaLibMPVSurfaceDetached")
    public let backendKind: BackendKind = .libmpv
    public weak var delegate: MediaEngineDelegate?
    public var estimatedBitrateProvider: ((URL) -> Double?)?

    private let searchPaths: [String]
    private var loader: LibMPVLoader?
    private var cachedAvailability: LibMPVAvailability?
    private var didProbe: Bool = false
    private nonisolated(unsafe) var mpvHandle: OpaquePointer?
    private var wakeupBox: MPVWakeupCallbackBox?
    private nonisolated(unsafe) var wakeupOpaque: UnsafeMutableRawPointer?

    private struct PendingLoad {
        let url: URL
        var startAt: Double
        var autoPlay: Bool
        let httpHeaders: [String: String]?
        let generation: UInt64
    }

    private let renderBridge: MPVRenderBridge
    private let weakSelfBox = MPVBackendWeakBox()
    private weak var attachedOwner: AnyObject?
    private weak var attachedGLLayer: MPVVideoLayer?
    private weak var attachedSWLayer: CALayer?
    private var surfaceOwnershipGeneration: UInt64 = 0
    public private(set) var activeSurfaceToken: UInt64 = 0
    private var loadGeneration: UInt64 = 0
    private var didEmitFirstFrameForGeneration: UInt64 = 0
    private var lastObservedBuffering: Bool = false
    private var hasObservedBufferState: Bool = false
    private var lastObservedBufferPercent: Int = 0
    private var lastObservedBufferProgress: Double?
    private var startupDeadlineTask: Task<Void, Never>?
    private var didReleaseStartupWaitForGeneration: UInt64 = 0
    private var pendingLoad: PendingLoad?
    private var pendingLoadFallbackTask: Task<Void, Never>?
    private var isSWFallbackActive: Bool = false
    private var swRenderScheduled: Bool = false
    private var lastVideoAspectFitMode: Bool = true

    public private(set) var naturalVideoAspectRatio: Double?
    public private(set) var artworkData: Data?
    public private(set) var lastKnownTime: Double = 0
    public private(set) var lastKnownDuration: Double = 0
    public private(set) var isPlayingState: Bool = false
    public private(set) var lastError: String?

    private var currentURL: URL?
    private var currentRate: Double = 1.0
    private var currentDSPSettings = AudioDSPSettings()
    private var currentFadeGain: Double = 1.0
    private var currentMuted: Bool = false
    private var currentAudioDeviceUID: String?
    private var currentHTTPHeaders: [String: String]?
    private var isPausedFlag: Bool = true
    private var isEOFFlag: Bool = false
    private var hasFileLoaded: Bool = false
    private var didEmitEOFForCurrentLoad: Bool = false
    private var didReportInitialTracks: Bool = false
    private var currentMediaInfo: MediaInfo?
    private var currentTracks: [MediaTrack] = []
    private var audioTrackOptions: [AudioTrackOption] = []
    private var embeddedSubtitleOptions: [EmbeddedSubtitleOption] = []
    private var activeEmbeddedSubtitleID: String?
    private var currentAudioSampleRate: Double?
    private var currentAudioChannels: Int?
    private var currentAudioCodec: String?
    private var currentVideoWidth: Int?
    private var currentVideoHeight: Int?
    private var isRestoringVideoOutput: Bool = false
    private var videoRestoreAttempts: Int = 0
    private var didCreateRenderContextAfterLoad: Bool = false
    private var swDrawResizeFallback = CGSize(width: 640, height: 360)

    public var availability: LibMPVAvailability {
        loadIfNeeded().1
    }

    public var activeRenderBackend: MPVRenderBackendKind {
        renderBridge.activeBackendKind
    }

    public var isRenderReady: Bool {
        renderBridge.isRenderReady
    }

    public var isUsingSoftwareFallback: Bool {
        isSWFallbackActive
    }

    public var hasPendingLoad: Bool {
        pendingLoad != nil
    }

    public func hasActiveSurfaceOwner() -> Bool {
        attachedOwner != nil && activeSurfaceToken != 0
    }

    public init(searchPaths: [String] = LibMPVLoader.defaultSearchPaths()) {
        self.searchPaths = searchPaths
        self.isSWFallbackActive = MPVRenderBridge.shouldForceSoftwareRender()
        let box = weakSelfBox
        self.renderBridge = MPVRenderBridge(
            onFrameAvailable: {
                DispatchQueue.main.async {
                    box.value?.handleRenderFrameAvailable()
                }
            },
            onFrameRendered: {
                DispatchQueue.main.async {
                    box.value?.emitFirstFrameIfNeeded()
                }
            },
            onOpenGLInitFailure: { reason in
                DispatchQueue.main.async {
                    box.value?.fallbackToSoftwareRendering(reason: reason)
                }
            },
            onContextCreated: {
                DispatchQueue.main.async {
                    box.value?.handleRenderContextCreated()
                }
            }
        )
        box.value = self
    }

    deinit {
        renderBridge.detach()
        if let wakeupBox {
            wakeupBox.deactivate()
        }
        if let loader, let handle = mpvHandle {
            loader.setWakeupCallbackFn(handle, nil, nil)
            loader.terminateDestroyFn(handle)
        }
        if let wakeupOpaque {
            Unmanaged<MPVWakeupCallbackBox>.fromOpaque(wakeupOpaque).release()
        }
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

    // MARK: - Surface Lifecycle

    /// Attaches a `PlayerLayerContainerView` surface pair (GPU `MPVVideoLayer` + SW `CALayer`).
    /// Safe to call before or after `load(...)`. Tracks owner identity so a closing view never
    /// clobbers a newly attached owner (e.g. Cinema <-> Mini-Player handoff).
    public func isSurfaceAttached(owner: AnyObject) -> Bool {
        attachedOwner === owner && activeSurfaceToken != 0
    }

    @discardableResult
    public func attachSurface(
        glLayer: MPVVideoLayer,
        softwareLayer: CALayer,
        owner: AnyObject,
        aspectFill: Bool = false,
        forceSoftware: Bool = false
    ) -> UInt64 {
        if forceSoftware {
            isSWFallbackActive = true
        }
        let sameOwner = (attachedOwner === owner && activeSurfaceToken != 0 && attachedGLLayer === glLayer && attachedSWLayer === softwareLayer)
        lastVideoAspectFitMode = !aspectFill
        if sameOwner {
            syncLayerVisibilityAndGravity()
            return activeSurfaceToken
        }

        if let prevGL = attachedGLLayer {
            prevGL.bridge = nil
            prevGL.onOpenGLUnavailable = nil
            if let prevSW = attachedSWLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                prevSW.contents = nil
                CATransaction.commit()
            }
            renderBridge.detachRenderContext()
        }

        surfaceOwnershipGeneration &+= 1
        activeSurfaceToken = surfaceOwnershipGeneration
        videoRestoreAttempts = 0
        attachedOwner = owner
        attachedGLLayer = glLayer
        attachedSWLayer = softwareLayer

        glLayer.bridge = renderBridge
        let weakBox = weakSelfBox
        glLayer.onOpenGLUnavailable = { reason in
            weakBox.value?.fallbackToSoftwareRendering(reason: reason)
        }

        syncLayerVisibilityAndGravity()

        if let loader, let handle = mpvHandle {
            syncSWFallbackFlagWithRenderBridge()
            let forceSW = MPVRenderBridge.shouldForceSoftwareRender() || isSWFallbackActive
            if !renderBridge.hasBoundHandle() {
                renderBridge.bind(loader: loader, mpvHandle: handle, forceSW: forceSW)
            }
            if forceSW {
                isSWFallbackActive = true
                if renderBridge.ensureSoftwareContext() {
                    logActiveRenderBackend(.software)
                }
                syncLayerVisibilityAndGravity()
                flushPendingLoadIfNeeded()
                if hasFileLoaded {
                    restoreVideoTrackIfNeeded(loader: loader, handle: handle)
                }
                scheduleSoftwareFrameRender()
            } else {
                renderBridge.markNeedsRedraw()
                glLayer.setNeedsDisplay()
            }
        }
        return activeSurfaceToken
    }

    private func syncSWFallbackFlagWithRenderBridge() {
        switch renderBridge.activeBackendKind {
        case .software:
            isSWFallbackActive = true
        case .openGL:
            isSWFallbackActive = false
        case .none:
            break
        }
    }

    public func detachSurface(owner: AnyObject, token: UInt64? = nil) {
        if let token, token != activeSurfaceToken {
            return
        }
        guard attachedOwner == nil || attachedOwner === owner else { return }
        attachedGLLayer?.bridge = nil
        attachedGLLayer?.onOpenGLUnavailable = nil
        if let sw = attachedSWLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sw.contents = nil
            CATransaction.commit()
        }
        attachedOwner = nil
        attachedGLLayer = nil
        attachedSWLayer = nil
        activeSurfaceToken = 0
        videoRestoreAttempts = 0
        renderBridge.detachRenderContext()
        NotificationCenter.default.post(name: Self.surfaceDetachedNotification, object: self)
    }

    public func updateSurfaceAspectFill(_ aspectFill: Bool) {
        lastVideoAspectFitMode = !aspectFill
        syncLayerVisibilityAndGravity()
        if isSWFallbackActive {
            scheduleSoftwareFrameRender()
        } else {
            renderBridge.markNeedsRedraw()
            attachedGLLayer?.setNeedsDisplay()
        }
    }

    public func notifySurfaceDidResize(size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        swDrawResizeFallback = size
        if isSWFallbackActive {
            scheduleSoftwareFrameRender()
        } else {
            renderBridge.markNeedsRedraw()
            attachedGLLayer?.setNeedsDisplay()
        }
    }

    private func syncLayerVisibilityAndGravity() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let gl = attachedGLLayer {
            gl.isHidden = isSWFallbackActive
        }
        if let sw = attachedSWLayer {
            sw.isHidden = !isSWFallbackActive
            sw.contentsGravity = lastVideoAspectFitMode ? .resizeAspect : .resizeAspectFill
        }
        CATransaction.commit()
    }

    private func fallbackToSoftwareRendering(reason: String) {
        guard !isSWFallbackActive else { return }
        isSWFallbackActive = true
        renderBridge.forceSoftwareMode()
        if let loader, let handle = mpvHandle {
            if !renderBridge.hasBoundHandle() {
                renderBridge.bind(loader: loader, mpvHandle: handle, forceSW: true)
            }
            _ = renderBridge.ensureSoftwareContext()
            logActiveRenderBackend(.software)
            flushPendingLoadIfNeeded()
            if hasFileLoaded {
                restoreVideoTrackIfNeeded(loader: loader, handle: handle)
            }
        }
        syncLayerVisibilityAndGravity()
        scheduleSoftwareFrameRender()
        _ = reason
    }

    private func logActiveRenderBackend(_ kind: MPVRenderBackendKind) {
        guard ProcessInfo.processInfo.environment["SCENA_MPV_LOG_BACKEND"] == "1" else { return }
        fputs("[ScenaMPV] activeRenderBackend=\(kind.rawValue)\n", stderr)
        fflush(stderr)
    }

    private func handleRenderFrameAvailable() {
        if isSWFallbackActive {
            scheduleSoftwareFrameRender()
        } else if let gl = attachedGLLayer {
            gl.setNeedsDisplay()
        }
    }

    private func emitFirstFrameIfNeeded() {
        guard hasFileLoaded, loadGeneration > 0, didEmitFirstFrameForGeneration != loadGeneration else {
            return
        }
        didEmitFirstFrameForGeneration = loadGeneration
        if !lastObservedBuffering {
            startupDeadlineTask?.cancel()
            startupDeadlineTask = nil
        }
        delegate?.engineDidRenderFirstFrame()
    }

    private func scheduleSoftwareFrameRender() {
        guard isSWFallbackActive, !swRenderScheduled, attachedSWLayer != nil else { return }
        swRenderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.swRenderScheduled = false
            self.renderAttachedSoftwareLayer()
        }
    }

    private func renderAttachedSoftwareLayer() {
        guard isSWFallbackActive, let swLayer = attachedSWLayer, mpvHandle != nil else { return }
        let scale = max(1.0, swLayer.contentsScale)
        let rawSize = swLayer.bounds.size.width > 1 && swLayer.bounds.size.height > 1
            ? swLayer.bounds.size
            : swDrawResizeFallback
        let width = max(64, min(3840, Int((rawSize.width * scale).rounded())))
        let height = max(64, min(2160, Int((rawSize.height * scale).rounded())))
        guard let image = renderBridge.renderSoftwareFrame(width: width, height: height, requireUpdateFrame: true) else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swLayer.contentsGravity = lastVideoAspectFitMode ? .resizeAspect : .resizeAspectFill
        swLayer.contents = image
        CATransaction.commit()
    }

    private func isAttachedWindowVisibleToCompositor() -> Bool {
        guard let view = attachedOwner as? NSView else {
            return attachedOwner != nil
        }
        guard let window = view.window else {
            return false
        }
        return window.isVisible
            && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
    }

    nonisolated static func shouldFlushPendingLoadWithoutOpenGLContext(
        hasAttachedOwner: Bool,
        isWindowVisible: Bool,
        isAppHidden: Bool,
        elapsedSeconds: Double
    ) -> Bool {
        if !hasAttachedOwner { return true }
        if isAppHidden || !isWindowVisible { return true }
        return elapsedSeconds >= 3.0
    }

    /// Captures the current clean video frame (without subtitles) from libmpv via `screenshot-to-file`.
    public func captureCurrentFrame() -> CGImage? {
        guard let loader, let handle = mpvHandle, hasFileLoaded else { return nil }
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scena-mpv-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let rc = loader.command(handle, ["screenshot-to-file", tmpURL.path, "video"])
        guard rc >= 0,
              let src = CGImageSourceCreateWithURL(tmpURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        return cg
    }

    /// Headless software frame capture helper (used by automated tests & offscreen fallback).
    /// Creates an offscreen `MPV_RENDER_API_TYPE_SW` context if no render context is active yet.
    public func renderSoftwareFrame(width: Int, height: Int) -> CGImage? {
        guard let loader, let handle = mpvHandle else { return nil }
        let hadContext = renderBridge.isRenderReady
        if !renderBridge.hasBoundHandle() {
            renderBridge.bind(loader: loader, mpvHandle: handle, forceSW: true)
        }
        if !hadContext {
            guard renderBridge.ensureSoftwareContext() else { return nil }
            syncSWFallbackFlagWithRenderBridge()
            logActiveRenderBackend(.software)
            flushPendingLoadIfNeeded()
            if hasFileLoaded {
                restoreVideoTrackIfNeeded(loader: loader, handle: handle)
            }
        } else {
            syncSWFallbackFlagWithRenderBridge()
            flushPendingLoadIfNeeded()
        }
        let image = renderBridge.renderSoftwareFrame(width: width, height: height, requireUpdateFrame: true)
        return image
    }

    private func handleRenderContextCreated() {
        syncSWFallbackFlagWithRenderBridge()
        syncLayerVisibilityAndGravity()
        let kind = renderBridge.activeBackendKind
        if kind != .none {
            logActiveRenderBackend(kind)
        }
        guard let loader, let handle = mpvHandle, currentURL != nil else { return }
        if pendingLoad != nil {
            flushPendingLoadIfNeeded()
            return
        }
        if hasFileLoaded {
            restoreVideoTrackIfNeeded(loader: loader, handle: handle)
        } else {
            didCreateRenderContextAfterLoad = true
        }
    }

    private func restoreVideoTrackIfNeeded(loader: LibMPVLoader, handle: OpaquePointer) {
        // libmpv disables or fails to open vo=libmpv when no render context is active yet
        // or after mpv_render_context_free runs (render.h).
        guard !isRestoringVideoOutput,
              renderBridge.isRenderReady,
              videoRestoreAttempts < 2 else {
            return
        }
        let currentVid = loader.getPropertyInt64(handle, name: "vid") ?? 0
        let voConfigured = loader.getPropertyFlag(handle, name: "vo-configured") ?? false
        if currentVid > 0 && voConfigured {
            return
        }
        videoRestoreAttempts += 1
        didCreateRenderContextAfterLoad = false
        isRestoringVideoOutput = true
        defer { isRestoringVideoOutput = false }

        _ = loader.setPropertyString(handle, name: "vid", value: "no")
        _ = loader.setPropertyString(handle, name: "vid", value: "auto")
        if (loader.getPropertyInt64(handle, name: "vid") ?? 0) > 0,
           (loader.getPropertyFlag(handle, name: "vo-configured") ?? false) {
            return
        }
        guard let url = currentURL else { return }
        let target = url.isFileURL ? url.path : url.absoluteString
        let savedTime = loader.getPropertyDouble(handle, name: "time-pos") ?? lastKnownTime
        let savedPaused = loader.getPropertyFlag(handle, name: "pause") ?? isPausedFlag
        didEmitEOFForCurrentLoad = false
        let args = Self.loadFileCommandArgs(apiVersion: loader.clientAPIVersionRaw, target: target, startAt: savedTime)
        _ = loader.command(handle, args)
        _ = loader.setPropertyFlag(handle, name: "pause", value: savedPaused)
    }

    // MARK: - MediaEngine Protocol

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
        let label = ext.isEmpty ? "this format" : ".\(ext)"
        let (loaded, avail) = loadIfNeeded()
        guard let loader = loaded, avail.available else {
            let info = MediaInfo(
                url: url,
                title: Self.fallbackTitle(for: url),
                container: ext.uppercased(),
                duration: 0,
                fileSizeBytes: url.isFileURL
                    ? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    : nil
            )
            let msg = "Install libmpv via 'brew install mpv' to play \(label) in-app, or use Open in Default App."
            lastError = msg
            delegate?.engineDidUpdateMetadata(info: info, tracks: [])
            delegate?.engineDidUpdatePlaying(false)
            delegate?.engineDidEncounterError(msg)
            return
        }

        guard let handle = loader.createFn() else {
            let msg = "Failed to allocate libmpv instance for \(label)."
            lastError = msg
            delegate?.engineDidUpdatePlaying(false)
            delegate?.engineDidEncounterError(msg)
            return
        }

        let options: [(String, String)] = [
            ("vo", "libmpv"),
            ("hwdec", "videotoolbox-copy,videotoolbox,auto-safe"),
            ("keep-open", "yes"),
            ("volume-max", "200"),
            ("sub-auto", "no"),
            ("audio-pitch-correction", "yes"),
            ("terminal", "no"),
            ("msg-level", "all=warn")
        ]
        for (k, v) in options {
            _ = loader.setOption(handle, name: k, value: v)
        }

        let initRC = loader.initializeFn(handle)
        guard initRC >= 0 else {
            loader.terminateDestroyFn(handle)
            let msg = "Failed to initialize libmpv: \(loader.errorDescription(initRC))"
            lastError = msg
            delegate?.engineDidUpdatePlaying(false)
            delegate?.engineDidEncounterError(msg)
            return
        }

        mpvHandle = handle
        loadGeneration &+= 1
        let activeGen = loadGeneration
        currentURL = url
        currentRate = PlaybackRatePreset.clamp(rate)
        currentDSPSettings.volume = AudioDSPSettings.clampVolume(volume)
        currentMuted = isMuted
        currentHTTPHeaders = httpHeaders
        isPausedFlag = !autoPlay
        isEOFFlag = false
        hasFileLoaded = false
        didEmitEOFForCurrentLoad = false
        didReportInitialTracks = false
        videoRestoreAttempts = 0
        didCreateRenderContextAfterLoad = false
        lastError = nil
        lastKnownTime = max(0, startAt ?? 0)
        lastKnownDuration = 0
        naturalVideoAspectRatio = nil
        artworkData = nil
        currentVideoWidth = nil
        currentVideoHeight = nil
        currentAudioSampleRate = nil
        currentAudioChannels = nil
        currentAudioCodec = nil
        audioTrackOptions = []
        embeddedSubtitleOptions = []
        activeEmbeddedSubtitleID = nil
        currentTracks = []

        let info = MediaInfo(
            url: url,
            title: Self.fallbackTitle(for: url),
            container: url.pathExtension.isEmpty && !url.isFileURL ? "STREAM" : ext.uppercased(),
            duration: 0,
            fileSizeBytes: url.isFileURL
                ? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                : nil
        )
        currentMediaInfo = info

        let wakeBox = MPVWakeupCallbackBox { [weak self] in
            DispatchQueue.main.async {
                self?.drainEvents()
            }
        }
        let wakeOpaque = Unmanaged.passRetained(wakeBox).toOpaque()
        wakeupBox = wakeBox
        wakeupOpaque = wakeOpaque
        loader.setWakeupCallbackFn(handle, mpvWakeupThunk, wakeOpaque)

        loader.observeProperty(handle, name: "time-pos", format: MPVFormat.double)
        loader.observeProperty(handle, name: "duration", format: MPVFormat.double)
        loader.observeProperty(handle, name: "pause", format: MPVFormat.flag)
        loader.observeProperty(handle, name: "eof-reached", format: MPVFormat.flag)
        loader.observeProperty(handle, name: "track-list", format: MPVFormat.none)
        loader.observeProperty(handle, name: "chapter-list", format: MPVFormat.none)
        loader.observeProperty(handle, name: "audio-params", format: MPVFormat.none)
        loader.observeProperty(handle, name: "paused-for-cache", format: MPVFormat.flag)
        loader.observeProperty(handle, name: "cache-buffering-state", format: MPVFormat.int64)
        loader.observeProperty(handle, name: "cache-speed", format: MPVFormat.int64)

        if let httpHeaders, !httpHeaders.isEmpty, !url.isFileURL {
            let formatted = httpHeaders.map { "\($0.key): \($0.value)" }.joined(separator: ",")
            _ = loader.setPropertyString(handle, name: "http-header-fields", value: formatted)
        } else {
            _ = loader.setPropertyString(handle, name: "http-header-fields", value: "")
        }

        _ = loader.setPropertyDouble(handle, name: "speed", value: currentRate)
        _ = loader.setPropertyFlag(handle, name: "mute", value: isMuted)
        _ = loader.setPropertyFlag(handle, name: "pause", value: !autoPlay)
        applyDSPToHandle(loader: loader, handle: handle)
        if let currentAudioDeviceUID {
            applyAudioOutputDeviceToHandle(loader: loader, handle: handle, uid: currentAudioDeviceUID)
        }

        // Bind render bridge BEFORE loadfile so vo=libmpv never races ahead of GL/SW context creation.
        let forceSW = MPVRenderBridge.shouldForceSoftwareRender() || isSWFallbackActive
        isSWFallbackActive = forceSW
        renderBridge.bind(loader: loader, mpvHandle: handle, forceSW: forceSW)
        if attachedOwner != nil {
            syncLayerVisibilityAndGravity()
        }
        if forceSW {
            _ = renderBridge.ensureSoftwareContext()
            logActiveRenderBackend(.software)
        } else if attachedOwner != nil {
            renderBridge.markNeedsRedraw()
            attachedGLLayer?.setNeedsDisplay()
        }

        let isAudioOnly = PlaybackFormatSupport.isAudioOnlyExtension(ext)
        pendingLoad = PendingLoad(
            url: url,
            startAt: startAt ?? 0,
            autoPlay: autoPlay,
            httpHeaders: httpHeaders,
            generation: activeGen
        )
        if isAudioOnly || renderBridge.isRenderReady {
            flushPendingLoadIfNeeded()
        } else {
            pendingLoadFallbackTask?.cancel()
            pendingLoadFallbackTask = Task { @MainActor [weak self] in
                // Recheck occlusion/hidden state quickly at 1s; if visible GL still hasn't drawn by 3s,
                // transition explicitly to SW so pendingLoad never stalls forever.
                for step in 1...3 {
                    do {
                        try await Task.sleep(for: .seconds(1.0))
                    } catch {
                        return
                    }
                    guard let self,
                          !Task.isCancelled,
                          self.loadGeneration == activeGen,
                          self.pendingLoad != nil else {
                        return
                    }
                    if self.renderBridge.isRenderReady {
                        self.syncSWFallbackFlagWithRenderBridge()
                        self.flushPendingLoadIfNeeded()
                        return
                    }
                    let isVisible = self.isAttachedWindowVisibleToCompositor()
                    let isHidden = NSApp?.isHidden ?? false
                    let shouldFlush = Self.shouldFlushPendingLoadWithoutOpenGLContext(
                        hasAttachedOwner: self.attachedOwner != nil,
                        isWindowVisible: isVisible,
                        isAppHidden: isHidden,
                        elapsedSeconds: Double(step)
                    )
                    guard shouldFlush else { continue }
                    self.isSWFallbackActive = true
                    guard self.renderBridge.ensureSoftwareContext() else { return }
                    self.syncSWFallbackFlagWithRenderBridge()
                    self.syncLayerVisibilityAndGravity()
                    self.logActiveRenderBackend(.software)
                    self.flushPendingLoadIfNeeded()
                    return
                }
            }
        }

        delegate?.engineDidUpdateMetadata(info: info, tracks: [])
        delegate?.engineDidUpdateAudioDSPAvailability(available: true, reason: nil)
        delegate?.engineDidUpdatePlaying(false)
    }

    private func flushPendingLoadIfNeeded() {
        guard let pending = pendingLoad,
              pending.generation == loadGeneration,
              let loader,
              let handle = mpvHandle else {
            return
        }
        pendingLoad = nil
        pendingLoadFallbackTask?.cancel()
        pendingLoadFallbackTask = nil

        if let httpHeaders = pending.httpHeaders, !httpHeaders.isEmpty, !pending.url.isFileURL {
            let formatted = httpHeaders.map { "\($0.key): \($0.value)" }.joined(separator: ",")
            _ = loader.setPropertyString(handle, name: "http-header-fields", value: formatted)
        } else {
            _ = loader.setPropertyString(handle, name: "http-header-fields", value: "")
        }
        _ = loader.setPropertyDouble(handle, name: "speed", value: currentRate)
        _ = loader.setPropertyFlag(handle, name: "mute", value: currentMuted)
        _ = loader.setPropertyFlag(handle, name: "pause", value: !pending.autoPlay)
        isPausedFlag = !pending.autoPlay
        lastKnownTime = max(0, pending.startAt)

        let ext = pending.url.pathExtension.lowercased()
        let label = ext.isEmpty ? "this format" : ".\(ext)"
        let startupPlan = StreamStartupPolicy.resolve(
            url: pending.url,
            isShortForm: false,
            estimatedBitrateBps: estimatedBitrateProvider?(pending.url)
        )
        hasObservedBufferState = false
        lastObservedBufferPercent = 0
        lastObservedBuffering = false
        lastObservedBufferProgress = nil
        for (propName, propValue) in Self.startupProperties(for: startupPlan) {
            // Ignore unsupported option codes silently on older libmpv builds so loadfile never fails.
            _ = loader.setPropertyString(handle, name: propName, value: propValue)
        }
        scheduleStartupDeadlineIfNeeded(url: pending.url, generation: pending.generation)
        let target = pending.url.isFileURL ? pending.url.path : pending.url.absoluteString
        let args = Self.loadFileCommandArgs(apiVersion: loader.clientAPIVersionRaw, target: target, startAt: pending.startAt)
        let cmdRC = loader.commandAsync(handle, args)
        if cmdRC < 0 {
            let msg = "Failed to load \(label): \(loader.errorDescription(cmdRC))"
            lastError = msg
            delegate?.engineDidUpdatePlaying(false)
            delegate?.engineDidEncounterError(msg)
        }
    }

    public func play(rate: Double) {
        currentRate = PlaybackRatePreset.clamp(rate)
        isPausedFlag = false
        if pendingLoad != nil {
            pendingLoad?.autoPlay = true
        }
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyDouble(handle, name: "speed", value: currentRate)
        if isEOFFlag {
            isEOFFlag = false
            didEmitEOFForCurrentLoad = false
            if pendingLoad != nil {
                pendingLoad?.startAt = 0
            } else {
                _ = loader.commandAsync(handle, ["seek", "0", "absolute"])
            }
        }
        _ = loader.setPropertyFlag(handle, name: "pause", value: false)
        syncPlayingState()
    }

    public func pause() {
        isPausedFlag = true
        if pendingLoad != nil {
            pendingLoad?.autoPlay = false
        }
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyFlag(handle, name: "pause", value: true)
        syncPlayingState()
    }

    public func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = max(0, seconds)
        lastKnownTime = clamped
        if pendingLoad != nil {
            pendingLoad?.startAt = clamped
            delegate?.engineDidUpdateTime(clamped)
            return
        }
        if lastKnownDuration > 0 && clamped < max(0, lastKnownDuration - 0.5) {
            isEOFFlag = false
            didEmitEOFForCurrentLoad = false
        }
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.commandAsync(handle, ["seek", String(format: "%.3f", clamped), "absolute"])
        delegate?.engineDidUpdateTime(clamped)
    }

    public func setRate(_ rate: Double) {
        guard rate.isFinite else { return }
        let clamped = PlaybackRatePreset.clamp(rate)
        currentRate = clamped
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyDouble(handle, name: "speed", value: clamped)
    }

    public func setVolume(_ volume: Double) {
        guard volume.isFinite else { return }
        currentDSPSettings.volume = AudioDSPSettings.clampVolume(volume)
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyDouble(handle, name: "volume", value: effectiveVolumePercent())
    }

    public func setFadeGain(_ gain: Double) {
        guard gain.isFinite else { return }
        currentFadeGain = max(0.0, min(1.0, gain))
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyDouble(handle, name: "volume", value: effectiveVolumePercent())
    }

    public func setMuted(_ isMuted: Bool) {
        currentMuted = isMuted
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyFlag(handle, name: "mute", value: isMuted)
    }

    public func stepFrame(by count: Int) {
        guard count != 0, let loader, let handle = mpvHandle else { return }
        isPausedFlag = true
        let cmd = count > 0 ? "frame-step" : "frame-back-step"
        let steps = min(abs(count), 10)
        for _ in 0..<steps {
            _ = loader.command(handle, [cmd])
        }
        if let pos = loader.getPropertyDouble(handle, name: "time-pos"), pos.isFinite {
            lastKnownTime = max(0, pos)
            delegate?.engineDidUpdateTime(lastKnownTime)
        }
        syncPlayingState()
    }

    public func selectAudioTrack(id: String) {
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyString(handle, name: "aid", value: id)
        audioTrackOptions = audioTrackOptions.map { existing in
            AudioTrackOption(
                id: existing.id,
                displayName: existing.displayName,
                languageCode: existing.languageCode,
                isSelected: existing.id == id
            )
        }
        delegate?.engineDidUpdateTrackOptions(
            audio: audioTrackOptions,
            embeddedSubtitles: embeddedSubtitleOptions,
            activeEmbeddedSubtitleID: activeEmbeddedSubtitleID
        )
    }

    public func selectEmbeddedSubtitle(id: String?) {
        activeEmbeddedSubtitleID = id
        guard let loader, let handle = mpvHandle else { return }
        _ = loader.setPropertyString(handle, name: "sid", value: id ?? "no")
    }

    public func applyAudioDSPSettings(_ settings: AudioDSPSettings) {
        currentDSPSettings = settings
        guard let loader, let handle = mpvHandle else { return }
        applyDSPToHandle(loader: loader, handle: handle)
    }

    public func setAudioOutputDevice(uid: String?) {
        let normalized = (uid?.isEmpty == false) ? uid : nil
        currentAudioDeviceUID = normalized
        guard let loader, let handle = mpvHandle else { return }
        applyAudioOutputDeviceToHandle(loader: loader, handle: handle, uid: normalized)
    }

    public func stop() {
        loadGeneration &+= 1
        startupDeadlineTask?.cancel()
        startupDeadlineTask = nil
        pendingLoadFallbackTask?.cancel()
        pendingLoadFallbackTask = nil
        pendingLoad = nil

        // Order invariant (render.h): ALWAYS free render context before mpv_terminate_destroy.
        renderBridge.detach()

        if let box = wakeupBox {
            box.deactivate()
            wakeupBox = nil
        }
        if let loader, let handle = mpvHandle {
            loader.setWakeupCallbackFn(handle, nil, nil)
            loader.terminateDestroyFn(handle)
            mpvHandle = nil
        }
        if let opaque = wakeupOpaque {
            Unmanaged<MPVWakeupCallbackBox>.fromOpaque(opaque).release()
            wakeupOpaque = nil
        }
        if let sw = attachedSWLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sw.contents = nil
            CATransaction.commit()
        }

        currentURL = nil
        hasFileLoaded = false
        isPausedFlag = true
        isEOFFlag = false
        didEmitEOFForCurrentLoad = false
        didReportInitialTracks = false
        videoRestoreAttempts = 0
        didCreateRenderContextAfterLoad = false
        isPlayingState = false
        lastKnownTime = 0
        lastKnownDuration = 0
        naturalVideoAspectRatio = nil
        artworkData = nil
        currentTracks = []
        audioTrackOptions = []
        embeddedSubtitleOptions = []
        activeEmbeddedSubtitleID = nil
        currentMediaInfo = nil
        hasObservedBufferState = false
        lastObservedBufferPercent = 0
        if lastObservedBuffering || lastObservedBufferProgress != nil {
            lastObservedBuffering = false
            lastObservedBufferProgress = nil
            delegate?.engineDidUpdateBuffering(isBuffering: false, progress: nil)
        }
        delegate?.engineDidUpdatePlaying(false)
    }

    // MARK: - Helpers & Pure Builders (Unit-Testable)

    private func scheduleStartupDeadlineIfNeeded(url: URL, generation: UInt64) {
        startupDeadlineTask?.cancel()
        startupDeadlineTask = nil
        guard !url.isFileURL else { return }
        let waitCap = StreamStartupPolicy.startupWaitCapSeconds
        startupDeadlineTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(waitCap))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  let loader = self.loader,
                  let handle = self.mpvHandle else {
                return
            }
            self.releaseStartupBufferWaitIfNeeded(loader: loader, handle: handle, generation: generation)
        }
    }

    func releaseStartupBufferWaitIfNeeded(loader: LibMPVLoader, handle: OpaquePointer, generation: UInt64) {
        guard loadGeneration == generation,
              let url = currentURL,
              StreamStartupPolicy.shouldReleaseStartupBufferWait(
                elapsedSeconds: StreamStartupPolicy.startupWaitCapSeconds,
                isRemote: !url.isFileURL,
                didEmitFirstFrame: didEmitFirstFrameForGeneration == generation,
                pausedForCache: lastObservedBuffering,
                alreadyReleased: didReleaseStartupWaitForGeneration == generation
              ) else {
            return
        }
        didReleaseStartupWaitForGeneration = generation
        startupDeadlineTask = nil
        for (propName, propValue) in Self.startupDeadlineReleaseProperties {
            _ = loader.setPropertyString(handle, name: propName, value: propValue)
        }
    }

    nonisolated public static let startupDeadlineReleaseProperties: [(String, String)] = [
        ("cache-pause-wait", "0"),
        ("cache-pause-initial", "no")
    ]

    nonisolated public static func startupProperties(for plan: StreamStartupPlan) -> [(String, String)] {
        if !plan.mpvCacheEnabled {
            return [
                ("cache", "no"),
                ("cache-pause-initial", "no")
            ]
        }
        let waitStr = String(format: "%.1f", max(0, plan.initialCachePauseWaitSeconds))
        return [
            ("cache", "yes"),
            ("cache-secs", "15"),
            ("demuxer-readahead-secs", "10"),
            ("demuxer-max-bytes", "64MiB"),
            ("cache-pause", "yes"),
            ("cache-pause-initial", "yes"),
            ("cache-pause-wait", waitStr),
            ("hls-bitrate", plan.mpvHLSBitrate)
        ]
    }

    nonisolated public static func loadFileCommandArgs(apiVersion: UInt, target: String, startAt: Double) -> [String] {
        guard startAt.isFinite, startAt > 0.05 else {
            return ["loadfile", target, "replace"]
        }
        let startOpt = String(format: "start=%.3f", startAt)
        if apiVersion >= LibMPVLoader.loadfileIndexAPIVersion {
            return ["loadfile", target, "replace", "-1", startOpt]
        }
        return ["loadfile", target, "replace", startOpt]
    }

    nonisolated public static func buildLavfiFilter(for settings: AudioDSPSettings) -> String {
        var parts: [String] = []
        if settings.eqEnabled {
            for idx in 0..<min(AudioDSPSettings.bandCount, settings.eqBandsDB.count) {
                let gain = AudioDSPSettings.clampGainDB(settings.eqBandsDB[idx])
                if abs(gain) >= 0.05 {
                    let freq = AudioDSPSettings.bandFrequencies[idx]
                    let freqStr = (freq.rounded() == freq) ? "\(Int(freq))" : String(format: "%.2f", freq)
                    parts.append("equalizer=f=\(freqStr):t=q:w=1.414:g=\(String(format: "%.1f", gain))")
                }
            }
        }
        if settings.eqPreset == .lateNight {
            parts.append("acompressor=threshold=-20dB:ratio=4:attack=5:release=100")
        }
        guard !parts.isEmpty else { return "" }
        return "lavfi=[\(parts.joined(separator: ","))]"
    }

    private func effectiveVolumePercent() -> Double {
        max(0.0, min(200.0, currentDSPSettings.volume * currentFadeGain * 100.0))
    }

    private func applyDSPToHandle(loader: LibMPVLoader, handle: OpaquePointer) {
        _ = loader.setPropertyDouble(handle, name: "volume", value: effectiveVolumePercent())
        _ = loader.setPropertyDouble(handle, name: "audio-delay", value: Double(currentDSPSettings.delayMs) / 1000.0)
        _ = loader.setPropertyString(handle, name: "af", value: Self.buildLavfiFilter(for: currentDSPSettings))
    }

    private func applyAudioOutputDeviceToHandle(loader: LibMPVLoader, handle: OpaquePointer, uid: String?) {
        guard let uid, !uid.isEmpty else {
            _ = loader.setPropertyString(handle, name: "audio-device", value: "auto")
            return
        }
        if let rawJSON = loader.getPropertyString(handle, name: "audio-device-list"),
           let data = rawJSON.data(using: .utf8),
           let entries = try? JSONDecoder().decode([MPVAudioDeviceEntry].self, from: data),
           let match = entries.first(where: { $0.name == uid || $0.name.hasSuffix("/\(uid)") }) {
            _ = loader.setPropertyString(handle, name: "audio-device", value: match.name)
            return
        }
        _ = loader.setPropertyString(handle, name: "audio-device", value: "coreaudio/\(uid)")
    }

    // MARK: - Event Loop

    /// Synchronously drains queued `mpv_wait_event(0)` events on `@MainActor`.
    public func drainEvents() {
        wakeupBox?.markDrainComplete()
        guard let loader, let expectedHandle = mpvHandle else { return }
        let expectedGen = loadGeneration

        var needsReschedule = false
        for idx in 0..<512 {
            guard mpvHandle == expectedHandle, loadGeneration == expectedGen else {
                return
            }
            guard let evPtr = loader.waitEventFn(expectedHandle, 0) else { break }
            let ev = evPtr.assumingMemoryBound(to: MPVEvent.self).pointee
            if ev.eventID == MPVEventID.none {
                break
            }
            handleEvent(ev, loader: loader, handle: expectedHandle)
            guard mpvHandle == expectedHandle, loadGeneration == expectedGen else {
                return
            }
            if idx == 511 {
                needsReschedule = true
            }
        }
        if needsReschedule, mpvHandle == expectedHandle, loadGeneration == expectedGen {
            DispatchQueue.main.async { [weak self] in
                self?.drainEvents()
            }
        }
    }

    private func handleEvent(_ ev: MPVEvent, loader: LibMPVLoader, handle: OpaquePointer) {
        switch ev.eventID {
        case MPVEventID.fileLoaded:
            hasFileLoaded = true
            isEOFFlag = false
            didEmitEOFForCurrentLoad = false
            if didCreateRenderContextAfterLoad {
                let hasVideoTrack = currentTracks.contains(where: { $0.kind == .video })
                let voConfigured = loader.getPropertyFlag(handle, name: "vo-configured") ?? false
                if !voConfigured && (hasVideoTrack || (loader.getPropertyInt64(handle, name: "vid") ?? 0) > 0) {
                    restoreVideoTrackIfNeeded(loader: loader, handle: handle)
                } else {
                    didCreateRenderContextAfterLoad = false
                }
            }
            if let dur = loader.getPropertyDouble(handle, name: "duration"), dur.isFinite, dur > 0 {
                lastKnownDuration = dur
                delegate?.engineDidUpdateDuration(dur)
            }
            if let paused = loader.getPropertyFlag(handle, name: "pause") {
                isPausedFlag = paused
            }
            refreshTrackList(loader: loader, handle: handle)
            refreshChapterList(loader: loader, handle: handle)
            refreshAudioParams(loader: loader, handle: handle)
            syncPlayingState()
            if isSWFallbackActive && attachedSWLayer != nil {
                scheduleSoftwareFrameRender()
            }

        case MPVEventID.endFile:
            guard let dataPtr = ev.data else { return }
            let endFile = dataPtr.assumingMemoryBound(to: MPVEventEndFile.self).pointee
            switch endFile.reason {
            case MPVEndFileReason.error:
                hasFileLoaded = false
                let detail = loader.errorDescription(endFile.error)
                let msg = "libmpv failed to play media: \(detail)"
                lastError = msg
                isPlayingState = false
                delegate?.engineDidUpdatePlaying(false)
                delegate?.engineDidEncounterError(msg)
            case MPVEndFileReason.eof:
                if !didEmitEOFForCurrentLoad {
                    didEmitEOFForCurrentLoad = true
                    isEOFFlag = true
                    syncPlayingState()
                    delegate?.engineDidReachEnd()
                }
            default:
                break
            }

        case MPVEventID.propertyChange:
            guard let dataPtr = ev.data else { return }
            let prop = dataPtr.assumingMemoryBound(to: MPVEventProperty.self).pointee
            guard let namePtr = prop.name else { return }
            let propName = String(cString: namePtr)
            handlePropertyChange(name: propName, prop: prop, loader: loader, handle: handle)

        case MPVEventID.playbackRestart:
            if let paused = loader.getPropertyFlag(handle, name: "pause") {
                isPausedFlag = paused
            }
            syncPlayingState()

        default:
            break
        }
    }

    private func handlePropertyChange(
        name: String,
        prop: MPVEventProperty,
        loader: LibMPVLoader,
        handle: OpaquePointer
    ) {
        switch name {
        case "time-pos":
            guard prop.format == MPVFormat.double, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: Double.self).pointee
            if val.isFinite, val >= 0 {
                lastKnownTime = val
                delegate?.engineDidUpdateTime(val)
            }

        case "duration":
            guard prop.format == MPVFormat.double, let ptr = prop.data else { return }
            let val = ptr.assumingMemoryBound(to: Double.self).pointee
            if val.isFinite, val >= 0 {
                lastKnownDuration = val
                delegate?.engineDidUpdateDuration(val)
                emitCurrentMetadata()
            }

        case "pause":
            guard prop.format == MPVFormat.flag, let ptr = prop.data else { return }
            isPausedFlag = ptr.assumingMemoryBound(to: Int32.self).pointee != 0
            syncPlayingState()

        case "eof-reached":
            guard prop.format == MPVFormat.flag, let ptr = prop.data else { return }
            let reached = ptr.assumingMemoryBound(to: Int32.self).pointee != 0
            let prev = isEOFFlag
            isEOFFlag = reached
            if reached && !prev && !didEmitEOFForCurrentLoad {
                didEmitEOFForCurrentLoad = true
                syncPlayingState()
                delegate?.engineDidReachEnd()
            } else if !reached {
                didEmitEOFForCurrentLoad = false
                syncPlayingState()
            }

        case "track-list":
            refreshTrackList(loader: loader, handle: handle)
            if hasFileLoaded, didCreateRenderContextAfterLoad,
               currentTracks.contains(where: { $0.kind == .video }),
               !(loader.getPropertyFlag(handle, name: "vo-configured") ?? false) {
                restoreVideoTrackIfNeeded(loader: loader, handle: handle)
            }

        case "chapter-list":
            refreshChapterList(loader: loader, handle: handle)

        case "audio-params":
            refreshAudioParams(loader: loader, handle: handle)

        case "paused-for-cache":
            guard prop.format == MPVFormat.flag, let ptr = prop.data,
                  let url = currentURL, !url.isFileURL else { return }
            let paused = ptr.assumingMemoryBound(to: Int32.self).pointee != 0
            lastObservedBuffering = paused
            if !paused && didEmitFirstFrameForGeneration == loadGeneration {
                startupDeadlineTask?.cancel()
                startupDeadlineTask = nil
            }
            delegate?.engineDidUpdateBuffering(isBuffering: paused, progress: paused ? lastObservedBufferProgress : nil)

        case "cache-buffering-state":
            guard let ptr = prop.data, let url = currentURL, !url.isFileURL else { return }
            let rawPct: Double
            if prop.format == MPVFormat.int64 {
                rawPct = Double(ptr.assumingMemoryBound(to: Int64.self).pointee)
            } else if prop.format == MPVFormat.double {
                rawPct = ptr.assumingMemoryBound(to: Double.self).pointee
            } else {
                return
            }
            guard rawPct.isFinite else { return }
            let clampedPct = max(0, min(100, Int(rawPct.rounded())))
            hasObservedBufferState = true
            lastObservedBufferPercent = clampedPct
            let normalized = max(0.0, min(1.0, rawPct / 100.0))
            lastObservedBufferProgress = normalized
            if lastObservedBuffering || rawPct < 100.0 {
                delegate?.engineDidUpdateBuffering(isBuffering: lastObservedBuffering, progress: normalized)
            }

        case "cache-speed":
            guard let ptr = prop.data, let url = currentURL, !url.isFileURL else { return }
            let bytesPerSec: Double
            if prop.format == MPVFormat.int64 {
                bytesPerSec = Double(ptr.assumingMemoryBound(to: Int64.self).pointee)
            } else if prop.format == MPVFormat.double {
                bytesPerSec = ptr.assumingMemoryBound(to: Double.self).pointee
            } else {
                return
            }
            let bitsPerSec = bytesPerSec * 8.0
            if StreamStartupPolicy.shouldRecordCacheSpeedSample(
                pausedForCache: lastObservedBuffering,
                hasObservedBufferState: hasObservedBufferState,
                bufferPercent: lastObservedBufferPercent,
                bitsPerSecond: bitsPerSec
            ) {
                delegate?.engineDidObserveThroughput(bitsPerSecond: bitsPerSec, host: url.host)
            }

        default:
            break
        }
    }

    private func syncPlayingState() {
        let next = hasFileLoaded && !isPausedFlag && !isEOFFlag
        if isPlayingState != next {
            isPlayingState = next
            delegate?.engineDidUpdatePlaying(next)
        }
    }

    private func refreshTrackList(loader: LibMPVLoader, handle: OpaquePointer) {
        guard let json = loader.getPropertyString(handle, name: "track-list"),
              let data = json.data(using: .utf8),
              let rawTracks = try? JSONDecoder().decode([MPVTrackEntry].self, from: data) else {
            return
        }

        var parsedTracks: [MediaTrack] = []
        var audioOpts: [AudioTrackOption] = []
        var subOpts: [EmbeddedSubtitleOption] = []
        var activeSubID: String?
        var width: Int?
        var height: Int?
        var par: Double?
        var firstAudioCodec: String?

        for entry in rawTracks {
            let formattedLang = TrackLanguageFormatter.languageName(for: entry.lang)
            let formattedCodec = TrackLanguageFormatter.codecLabel(for: entry.codec) ?? entry.codec?.uppercased()

            switch entry.type {
            case "video":
                if width == nil, let w = entry.demuxW, let h = entry.demuxH, w > 0, h > 0 {
                    width = w
                    height = h
                    par = entry.demuxPAR
                }
                let title: String
                if let tier = TrackLanguageFormatter.resolutionTier(width: entry.demuxW, height: entry.demuxH) {
                    title = formattedCodec.map { "\(tier) · \($0)" } ?? tier
                } else {
                    title = entry.title ?? formattedCodec ?? "Video \(entry.id)"
                }
                parsedTracks.append(
                    MediaTrack(
                        id: "v:\(entry.id)",
                        kind: .video,
                        title: title,
                        language: entry.lang,
                        codec: formattedCodec,
                        isDefault: entry.isDefault ?? false
                    )
                )

            case "audio":
                if firstAudioCodec == nil {
                    firstAudioCodec = formattedCodec
                }
                let displayName: String
                if let t = entry.title, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    displayName = formattedLang.map { "\($0) · \(t)" } ?? t
                } else if let formattedLang {
                    displayName = formattedLang
                } else if audioOpts.isEmpty {
                    displayName = formattedCodec.map { "Default Audio (\($0))" } ?? "Default Audio"
                } else {
                    displayName = formattedCodec.map { "Track \(audioOpts.count + 1) (\($0))" } ?? "Track \(audioOpts.count + 1)"
                }
                let idStr = "\(entry.id)"
                audioOpts.append(
                    AudioTrackOption(
                        id: idStr,
                        displayName: displayName,
                        languageCode: TrackLanguageFormatter.normalizedLanguageTag(entry.lang),
                        isSelected: entry.selected ?? false
                    )
                )
                parsedTracks.append(
                    MediaTrack(
                        id: "a:\(entry.id)",
                        kind: .audio,
                        title: displayName,
                        language: entry.lang,
                        codec: formattedCodec,
                        isDefault: entry.isDefault ?? false
                    )
                )

            case "sub":
                if entry.external == true {
                    continue
                }
                var displayName = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if displayName.isEmpty {
                    displayName = formattedLang ?? "Subtitle \(subOpts.count + 1)"
                }
                if entry.forced == true && !displayName.localizedCaseInsensitiveContains("forced") {
                    displayName = "\(displayName) · Forced"
                }
                let idStr = "\(entry.id)"
                if entry.selected == true {
                    activeSubID = idStr
                }
                subOpts.append(
                    EmbeddedSubtitleOption(
                        id: idStr,
                        displayName: displayName,
                        languageCode: TrackLanguageFormatter.normalizedLanguageTag(entry.lang),
                        isDefault: entry.isDefault ?? false,
                        isForced: entry.forced ?? false
                    )
                )
                parsedTracks.append(
                    MediaTrack(
                        id: "s:\(entry.id)",
                        kind: .subtitle,
                        title: displayName,
                        language: entry.lang,
                        codec: formattedCodec,
                        isDefault: entry.isDefault ?? false
                    )
                )

            default:
                break
            }
        }

        currentVideoWidth = width
        currentVideoHeight = height
        if let w = width, let h = height, w > 0, h > 0 {
            let safePAR = (par.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }) ?? 1.0
            naturalVideoAspectRatio = (Double(w) * safePAR) / Double(h)
        }
        if let firstAudioCodec {
            currentAudioCodec = firstAudioCodec
        }
        currentTracks = parsedTracks
        audioTrackOptions = audioOpts
        embeddedSubtitleOptions = subOpts
        activeEmbeddedSubtitleID = activeSubID
        emitCurrentMetadata()

        if hasFileLoaded || !rawTracks.isEmpty {
            didReportInitialTracks = true
            delegate?.engineDidUpdateTrackOptions(
                audio: audioTrackOptions,
                embeddedSubtitles: embeddedSubtitleOptions,
                activeEmbeddedSubtitleID: activeSubID
            )
        }
    }

    private func refreshChapterList(loader: LibMPVLoader, handle: OpaquePointer) {
        guard let json = loader.getPropertyString(handle, name: "chapter-list"),
              let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([MPVChapterEntry].self, from: data) else {
            return
        }
        var chapters: [MediaChapter] = []
        chapters.reserveCapacity(raw.count)
        for (idx, item) in raw.enumerated() {
            let start = max(0, item.time ?? 0)
            let end: Double
            if idx + 1 < raw.count, let nextTime = raw[idx + 1].time, nextTime.isFinite {
                end = max(start, nextTime)
            } else {
                end = max(start, lastKnownDuration)
            }
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            chapters.append(
                MediaChapter(
                    id: idx,
                    title: (title?.isEmpty == false) ? title! : "Chapter \(idx + 1)",
                    startTime: start,
                    endTime: end
                )
            )
        }
        delegate?.engineDidUpdateChapters(chapters)
    }

    private func refreshAudioParams(loader: LibMPVLoader, handle: OpaquePointer) {
        guard let json = loader.getPropertyString(handle, name: "audio-params"),
              let data = json.data(using: .utf8),
              let params = try? JSONDecoder().decode(MPVAudioParamsEntry.self, from: data) else {
            return
        }
        if let sr = params.samplerate, sr > 0 {
            currentAudioSampleRate = Double(sr)
        }
        if let ch = params.channelCount, ch > 0 {
            currentAudioChannels = ch
        }
        emitCurrentMetadata()
    }

    private func emitCurrentMetadata() {
        guard let url = currentURL else { return }
        let ext = url.pathExtension.uppercased()
        let fileSize = url.isFileURL
            ? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            : nil
        let info = MediaInfo(
            url: url,
            title: Self.fallbackTitle(for: url),
            container: ext.isEmpty && !url.isFileURL ? "STREAM" : ext,
            duration: lastKnownDuration,
            resolutionWidth: currentVideoWidth,
            resolutionHeight: currentVideoHeight,
            fileSizeBytes: fileSize,
            sampleRateHz: currentAudioSampleRate,
            channelCount: currentAudioChannels,
            audioCodec: currentAudioCodec
        )
        currentMediaInfo = info
        delegate?.engineDidUpdateMetadata(info: info, tracks: currentTracks)
    }

    private static func fallbackTitle(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        if !stem.isEmpty && stem != "/" {
            return stem
        }
        return url.host ?? url.absoluteString
    }
}

private struct MPVTrackEntry: Decodable {
    let id: Int
    let type: String
    let codec: String?
    let lang: String?
    let title: String?
    let selected: Bool?
    let isDefault: Bool?
    let forced: Bool?
    let external: Bool?
    let demuxW: Int?
    let demuxH: Int?
    let demuxPAR: Double?

    enum CodingKeys: String, CodingKey {
        case id, type, codec, lang, title, selected, forced, external
        case isDefault = "default"
        case demuxW = "demux-w"
        case demuxH = "demux-h"
        case demuxPAR = "demux-par"
    }
}

private struct MPVChapterEntry: Decodable {
    let title: String?
    let time: Double?
}

private struct MPVAudioParamsEntry: Decodable {
    let samplerate: Int?
    let channelCount: Int?

    enum CodingKeys: String, CodingKey {
        case samplerate
        case channelCount = "channel-count"
    }
}

private struct MPVAudioDeviceEntry: Decodable {
    let name: String
}
