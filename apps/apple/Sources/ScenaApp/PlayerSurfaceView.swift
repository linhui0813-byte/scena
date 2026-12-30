import AVFoundation
import AppKit
import os
import QuartzCore
import ScenaEngine
import SwiftUI

/// Lightweight dual-backend video host view — `AVPlayerLayer` for AVFoundation,
/// `MPVVideoLayer` (`CAOpenGLLayer` + SW `CALayer` fallback) for libmpv.
/// Zero NSWindow manipulation and zero reparenting.
public struct PlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    let activeBackendKind: BackendKind
    let mpvBackend: LibMPVBackend?
    let singleClickPauseEnabled: Bool
    let videoTransform: VideoTransform
    let naturalAspectRatio: Double?
    let onSingleClick: (() -> Void)?
    let onDoubleClick: ((NSWindow?) -> Void)?
    let onPlayPause: (() -> Void)?
    let onSkip: ((Double) -> Void)?
    let onFirstVideoFrameReady: (() -> Void)?
    let contextMenuBuilder: (() -> NSMenu?)?

    public init(
        player: AVPlayer,
        activeBackendKind: BackendKind = .avFoundation,
        mpvBackend: LibMPVBackend? = nil,
        singleClickPauseEnabled: Bool = true,
        videoTransform: VideoTransform = .identity,
        naturalAspectRatio: Double? = nil,
        onSingleClick: (() -> Void)? = nil,
        onDoubleClick: ((NSWindow?) -> Void)? = nil,
        onPlayPause: (() -> Void)? = nil,
        onSkip: ((Double) -> Void)? = nil,
        onFirstVideoFrameReady: (() -> Void)? = nil,
        contextMenuBuilder: (() -> NSMenu?)? = nil
    ) {
        self.player = player
        self.activeBackendKind = activeBackendKind
        self.mpvBackend = mpvBackend
        self.singleClickPauseEnabled = singleClickPauseEnabled
        self.videoTransform = videoTransform
        self.naturalAspectRatio = naturalAspectRatio
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        self.onPlayPause = onPlayPause
        self.onSkip = onSkip
        self.onFirstVideoFrameReady = onFirstVideoFrameReady
        self.contextMenuBuilder = contextMenuBuilder
    }

    public func makeNSView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.playerLayer.player = player
        view.singleClickPauseEnabled = singleClickPauseEnabled
        view.onFirstVideoFrameReady = onFirstVideoFrameReady
        view.applyBackend(activeBackendKind, mpvBackend: mpvBackend)
        view.applyTransform(videoTransform, naturalAspectRatio: naturalAspectRatio)
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onPlayPause = onPlayPause
        view.onSkip = onSkip
        view.contextMenuBuilder = contextMenuBuilder
        return view
    }

    public func updateNSView(_ nsView: PlayerLayerContainerView, context: Context) {
        let playerChanged = nsView.playerLayer.player !== player
        if playerChanged {
            nsView.playerLayer.player = player
        }
        let itemChanged = nsView.observeCurrentItemChange(player.currentItem)
        if playerChanged && !itemChanged {
            nsView.bumpDisplayReadyGeneration()
        }
        nsView.singleClickPauseEnabled = singleClickPauseEnabled
        nsView.onFirstVideoFrameReady = onFirstVideoFrameReady
        nsView.applyBackend(activeBackendKind, mpvBackend: mpvBackend)
        if itemChanged,
           activeBackendKind == .avFoundation,
           nsView.playerLayer.isReadyForDisplay,
           player.currentItem?.status == .readyToPlay {
            onFirstVideoFrameReady?()
        }
        nsView.applyTransform(videoTransform, naturalAspectRatio: naturalAspectRatio)
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onPlayPause = onPlayPause
        nsView.onSkip = onSkip
        nsView.contextMenuBuilder = contextMenuBuilder
    }

    public static func dismantleNSView(_ nsView: PlayerLayerContainerView, coordinator: ()) {
        nsView.detachMPVIfNeeded()
    }
}

public final class PlayerLayerContainerView: NSView {
    public let playerLayer = AVPlayerLayer()
    public let mpvLayer = MPVVideoLayer()
    public let mpvSoftwareLayer = CALayer()
    public var singleClickPauseEnabled: Bool = true
    public var onSingleClick: (() -> Void)?
    public var onDoubleClick: ((NSWindow?) -> Void)?
    public var onPlayPause: (() -> Void)?
    public var onSkip: ((Double) -> Void)?
    public var onFirstVideoFrameReady: (() -> Void)?
    public var contextMenuBuilder: (() -> NSMenu?)?

    private var pendingSingleClickTask: Task<Void, Never>?
    private var readyForDisplayObservation: NSKeyValueObservation?
    private var currentItemStatusObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var mpvSurfaceDetachedObserver: NSObjectProtocol?
    private var isDetachingMPV: Bool = false
    private weak var lastObservedItem: AVPlayerItem?
    private let displayReadyGenerationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private var lastTransform: VideoTransform = .identity
    private var lastNaturalAspectRatio: Double?
    private var activeBackendKind: BackendKind = .avFoundation
    private weak var boundMPVBackend: LibMPVBackend?
    private var ownershipToken: UInt64 = 0

    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.black.cgColor
        rootLayer.masksToBounds = true
        self.layer = rootLayer

        playerLayer.videoGravity = .resizeAspect
        playerLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        rootLayer.addSublayer(playerLayer)

        mpvLayer.isHidden = true
        mpvLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        rootLayer.addSublayer(mpvLayer)

        mpvSoftwareLayer.isHidden = true
        mpvSoftwareLayer.backgroundColor = NSColor.black.cgColor
        mpvSoftwareLayer.contentsGravity = .resizeAspect
        mpvSoftwareLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        rootLayer.addSublayer(mpvSoftwareLayer)

        readyForDisplayObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard let self, layer.isReadyForDisplay else { return }
            let observedGeneration = self.displayReadyGenerationLock.withLock { $0 }
            let observedItemID = layer.player?.currentItem.map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let currentGeneration = self.displayReadyGenerationLock.withLock { $0 }
                let currentItem = self.playerLayer.player?.currentItem
                let currentItemID = currentItem.map(ObjectIdentifier.init)
                guard Self.shouldNotifyFirstVideoFrame(
                    isReadyForDisplay: self.playerLayer.isReadyForDisplay,
                    itemStatus: currentItem?.status ?? .unknown,
                    backendKind: self.activeBackendKind,
                    expectedItemID: observedItemID,
                    currentItemID: currentItemID,
                    expectedGeneration: observedGeneration,
                    currentGeneration: currentGeneration
                ) else {
                    return
                }
                self.onFirstVideoFrameReady?()
            }
        }
    }

    public static func shouldNotifyFirstVideoFrame(
        isReadyForDisplay: Bool,
        backendKind: BackendKind,
        expectedItem: AVPlayerItem?,
        currentItem: AVPlayerItem?,
        expectedGeneration: UInt64,
        currentGeneration: UInt64
    ) -> Bool {
        shouldNotifyFirstVideoFrame(
            isReadyForDisplay: isReadyForDisplay,
            itemStatus: .readyToPlay,
            backendKind: backendKind,
            expectedItemID: expectedItem.map(ObjectIdentifier.init),
            currentItemID: currentItem.map(ObjectIdentifier.init),
            expectedGeneration: expectedGeneration,
            currentGeneration: currentGeneration
        )
    }

    public static func shouldNotifyFirstVideoFrame(
        isReadyForDisplay: Bool,
        itemStatus: AVPlayerItem.Status,
        backendKind: BackendKind,
        expectedItemID: ObjectIdentifier?,
        currentItemID: ObjectIdentifier?,
        expectedGeneration: UInt64,
        currentGeneration: UInt64
    ) -> Bool {
        guard isReadyForDisplay,
              itemStatus == .readyToPlay,
              backendKind == .avFoundation,
              expectedGeneration == currentGeneration,
              expectedItemID == currentItemID else {
            return false
        }
        return true
    }

    func bumpDisplayReadyGeneration() {
        displayReadyGenerationLock.withLock { $0 &+= 1 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pendingSingleClickTask?.cancel()
        readyForDisplayObservation?.invalidate()
        currentItemStatusObservation?.invalidate()
        if let token = mpvSurfaceDetachedObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func observeCurrentItemChange(_ item: AVPlayerItem?) -> Bool {
        let changed = lastObservedItem !== item
        if changed {
            lastObservedItem = item
            bumpDisplayReadyGeneration()
            currentItemStatusObservation?.invalidate()
            if let item {
                let observedGeneration = displayReadyGenerationLock.withLock { $0 }
                let observedItemID = ObjectIdentifier(item)
                currentItemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                    guard observedItem.status == .readyToPlay else { return }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let currentGeneration = self.displayReadyGenerationLock.withLock { $0 }
                        let currentItem = self.playerLayer.player?.currentItem
                        guard Self.shouldNotifyFirstVideoFrame(
                            isReadyForDisplay: self.playerLayer.isReadyForDisplay,
                            itemStatus: currentItem?.status ?? .unknown,
                            backendKind: self.activeBackendKind,
                            expectedItemID: observedItemID,
                            currentItemID: currentItem.map(ObjectIdentifier.init),
                            expectedGeneration: observedGeneration,
                            currentGeneration: currentGeneration
                        ) else {
                            return
                        }
                        self.onFirstVideoFrameReady?()
                    }
                }
            } else {
                currentItemStatusObservation = nil
            }
        }
        return changed
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let scale = window?.backingScaleFactor ?? 1.0
        mpvLayer.contentsScale = scale
        mpvSoftwareLayer.contentsScale = scale
        if window == nil {
            detachMPVIfNeeded()
        } else if activeBackendKind == .libmpv, let mpv = boundMPVBackend {
            ownershipToken = mpv.attachSurface(
                glLayer: mpvLayer,
                softwareLayer: mpvSoftwareLayer,
                owner: self,
                aspectFill: lastTransform.aspect == .fill
            )
            mpv.notifySurfaceDidResize(size: bounds.size)
        }
    }

    public override func layout() {
        super.layout()
        updatePlayerLayerFrameAndTransform()
        if activeBackendKind == .libmpv {
            boundMPVBackend?.notifySurfaceDidResize(size: bounds.size)
        }
    }

    public func applyBackend(_ kind: BackendKind, mpvBackend: LibMPVBackend?) {
        let backendChanged = (activeBackendKind != kind) || (boundMPVBackend !== mpvBackend)
        if backendChanged {
            bumpDisplayReadyGeneration()
        }
        if backendChanged && activeBackendKind == .libmpv && kind != .libmpv {
            boundMPVBackend?.detachSurface(owner: self)
        }
        activeBackendKind = kind
        if boundMPVBackend !== mpvBackend {
            if let token = mpvSurfaceDetachedObserver {
                NotificationCenter.default.removeObserver(token)
                mpvSurfaceDetachedObserver = nil
            }
            boundMPVBackend = mpvBackend
            if let mpvBackend {
                mpvSurfaceDetachedObserver = NotificationCenter.default.addObserver(
                    forName: LibMPVBackend.surfaceDetachedNotification,
                    object: mpvBackend,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.reclaimMPVSurfaceIfNeeded()
                    }
                }
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.isHidden = (kind == .libmpv)
        if kind != .libmpv {
            mpvLayer.isHidden = true
            mpvSoftwareLayer.isHidden = true
        }
        CATransaction.commit()

        if kind == .libmpv, let mpv = mpvBackend, window != nil {
            let canClaim = !mpv.hasActiveSurfaceOwner()
                || (backendChanged && window?.isKeyWindow == true)
            if canClaim {
                let scale = window?.backingScaleFactor ?? 1.0
                mpvLayer.contentsScale = scale
                mpvSoftwareLayer.contentsScale = scale
                ownershipToken = mpv.attachSurface(
                    glLayer: mpvLayer,
                    softwareLayer: mpvSoftwareLayer,
                    owner: self,
                    aspectFill: lastTransform.aspect == .fill
                )
            }
        }
        updatePlayerLayerFrameAndTransform()
        if backendChanged && kind == .avFoundation && playerLayer.isReadyForDisplay {
            onFirstVideoFrameReady?()
        }
    }

    public func reclaimMPVSurfaceIfNeeded() {
        guard !isDetachingMPV,
              window != nil,
              activeBackendKind == .libmpv,
              let mpv = boundMPVBackend,
              !mpv.hasActiveSurfaceOwner() else {
            return
        }
        let scale = window?.backingScaleFactor ?? 1.0
        mpvLayer.contentsScale = scale
        mpvSoftwareLayer.contentsScale = scale
        ownershipToken = mpv.attachSurface(
            glLayer: mpvLayer,
            softwareLayer: mpvSoftwareLayer,
            owner: self,
            aspectFill: lastTransform.aspect == .fill
        )
        mpv.notifySurfaceDidResize(size: bounds.size)
    }

    public func detachMPVIfNeeded() {
        isDetachingMPV = true
        defer { isDetachingMPV = false }
        boundMPVBackend?.detachSurface(owner: self, token: ownershipToken)
        ownershipToken = 0
    }

    public func applyTransform(_ transform: VideoTransform, naturalAspectRatio: Double?) {
        if lastTransform == transform && lastNaturalAspectRatio == naturalAspectRatio {
            return
        }
        let aspectChanged = lastTransform.aspect != transform.aspect
        lastTransform = transform
        lastNaturalAspectRatio = naturalAspectRatio
        updatePlayerLayerFrameAndTransform()
        if aspectChanged && activeBackendKind == .libmpv {
            boundMPVBackend?.updateSurfaceAspectFill(transform.aspect == .fill)
        }
    }

    private func updatePlayerLayerFrameAndTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gravity: AVLayerVideoGravity = (lastTransform.aspect == .fill) ? .resizeAspectFill : .resizeAspect
        let b = bounds
        let center = CGPoint(x: b.midX, y: b.midY)
        let caTransform = lastTransform.caTransform(naturalAspectRatio: lastNaturalAspectRatio)

        playerLayer.videoGravity = gravity
        playerLayer.transform = CATransform3DIdentity
        playerLayer.bounds = CGRect(origin: .zero, size: b.size)
        playerLayer.position = center
        playerLayer.transform = caTransform

        mpvLayer.transform = CATransform3DIdentity
        mpvLayer.bounds = CGRect(origin: .zero, size: b.size)
        mpvLayer.position = center
        mpvLayer.transform = caTransform

        mpvSoftwareLayer.contentsGravity = (lastTransform.aspect == .fill) ? .resizeAspectFill : .resizeAspect
        mpvSoftwareLayer.transform = CATransform3DIdentity
        mpvSoftwareLayer.bounds = CGRect(origin: .zero, size: b.size)
        mpvSoftwareLayer.position = center
        mpvSoftwareLayer.transform = caTransform
        CATransaction.commit()
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuBuilder?()
    }

    public static func singleClickDebounceInterval(systemDoubleClickInterval: TimeInterval = NSEvent.doubleClickInterval) -> TimeInterval {
        max(0.05, min(systemDoubleClickInterval, 0.25))
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pendingSingleClickTask?.cancel()
        pendingSingleClickTask = nil

        if event.clickCount == 2 {
            onDoubleClick?(window)
            return
        }

        if event.clickCount == 1, singleClickPauseEnabled, onSingleClick != nil {
            let delay = Self.singleClickDebounceInterval()
            pendingSingleClickTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.pendingSingleClickTask = nil
                self.onSingleClick?()
            }
            return
        }

        super.mouseDown(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true {
            super.keyDown(with: event)
            return
        }
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            switch event.keyCode {
            case 49:
                onPlayPause?()
                return
            case 123:
                onSkip?(-10)
                return
            case 124:
                onSkip?(10)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }
}
