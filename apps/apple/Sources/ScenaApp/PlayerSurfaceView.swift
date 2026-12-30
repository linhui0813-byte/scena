import AVFoundation
import AppKit
import QuartzCore
import ScenaEngine
import SwiftUI

/// Lightweight AVPlayerLayer host view — zero NSWindow manipulation and zero reparenting.
/// Supports debounced single-click play/pause, instant double-click action, and compositor-only `VideoTransform`.
public struct PlayerSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    let singleClickPauseEnabled: Bool
    let videoTransform: VideoTransform
    let naturalAspectRatio: Double?
    let onSingleClick: (() -> Void)?
    let onDoubleClick: ((NSWindow?) -> Void)?
    let onPlayPause: (() -> Void)?
    let onSkip: ((Double) -> Void)?
    let contextMenuBuilder: (() -> NSMenu?)?

    public init(
        player: AVPlayer,
        singleClickPauseEnabled: Bool = true,
        videoTransform: VideoTransform = .identity,
        naturalAspectRatio: Double? = nil,
        onSingleClick: (() -> Void)? = nil,
        onDoubleClick: ((NSWindow?) -> Void)? = nil,
        onPlayPause: (() -> Void)? = nil,
        onSkip: ((Double) -> Void)? = nil,
        contextMenuBuilder: (() -> NSMenu?)? = nil
    ) {
        self.player = player
        self.singleClickPauseEnabled = singleClickPauseEnabled
        self.videoTransform = videoTransform
        self.naturalAspectRatio = naturalAspectRatio
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        self.onPlayPause = onPlayPause
        self.onSkip = onSkip
        self.contextMenuBuilder = contextMenuBuilder
    }

    public func makeNSView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.playerLayer.player = player
        view.singleClickPauseEnabled = singleClickPauseEnabled
        view.applyTransform(videoTransform, naturalAspectRatio: naturalAspectRatio)
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onPlayPause = onPlayPause
        view.onSkip = onSkip
        view.contextMenuBuilder = contextMenuBuilder
        return view
    }

    public func updateNSView(_ nsView: PlayerLayerContainerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.singleClickPauseEnabled = singleClickPauseEnabled
        nsView.applyTransform(videoTransform, naturalAspectRatio: naturalAspectRatio)
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onPlayPause = onPlayPause
        nsView.onSkip = onSkip
        nsView.contextMenuBuilder = contextMenuBuilder
    }
}

public final class PlayerLayerContainerView: NSView {
    public let playerLayer = AVPlayerLayer()
    public var singleClickPauseEnabled: Bool = true
    public var onSingleClick: (() -> Void)?
    public var onDoubleClick: ((NSWindow?) -> Void)?
    public var onPlayPause: (() -> Void)?
    public var onSkip: ((Double) -> Void)?
    public var contextMenuBuilder: (() -> NSMenu?)?

    private var pendingSingleClickTask: Task<Void, Never>?
    private var lastTransform: VideoTransform = .identity
    private var lastNaturalAspectRatio: Double?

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pendingSingleClickTask?.cancel()
    }

    public override func layout() {
        super.layout()
        updatePlayerLayerFrameAndTransform()
    }

    public func applyTransform(_ transform: VideoTransform, naturalAspectRatio: Double?) {
        if lastTransform == transform && lastNaturalAspectRatio == naturalAspectRatio {
            return
        }
        lastTransform = transform
        lastNaturalAspectRatio = naturalAspectRatio
        updatePlayerLayerFrameAndTransform()
    }

    private func updatePlayerLayerFrameAndTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.videoGravity = (lastTransform.aspect == .fill) ? .resizeAspectFill : .resizeAspect
        playerLayer.transform = CATransform3DIdentity
        let b = bounds
        playerLayer.bounds = CGRect(origin: .zero, size: b.size)
        playerLayer.position = CGPoint(x: b.midX, y: b.midY)
        playerLayer.transform = lastTransform.caTransform(naturalAspectRatio: lastNaturalAspectRatio)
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
