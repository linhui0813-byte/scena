import AppKit
import AVFoundation
import Foundation

public struct DisplayOption: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String

    public init(id: CGDirectDisplayID, name: String) {
        self.id = id
        self.name = name
    }
}

private final class DualHeroContentView: NSView {
    var onDismiss: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDismiss?()
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            onDismiss?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Secondary-display borderless window attaching a second `AVPlayerLayer`
/// directly to the active Hero tile's existing `AVQueuePlayer` (zero extra GPU decode).
@MainActor
public final class DualHeroWindowController {
    private var window: NSWindow?
    private var playerLayer: AVPlayerLayer?
    private weak var attachedPlayer: AVQueuePlayer?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    public var preferredDisplayID: CGDirectDisplayID?

    public var onDismissed: (() -> Void)?

    public var isPresenting: Bool {
        window?.isVisible == true
    }

    public var hasSecondaryDisplay: Bool {
        NSScreen.screens.count >= 2
    }

    public var availableDisplays: [DisplayOption] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            return DisplayOption(id: id, name: screen.localizedName)
        }
    }

    public init() {}

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    public func present(player: AVQueuePlayer?) {
        guard let player else {
            close()
            return
        }
        guard let secondary = targetScreen() else {
            close()
            return
        }

        if let window {
            window.setFrame(secondary.frame, display: true)
            if attachedPlayer !== player {
                playerLayer?.player = player
                attachedPlayer = player
            }
            startObservingScreenParameters()
            if !window.isVisible {
                window.orderFrontRegardless()
            }
            return
        }

        let contentView = DualHeroContentView(frame: secondary.frame)
        contentView.wantsLayer = true
        contentView.onDismiss = { [weak self] in
            self?.close()
            self?.onDismissed?()
        }

        let layer = AVPlayerLayer(player: player)
        layer.frame = NSRect(origin: .zero, size: secondary.frame.size)
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        contentView.layer = layer

        // faber-allow: chrome-native secondary display borderless video output attaching a second AVPlayerLayer to the existing AVQueuePlayer
        let win = NSWindow(
            contentRect: secondary.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: secondary
        )
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.backgroundColor = .black
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentView = contentView
        win.ignoresMouseEvents = false
        win.makeFirstResponder(contentView)
        win.orderFrontRegardless()

        self.window = win
        self.playerLayer = layer
        self.attachedPlayer = player
        startObservingScreenParameters()
    }

    public func close() {
        stopObservingScreenParameters()
        playerLayer?.player = nil
        attachedPlayer = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        playerLayer = nil
    }

    private func startObservingScreenParameters() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenParametersChanged()
            }
        }
    }

    private func stopObservingScreenParameters() {
        if let token = screenObserver {
            NotificationCenter.default.removeObserver(token)
            screenObserver = nil
        }
    }

    private func handleScreenParametersChanged() {
        guard let window else { return }
        guard let secondary = targetScreen() else {
            close()
            onDismissed?()
            return
        }
        window.setFrame(secondary.frame, display: true)
    }

    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard screens.count >= 2 else { return nil }
        if let preferredDisplayID,
           let matched = screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == preferredDisplayID
           }) {
            return matched
        }
        let mainID = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return screens.first { screen in
            let sid = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            return sid != mainID
        } ?? screens[1]
    }
}
