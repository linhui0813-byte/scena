import AppKit
import Foundation
import Observation
import ScenaDesignSystem

/// Reactive tray icon state consumed by SwiftUI `MenuBarExtra(.window)` so there is strictly one Scena tray icon.
@MainActor
@Observable
public final class TrayIconState {
    public var trayImage: NSImage
    public var statusText: String
    public var isPlaying: Bool

    public init(
        trayImage: NSImage,
        statusText: String = ScenaLocalized.statusReady,
        isPlaying: Bool = false
    ) {
        self.trayImage = trayImage
        self.statusText = statusText
        self.isPlaying = isPlaying
    }
}

/// Owns Scena's animated monochrome template tray icon state (strictly tray-only; Dock/app icon stays static).
/// Driven by `AppModel.isAnyMediaPlaying` (Cinema, TubeWall, and streaming web channels) plus bounded
/// decorative launch/window-restore pulses, gated by Reduce Motion and Low Power Mode, with pre-rendered
/// cached frames for zero per-frame allocations during playback.
@MainActor
final class ScenaIconPresenceController: NSObject {
    private let renderer: ScenaIconRenderer
    let trayIconState: TrayIconState
    private weak var appModel: AppModel?
    private var openMainWindowFallback: (() -> Void)?
    private var animationTask: Task<Void, Never>?
    private var isStarted = false
    private var isObservingPlayback = false
    private var hasAppliedStaticOnce = false
    private var isScreenSleeping = false
    private var isSessionInactive = false
    private(set) var isAnyWindowFullScreen = false
    private var enteringFullScreenWindowID: ObjectIdentifier?
    private var fullScreenEnterTimeoutTask: Task<Void, Never>?
    private var activeTrayFrames: [NSImage]?
    private(set) var activeTrayStyle: TrayAnimationStyle = .buildEcho
    private var lastMenuBarIconVisible: Bool?
    private var isMenuBarIconVisible: Bool { appModel?.showMenuBarIcon != false }
    var hasLoadedTrayFrames: Bool { renderer.hasLoadedTrayFrames }
    private var motionState = IconPresenceMotionState()
    private var isSuspendedBySystem: Bool { isScreenSleeping || isSessionInactive || isAnyWindowFullScreen }
    private(set) var currentPolicy = IconPresencePolicy.resolve(
        isPlaying: false,
        reduceMotion: false,
        lowPowerMode: false
    )
    var motionMode: IconMotionMode { motionState.mode }
    var currentFrameIndex: Int { motionState.frameIndex }
    private(set) var currentDockImage: NSImage?
    private(set) var currentTrayImage: NSImage?
    var isAnimating: Bool { animationTask != nil }

    init(resourcesURL: URL? = ScenaIconRenderer.defaultResourcesURL()) {
        let renderer = ScenaIconRenderer(resourcesURL: resourcesURL)
        self.renderer = renderer
        self.trayIconState = TrayIconState(trayImage: renderer.staticReelTrayImage())
        super.init()
    }

    func bind(appModel: AppModel) {
        self.appModel = appModel
        if isStarted {
            isObservingPlayback = false
            syncAndTrack()
        }
    }

    func setOpenMainWindowFallback(_ handler: @escaping () -> Void) {
        openMainWindowFallback = handler
    }

    func start(appModel: AppModel? = nil) {
        if let appModel { self.appModel = appModel }
        guard !isStarted else {
            isObservingPlayback = false
            syncAndTrack()
            return
        }
        isStarted = true
        isAnyWindowFullScreen = Self.hasActiveFullScreenWindow()
        lastMenuBarIconVisible = isMenuBarIconVisible
        if isMenuBarIconVisible {
            syncTrayIconImage(staticTrayImage(forPlaying: false))
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(syncFromSystem),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensDidSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensDidWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(sessionDidResignActive),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(sessionDidBecomeActive),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(powerStateChanged),
            name: .NSProcessInfoPowerStateDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillEnterFullScreen(_:)),
            name: NSWindow.willEnterFullScreenNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidEnterFullScreen(_:)),
            name: NSWindow.didEnterFullScreenNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidExitFullScreen(_:)),
            name: NSWindow.didExitFullScreenNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )

        syncAndTrack()
    }

    func teardown() {
        isStarted = false
        isObservingPlayback = false
        fullScreenEnterTimeoutTask?.cancel()
        fullScreenEnterTimeoutTask = nil
        stopAnimation()
        renderer.releaseCachedFrames()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func handleApplicationReopen(hasVisibleWindows: Bool) {
        if !hasVisibleWindows || Self.preferredMainWindow(in: NSApp.windows)?.isMiniaturized == true {
            showMainWindow()
            syncFromSystem()
            triggerDecorativePulse()
        }
    }

    func triggerDecorativePulse() {
        let style = resolvedTrayAnimationStyle()
        // Avoid eagerly decoding sprite strips while idle or when tray animation is disabled.
        guard renderer.hasLoadedTrayFrames,
              style != .off,
              isMenuBarIconVisible,
              !isSuspendedBySystem else {
            return
        }
        activeTrayStyle = style
        if motionState.triggerDecorativePulse(policy: currentPolicy) {
            startAnimationLoopIfNeeded()
        }
    }

    @objc func showMainWindow(_ sender: Any? = nil) {
        ScenaAppDelegate.cancelQuitProtectionArm()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window = Self.preferredMainWindow(in: NSApp.windows) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowFallback?()
        }
    }

    private static weak var registeredMainWindow: NSWindow?

    static func registerMainWindow(_ window: NSWindow) {
        registeredMainWindow = window
    }

    static func unregisterMainWindow(_ window: NSWindow) {
        if registeredMainWindow === window {
            registeredMainWindow = nil
        }
    }

    static func preferredMainWindow(in windows: [NSWindow]) -> NSWindow? {
        if let reg = registeredMainWindow, windows.contains(where: { $0 === reg }) {
            return reg
        }
        let excludedTokens = ["mini-player", "tray-popover-preview", "keyboard-shortcuts", "web-auth-popup"]
        let standard = windows.filter { win in
            guard !(win is NSPanel),
                  win.level == .normal,
                  (win.canBecomeMain || win.canBecomeKey) else {
                return false
            }
            if let id = win.identifier?.rawValue.lowercased(),
               excludedTokens.contains(where: { id.contains($0) }) {
                return false
            }
            return true
        }
        return standard.first(where: {
            $0.identifier?.rawValue.lowercased().contains("main") == true
        }) ?? standard.first
    }

    private func staticTrayImage(forPlaying _: Bool) -> NSImage {
        renderer.staticReelTrayImage()
    }

    private func syncTrayIconImage(_ image: NSImage) {
        guard isMenuBarIconVisible else { return }
        if trayIconState.trayImage !== image {
            trayIconState.trayImage = image
        }
    }

    private func setCurrentTrayImageIfNeeded(_ image: NSImage) {
        guard isMenuBarIconVisible else { return }
        if currentTrayImage !== image {
            currentTrayImage = image
        }
        syncTrayIconImage(image)
    }

    private func resolvedTrayAnimationStyle() -> TrayAnimationStyle {
        if let appModel {
            return appModel.trayAnimationStyle
        }
        return ScenaTokens.Defaults.dockAnimationEnabled ? .buildEcho : .off
    }

    private func resolvedTrayFramesIfVisible() -> [NSImage] {
        guard isMenuBarIconVisible, activeTrayStyle != .off else { return [] }
        if let activeTrayFrames {
            return activeTrayFrames
        }
        let frames = renderer.trayFrames(for: activeTrayStyle)
        activeTrayFrames = frames
        return frames
    }

    @objc nonisolated private func powerStateChanged() {
        Task { @MainActor [weak self] in
            self?.syncFromSystem()
        }
    }

    @objc nonisolated private func screensDidSleep() {
        Task { @MainActor [weak self] in
            self?.isScreenSleeping = true
            self?.syncFromSystem()
        }
    }

    @objc nonisolated private func screensDidWake() {
        Task { @MainActor [weak self] in
            self?.isScreenSleeping = false
            self?.syncFromSystem()
        }
    }

    @objc nonisolated private func sessionDidResignActive() {
        Task { @MainActor [weak self] in
            self?.isSessionInactive = true
            self?.syncFromSystem()
        }
    }

    static func hasActiveFullScreenWindow(
        in windows: [NSWindow]? = nil,
        excludingWindowID: ObjectIdentifier? = nil,
        presentationOptions: NSApplication.PresentationOptions? = nil
    ) -> Bool {
        let opts = presentationOptions ?? NSApp?.currentSystemPresentationOptions ?? []
        if opts.contains(.fullScreen) {
            return true
        }
        let list = windows ?? NSApp?.windows ?? []
        return list.contains { win in
            if let excludingWindowID, ObjectIdentifier(win) == excludingWindowID {
                return false
            }
            return win.isVisible && win.styleMask.contains(.fullScreen)
        }
    }

    static func shouldRecalculateFullScreenOnClose(
        closingWindowID: ObjectIdentifier?,
        closingHadFullScreenStyle: Bool,
        enteringFullScreenWindowID: ObjectIdentifier?
    ) -> Bool {
        if closingHadFullScreenStyle {
            return true
        }
        if let closingWindowID, let enteringFullScreenWindowID, closingWindowID == enteringFullScreenWindowID {
            return true
        }
        return false
    }

    func handleFullScreenStateChange(_ active: Bool) {
        isAnyWindowFullScreen = active
        syncFromSystem()
    }

    func handleWillEnterFullScreen(windowID: ObjectIdentifier?, timeout: Duration = .seconds(2)) {
        enteringFullScreenWindowID = windowID
        fullScreenEnterTimeoutTask?.cancel()
        fullScreenEnterTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.enteringFullScreenWindowID == windowID else { return }
            self.handleFullScreenEnterTimeout(windowID: windowID)
        }
        handleFullScreenStateChange(true)
    }

    func handleDidEnterFullScreen(windowID: ObjectIdentifier?) {
        if windowID == nil || enteringFullScreenWindowID == windowID {
            enteringFullScreenWindowID = nil
            fullScreenEnterTimeoutTask?.cancel()
            fullScreenEnterTimeoutTask = nil
        }
        handleFullScreenStateChange(true)
    }

    func handleFullScreenEnterTimeout(windowID: ObjectIdentifier?, windows: [NSWindow]? = nil) {
        if windowID == nil || enteringFullScreenWindowID == windowID {
            enteringFullScreenWindowID = nil
            fullScreenEnterTimeoutTask?.cancel()
            fullScreenEnterTimeoutTask = nil
        }
        let stillFullScreen = enteringFullScreenWindowID != nil
            || Self.hasActiveFullScreenWindow(in: windows, presentationOptions: [])
        handleFullScreenStateChange(stillFullScreen)
    }

    func handleWindowWillClose(windowID: ObjectIdentifier?, hadFullScreenStyle: Bool, windows: [NSWindow]? = nil) {
        guard Self.shouldRecalculateFullScreenOnClose(
            closingWindowID: windowID,
            closingHadFullScreenStyle: hadFullScreenStyle,
            enteringFullScreenWindowID: enteringFullScreenWindowID
        ) else {
            return
        }
        if let windowID, enteringFullScreenWindowID == windowID {
            enteringFullScreenWindowID = nil
        }
        let stillFullScreen = enteringFullScreenWindowID != nil
            || Self.hasActiveFullScreenWindow(in: windows, excludingWindowID: windowID, presentationOptions: [])
        handleFullScreenStateChange(stillFullScreen)
    }

    @objc nonisolated private func windowWillEnterFullScreen(_ note: Notification) {
        let winID = (note.object as? NSWindow).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            self?.handleWillEnterFullScreen(windowID: winID)
        }
    }

    @objc nonisolated private func windowDidEnterFullScreen(_ note: Notification) {
        let winID = (note.object as? NSWindow).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            self?.handleDidEnterFullScreen(windowID: winID)
        }
    }

    @objc nonisolated private func windowDidExitFullScreen(_ note: Notification) {
        let exitedID = (note.object as? NSWindow).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if exitedID == self.enteringFullScreenWindowID {
                self.enteringFullScreenWindowID = nil
            }
            let stillFullScreen = self.enteringFullScreenWindowID != nil
                || Self.hasActiveFullScreenWindow(excludingWindowID: exitedID, presentationOptions: [])
            self.handleFullScreenStateChange(stillFullScreen)
        }
    }

    @objc nonisolated private func windowWillClose(_ note: Notification) {
        let closingWindow = note.object as? NSWindow
        let closingID = closingWindow.map(ObjectIdentifier.init)
        let hadFullScreen = Thread.isMainThread
            ? MainActor.assumeIsolated { closingWindow?.styleMask.contains(.fullScreen) == true }
            : false
        Task { @MainActor [weak self] in
            self?.handleWindowWillClose(windowID: closingID, hadFullScreenStyle: hadFullScreen)
        }
    }

    @objc nonisolated private func sessionDidBecomeActive() {
        Task { @MainActor [weak self] in
            self?.isSessionInactive = false
            self?.syncFromSystem()
        }
    }

    @objc private func syncFromSystem() {
        guard isStarted || appModel != nil else { return }
        let style = resolvedTrayAnimationStyle()
        let allowTrayAnim = style != .off
        if !allowTrayAnim && renderer.hasLoadedFrames {
            renderer.releaseCachedFrames()
        }
        let styleChanged = style != activeTrayStyle
        activeTrayStyle = style
        if styleChanged {
            activeTrayFrames = nil
        }
        reconcile(
            isPlaying: appModel?.isAnyAudibleMediaPlaying ?? false,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !allowTrayAnim || isSuspendedBySystem,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        if styleChanged && allowTrayAnim && animationTask != nil && isMenuBarIconVisible {
            let frames = resolvedTrayFramesIfVisible()
            if frames.indices.contains(motionState.frameIndex) {
                setCurrentTrayImageIfNeeded(frames[motionState.frameIndex])
            }
        }
    }

    private func syncAndTrack() {
        guard isStarted else { return }
        guard !isObservingPlayback else {
            syncFromSystem()
            return
        }
        guard let appModel else {
            syncFromSystem()
            return
        }
        isObservingPlayback = true
        withObservationTracking {
            _ = appModel.session.isPlaying
            _ = appModel.session.currentURL
            _ = appModel.tubeWallPlugin.isAnyTilePlaying
            _ = appModel.webChannelPool.isAnyAudibleChannelPlaying
            _ = appModel.isAnyAudibleMediaPlaying
            _ = appModel.showMenuBarIcon
            _ = appModel.dockAnimationEnabled
            _ = appModel.trayAnimationStyle
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.isObservingPlayback = false
                self.syncAndTrack()
            }
        }
        syncFromSystem()
    }

    func reconcile(isPlaying: Bool, reduceMotion: Bool, lowPowerMode: Bool) {
        let next = IconPresencePolicy.resolve(
            isPlaying: isPlaying,
            reduceMotion: reduceMotion,
            lowPowerMode: lowPowerMode
        )
        currentPolicy = next
        let status = next.isPlaying ? ScenaLocalized.statusPlaying : ScenaLocalized.statusReady
        let willAnimate = motionState.reconcile(policy: next)
        let menuBarVisible = isMenuBarIconVisible
        let becameMenuBarVisible = menuBarVisible && lastMenuBarIconVisible == false
        lastMenuBarIconVisible = menuBarVisible

        if menuBarVisible {
            if trayIconState.isPlaying != next.isPlaying {
                trayIconState.isPlaying = next.isPlaying
            }
            if trayIconState.statusText != status {
                trayIconState.statusText = status
            }
        } else {
            activeTrayFrames = nil
        }

        if willAnimate {
            if animationTask == nil {
                startAnimationLoopIfNeeded()
            } else if becameMenuBarVisible {
                let trayFrames = resolvedTrayFramesIfVisible()
                let idx = motionState.frameIndex
                if trayFrames.indices.contains(idx) {
                    setCurrentTrayImageIfNeeded(trayFrames[idx])
                }
            }
        } else {
            stopAnimation()
            applyStatic()
        }
    }

    private func startAnimationLoopIfNeeded() {
        guard animationTask == nil else { return }
        let style = resolvedTrayAnimationStyle()
        activeTrayStyle = style
        guard style != .off, isMenuBarIconVisible else {
            publishDockImage(nil, restoreNativeDockIcon: true)
            return
        }
        renderer.preloadFrames(includeDock: false, includeTray: true, style: style)
        let trayFrames = renderer.trayFrames(for: style)
        guard trayFrames.count == currentPolicy.frameCount else {
            stopAnimation()
            applyStatic()
            return
        }
        activeTrayFrames = trayFrames
        let interval = currentPolicy.frameIntervalMilliseconds
        let frameCount = currentPolicy.frameCount
        // Strictly tray-only: keep Dock/app icon pinned to the native Liquid Glass .icon asset.
        publishDockImage(nil, restoreNativeDockIcon: true)
        applyFrame(at: motionState.frameIndex)
        animationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(interval), tolerance: .milliseconds(15))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                if !self.motionState.advanceTick(frameCount: frameCount) {
                    self.stopAnimation()
                    self.applyStatic()
                    return
                }
                self.applyFrame(at: self.motionState.frameIndex)
            }
        }
    }

    private func stopAnimation() {
        animationTask?.cancel()
        animationTask = nil
        activeTrayFrames = nil
        motionState.stop()
    }

    private func applyStatic() {
        // Keep native macOS 26/27 1024px Liquid Glass .icon Dock asset untouched at all times.
        publishDockImage(nil, restoreNativeDockIcon: true)
        if isMenuBarIconVisible {
            let tray = staticTrayImage(forPlaying: currentPolicy.isPlaying)
            setCurrentTrayImageIfNeeded(tray)
        }
    }

    private func applyFrame(at index: Int) {
        publishDockImage(nil, restoreNativeDockIcon: true)
        if isMenuBarIconVisible {
            let trayFrames = resolvedTrayFramesIfVisible()
            if trayFrames.indices.contains(index) {
                setCurrentTrayImageIfNeeded(trayFrames[index])
            }
        }
    }

    private func publishDockImage(_ dock: NSImage?, restoreNativeDockIcon: Bool) {
        let dockChanged = currentDockImage !== dock
        currentDockImage = dock
        guard isStarted else { return }
        if restoreNativeDockIcon {
            if dockChanged || !hasAppliedStaticOnce {
                NSApp.applicationIconImage = nil
                hasAppliedStaticOnce = true
            }
        } else if let dock, dockChanged {
            NSApp.applicationIconImage = dock
            hasAppliedStaticOnce = false
        }
    }
}
