import AppKit
import os
import ScenaDesignSystem
import SwiftUI

private let titlebarFadeLogger = Logger(subsystem: "com.scenaplayer.app", category: "TitlebarFade")

/// Fades the real native AppKit titlebar container during idle edge-to-edge playback and syncs
/// window-level `.darkAqua` appearance strictly on Cinema / Video Wall / Mini-Player stages.
/// Leaves window chrome, toolbar style, styleMask, and full-screen presentation untouched.
struct CinemaTitlebarFadeBridge: NSViewRepresentable {
    let fadesNativeTitlebar: Bool
    let usesDarkStageAppearance: Bool
    let reduceMotion: Bool

    init(
        fadesNativeTitlebar: Bool,
        usesDarkStageAppearance: Bool = false,
        reduceMotion: Bool
    ) {
        self.fadesNativeTitlebar = fadesNativeTitlebar
        self.usesDarkStageAppearance = usesDarkStageAppearance
        self.reduceMotion = reduceMotion
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            fadesNativeTitlebar: fadesNativeTitlebar,
            usesDarkStageAppearance: usesDarkStageAppearance,
            reduceMotion: reduceMotion
        )
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        let coordinator = context.coordinator
        view.onWindowChanged = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        let coordinator = context.coordinator
        coordinator.fadesNativeTitlebar = fadesNativeTitlebar
        coordinator.usesDarkStageAppearance = usesDarkStageAppearance
        coordinator.reduceMotion = reduceMotion
        coordinator.attach(to: nsView.window)
        coordinator.apply(animated: true)
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.onWindowChanged = nil
        coordinator.cleanup()
    }

    final class AnchorView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator {
        var fadesNativeTitlebar: Bool
        var usesDarkStageAppearance: Bool
        var reduceMotion: Bool

        private weak var attachedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var isEnteringFullScreen = false
        private var lastTargetHidden: Bool?
        private var lastAppliedDarkStage: Bool?
        private var loggedWindowID: ObjectIdentifier?

        init(fadesNativeTitlebar: Bool, usesDarkStageAppearance: Bool, reduceMotion: Bool) {
            self.fadesNativeTitlebar = fadesNativeTitlebar
            self.usesDarkStageAppearance = usesDarkStageAppearance
            self.reduceMotion = reduceMotion
        }

        isolated deinit {
            cleanup()
        }

        func attach(to window: NSWindow?) {
            guard window !== attachedWindow else { return }
            if let previous = attachedWindow {
                restoreImmediately(in: previous)
            }
            removeObservers()
            attachedWindow = window
            lastTargetHidden = nil
            lastAppliedDarkStage = nil
            isEnteringFullScreen = window?.styleMask.contains(.fullScreen) ?? false

            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let win = self.attachedWindow else { return }
                        self.isEnteringFullScreen = true
                        self.restoreTitlebarAlpha(in: win)
                    }
                }
            )
            observers.append(
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.isEnteringFullScreen = false
                        self.lastTargetHidden = nil
                        self.apply(animated: true)
                    }
                }
            )
            apply(animated: false)
        }

        func apply(animated: Bool) {
            guard let window = attachedWindow else { return }
            applyWindowAppearance(in: window)

            let targets = resolveTargets(in: window)
            guard !targets.isEmpty else { return }

            let isFullScreen = isEnteringFullScreen || window.styleMask.contains(.fullScreen)
            let shouldHide = fadesNativeTitlebar && !isFullScreen
            if lastTargetHidden == shouldHide { return }
            lastTargetHidden = shouldHide

            let targetAlpha: CGFloat = shouldHide ? 0.0 : 1.0
            let duration: TimeInterval = (!animated || reduceMotion || isFullScreen) ? 0.0 : ScenaTokens.Motion.baseSeconds
            setAlpha(targetAlpha, on: targets, duration: duration)
        }

        func cleanup() {
            removeObservers()
            if let window = attachedWindow {
                restoreImmediately(in: window)
            }
            attachedWindow = nil
            lastTargetHidden = nil
            lastAppliedDarkStage = nil
        }

        private func applyWindowAppearance(in window: NSWindow) {
            guard lastAppliedDarkStage != usesDarkStageAppearance else { return }
            lastAppliedDarkStage = usesDarkStageAppearance
            window.appearance = usesDarkStageAppearance ? NSAppearance(named: .darkAqua) : nil
        }

        private func restoreImmediately(in window: NSWindow) {
            restoreTitlebarAlpha(in: window)
            window.appearance = nil
            lastAppliedDarkStage = false
        }

        private func restoreTitlebarAlpha(in window: NSWindow) {
            let targets = resolveTargets(in: window)
            guard !targets.isEmpty else { return }
            lastTargetHidden = false
            setAlpha(1.0, on: targets, duration: 0.0)
        }

        private func setAlpha(_ alpha: CGFloat, on targets: [NSView], duration: TimeInterval) {
            if duration <= 0.0 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.0
                    for view in targets {
                        view.alphaValue = alpha
                    }
                }
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                for view in targets {
                    view.animator().alphaValue = alpha
                }
            }
        }

        private func resolveTargets(in window: NSWindow) -> [NSView] {
            if let closeButton = window.standardWindowButton(.closeButton) {
                var current: NSView? = closeButton.superview
                var chain: [String] = [NSStringFromClass(type(of: closeButton))]
                while let view = current {
                    let className = NSStringFromClass(type(of: view))
                    chain.append(className)
                    if className.contains("TitlebarContainer"), view !== window.contentView {
                        logResolution(window: window, mode: "container:\(className)", chain: chain)
                        return [view]
                    }
                    current = view.superview
                }
                logResolution(window: window, mode: "fallback:trafficLights", chain: chain)
            }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            return buttons
        }

        private func logResolution(window: NSWindow, mode: String, chain: [String]) {
            let windowID = ObjectIdentifier(window)
            guard loggedWindowID != windowID else { return }
            loggedWindowID = windowID
            let hierarchy = chain.joined(separator: " -> ")
            titlebarFadeLogger.info("Titlebar fade target=\(mode, privacy: .public) chain=\(hierarchy, privacy: .public)")
        }

        private func removeObservers() {
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
            observers.removeAll()
        }
    }
}
