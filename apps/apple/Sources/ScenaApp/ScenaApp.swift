import AppKit
import Foundation
import ScenaDesignSystem
import ScenaEngine
import ScenaPluginSDK
import StreamingChannelsPlugin
import SwiftUI
import WebChannelCore

@main
enum ScenaMain {
    @MainActor
    static func main() {
        if let exitCode = CLIRunner.runIfRequested(arguments: CommandLine.arguments) {
            exit(exitCode)
        }
        ScenaSwiftUIApp.main()
    }
}

@MainActor
private final class QuitProtectionHUDPanel: NSPanel {
    private let label: NSTextField

    init() {
        self.label = NSTextField(labelWithString: ScenaLocalized.quitProtectionHudHint)
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = ScenaTokens.Radius.lg
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(ScenaTokens.Opacity.hairline).cgColor

        label.font = .systemFont(ofSize: ScenaTokens.FontSize.body, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: ScenaTokens.Space.lg),
            label.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -ScenaTokens.Space.lg),
            label.topAnchor.constraint(equalTo: effect.topAnchor, constant: ScenaTokens.Space.md),
            label.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -ScenaTokens.Space.md)
        ])

        contentView = effect
    }

    func show(hint: String) {
        label.stringValue = hint
        if let contentView {
            contentView.layoutSubtreeIfNeeded()
            let size = contentView.fittingSize
            let targetScreen = ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? [])?.screen
                ?? NSScreen.main
                ?? NSScreen.screens.first
            if let screen = targetScreen {
                let vf = screen.visibleFrame
                let origin = NSPoint(
                    x: vf.midX - size.width / 2,
                    y: vf.minY + ScenaTokens.Space.xl * 5
                )
                setFrame(NSRect(origin: origin, size: size), display: true)
            } else {
                setContentSize(size)
            }
        }
        orderFrontRegardless()
    }

    func dismiss() {
        orderOut(nil)
    }
}

@MainActor
final class ScenaAppDelegate: NSObject, NSApplicationDelegate {
    private static weak var boundModel: AppModel?
    private static weak var sharedDelegate: ScenaAppDelegate?
    private static var openMainWindowFallback: (() -> Void)?
    lazy var iconPresence = ScenaIconPresenceController()
    let updater = SparkleUpdaterController()
    var trayIconState: TrayIconState { iconPresence.trayIconState }
    private var quitProtection = QuitProtectionPolicy()
    private var quitArmGeneration: UInt64 = 0
    private var quitArmTask: Task<Void, Never>?
    private var quitHUDPanel: QuitProtectionHUDPanel?
    private var pendingFullScreenHideIDs: Set<ObjectIdentifier> = []
    private var fullScreenExitObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    override init() {
        super.init()
        Self.sharedDelegate = self
    }

    static func bind(_ model: AppModel) {
        boundModel = model
        sharedDelegate?.iconPresence.bind(appModel: model)
    }

    static func setOpenMainWindowFallback(_ handler: @escaping () -> Void) {
        openMainWindowFallback = handler
        sharedDelegate?.iconPresence.setOpenMainWindowFallback(handler)
    }

    static func isMiniPlayerWindow(_ window: NSWindow) -> Bool {
        let id = window.identifier?.rawValue.lowercased() ?? ""
        return id.contains("mini-player") || window.title == ScenaLocalized.navMiniPlayer
    }

    static func isStandardScenaWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else {
            return false
        }
        let isMiniPlayer = isMiniPlayerWindow(window)
        guard (window.level == .normal || (isMiniPlayer && window.level == .floating)),
              window.styleMask.contains(.titled),
              (window.canBecomeMain || window.canBecomeKey) else {
            return false
        }
        let id = window.identifier?.rawValue.lowercased() ?? ""
        if id.contains("tray-popover-preview") {
            return false
        }
        if isMiniPlayer {
            return true
        }
        if window === ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? []) {
            return true
        }
        let allowedTokens = ["main", "mini-player", "settings", "keyboard-shortcuts", "web-auth-popup"]
        return allowedTokens.contains(where: { id.contains($0) })
            || window.title == ScenaLocalized.appName
            || window.title == ScenaLocalized.shortcutsTitle
    }

    private func visibleStandardWindows(excluding excluded: NSWindow? = nil) -> [NSWindow] {
        (NSApp?.windows ?? []).filter { win in
            win !== excluded
                && win.isVisible
                && !pendingFullScreenHideIDs.contains(ObjectIdentifier(win))
                && Self.isStandardScenaWindow(win)
        }
    }

    private func hideStandardWindow(_ window: NSWindow) {
        let winID = ObjectIdentifier(window)
        if window.styleMask.contains(.fullScreen) {
            pendingFullScreenHideIDs.insert(winID)
            if fullScreenExitObservers[winID] == nil {
                let observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didExitFullScreenNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    Task { @MainActor [weak self, weak window] in
                        guard let self else { return }
                        if let obs = self.fullScreenExitObservers.removeValue(forKey: winID) {
                            NotificationCenter.default.removeObserver(obs)
                        }
                        guard self.pendingFullScreenHideIDs.remove(winID) != nil,
                              let window else {
                            return
                        }
                        window.orderOut(nil)
                        if self.pendingFullScreenHideIDs.isEmpty,
                           self.visibleStandardWindows().isEmpty,
                           self.quitArmTask == nil,
                           !self.quitProtection.isArmed(at: ProcessInfo.processInfo.systemUptime) {
                            NSApp?.hide(nil)
                        }
                    }
                }
                fullScreenExitObservers[winID] = observer
            }
            window.toggleFullScreen(nil)
        } else {
            window.orderOut(nil)
        }
    }

    private func cancelArm() {
        quitArmGeneration &+= 1
        quitArmTask?.cancel()
        quitArmTask = nil
        quitProtection.reset()
        quitHUDPanel?.dismiss()
        pendingFullScreenHideIDs.removeAll()
        for (_, obs) in fullScreenExitObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        fullScreenExitObservers.removeAll()
    }

    static func cancelQuitProtectionArm() {
        sharedDelegate?.cancelArm()
    }

    static func quitImmediately() {
        _ = sharedDelegate?.quitProtection.handleMenuQuit()
        sharedDelegate?.cancelArm()
        NSApp?.terminate(nil)
    }

    static func handleKeyboardQuit() {
        sharedDelegate?.performKeyboardQuit()
    }

    private func performKeyboardQuit() {
        let now = ProcessInfo.processInfo.systemUptime
        switch quitProtection.handleKeyboardQuit(now: now) {
        case .quitNow:
            cancelArm()
            NSApp?.terminate(nil)

        case .hideToTrayAndArm(let windowSeconds):
            // 1. Hide all visible standard Scena windows (never touching menu bar or HUD panels).
            let windowsToHide = visibleStandardWindows()
            for win in windowsToHide {
                hideStandardWindow(win)
            }
            // 2. Pause video while allowing audio/music/podcasts to keep playing in the tray.
            Self.boundModel?.handleMainWindowWillClose(hasVisibleMiniPlayer: false)
            // 3. Do NOT call NSApp.hide(nil) yet so a rapid 2nd Cmd+Q hits Scena.
            if quitHUDPanel == nil {
                quitHUDPanel = QuitProtectionHUDPanel()
            }
            let hudHint = (Self.boundModel?.showMenuBarIcon == false)
                ? ScenaLocalized.quitProtectionHudHintNoTray
                : ScenaLocalized.quitProtectionHudHint
            quitHUDPanel?.show(hint: hudHint)
            // 4. Arm expiry task; hide cleanly to yield focus only if no standard window is visible.
            quitArmTask?.cancel()
            quitArmGeneration &+= 1
            let generation = quitArmGeneration
            let sleepMs = max(1, Int((windowSeconds * 1000).rounded()))
            quitArmTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(sleepMs))
                } catch {
                    return
                }
                guard let self, self.quitArmGeneration == generation else { return }
                self.quitHUDPanel?.dismiss()
                self.quitProtection.reset()
                self.quitArmTask = nil
                if self.visibleStandardWindows().isEmpty, self.pendingFullScreenHideIDs.isEmpty {
                    NSApp?.hide(nil)
                }
            }
        }
    }

    static func handleCloseWindowCommand() {
        guard let keyWindow = NSApp?.keyWindow else { return }
        let windows = NSApp?.windows ?? []
        let mainWindow = ScenaIconPresenceController.preferredMainWindow(in: windows)
        if keyWindow === mainWindow {
            if boundModel?.closeToTray == false {
                keyWindow.performClose(nil)
                return
            }
            let hasVisibleMiniPlayer = windows.contains { win in
                win !== keyWindow && win.isVisible && (sharedDelegate == nil ? isStandardScenaWindow(win) : true) && isMiniPlayerWindow(win)
            }
            let wasFullScreen = keyWindow.styleMask.contains(.fullScreen)
            let hasOtherVisible = sharedDelegate?.visibleStandardWindows(excluding: keyWindow).isEmpty == false
            sharedDelegate?.hideStandardWindow(keyWindow)
            boundModel?.handleMainWindowWillClose(hasVisibleMiniPlayer: hasVisibleMiniPlayer)
            if !wasFullScreen && !hasOtherVisible {
                NSApp?.hide(nil)
            }
        } else {
            keyWindow.performClose(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let fallback = Self.openMainWindowFallback {
            iconPresence.setOpenMainWindowFallback(fallback)
        }
        // Start Dock icon presence on the next runloop cycle and open the Window scene via its SwiftUI
        // menu item if macOS suppresses default presentation due to space-separated CLI flag arguments.
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.iconPresence.start(appModel: Self.boundModel)
            self.updater.startIfConfigured()
            for delayMs in [150, 350] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                if ScenaIconPresenceController.preferredMainWindow(in: NSApp.windows) != nil {
                    self.iconPresence.showMainWindow()
                    return
                }
            }
            if let openItem = NSApp.mainMenu?.items
                .compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == ScenaLocalized.appName || ($0.keyEquivalent == "n" && $0.keyEquivalentModifierMask.contains(.command)) }),
               let action = openItem.action {
                NSApp.sendAction(action, to: openItem.target, from: openItem)
            }
            try? await Task.sleep(for: .milliseconds(150))
            self.iconPresence.showMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(Self.boundModel?.closeToTray ?? true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.cancelQuitProtectionArm()
        iconPresence.handleApplicationReopen(hasVisibleWindows: flag)
        return true
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let model = Self.boundModel else { return }
        model.openDroppedURLs(urls)
        iconPresence.showMainWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelArm()
        Self.boundModel?.shutdown()
        ChildProcessRegistry.terminateAll()
        iconPresence.teardown()
    }
}

struct ScenaSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(ScenaAppDelegate.self) private var appDelegate
    @State private var appModel: AppModel
    @AppStorage("miniPlayerAlwaysOnTop") private var miniPlayerAlwaysOnTop: Bool = ScenaTokens.Defaults.miniPlayerAlwaysOnTop

    init() {
        let model = AppModel()
        _appModel = State(initialValue: model)
        ScenaAppDelegate.bind(model)
    }

    var body: some Scene {
        Window(ScenaLocalized.appName, id: "main") {
            MainShellView(app: appModel)
                .environment(\.locale, appModel.uiLanguage.locale)
                .frame(
                    minWidth: ScenaTokens.Space.windowMinWidth,
                    minHeight: ScenaTokens.Space.windowMinHeight
                )
        }
        .defaultLaunchBehavior(.presented)
        .defaultSize(
            width: ScenaTokens.Space.windowDefaultWidth,
            height: ScenaTokens.Space.windowDefaultHeight
        )
        .windowToolbarStyle(.unified)
        .commands {
            TheaterCommands(appModel: appModel, updater: appDelegate.updater)
        }

        Window(ScenaLocalized.navMiniPlayer, id: "mini-player") {
            MiniPlayerView(app: appModel)
                .environment(\.locale, appModel.uiLanguage.locale)
                .preferredColorScheme(appModel.appearanceMode.colorScheme)
        }
        .windowToolbarStyle(.unifiedCompact)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(
            width: ScenaTokens.Space.miniDefaultWidth,
            height: ScenaTokens.Space.miniDefaultHeight
        )
        .windowResizability(.contentSize)
        .windowLevel(miniPlayerAlwaysOnTop ? .floating : .normal)

        Settings {
            SettingsView(app: appModel, updater: appDelegate.updater)
                .environment(\.locale, appModel.uiLanguage.locale)
        }

        Window(ScenaLocalized.windowTrayPreview, id: "tray-popover-preview") {
            TrayPopoverView(app: appModel, updater: appDelegate.updater)
                .environment(\.locale, appModel.uiLanguage.locale)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window(ScenaLocalized.shortcutsTitle, id: "keyboard-shortcuts") {
            KeyboardShortcutsSheetView(languageRevision: appModel.languageRevision)
                .environment(\.locale, appModel.uiLanguage.locale)
                .preferredColorScheme(appModel.appearanceMode.colorScheme)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        WindowGroup(ScenaLocalized.appName, id: "web-auth-popup", for: UUID.self) { $popupID in
            if let popupID, let popup = appModel.webChannelPool.authPopup(id: popupID) {
                WebChannelAuthPopupView(popup: popup) {
                    appModel.webChannelPool.closeAuthPopup(id: popupID)
                }
                .preferredColorScheme(appModel.appearanceMode.colorScheme)
            } else {
                Color.clear
                    .frame(
                        width: ScenaTokens.Space.channelSettingsSheetWidth,
                        height: ScenaTokens.Space.channelSettingsSheetHeight
                    )
            }
        }
        .defaultSize(
            width: ScenaTokens.Space.channelSettingsSheetWidth,
            height: ScenaTokens.Space.settingsMinHeight
        )
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra(isInserted: $appModel.showMenuBarIcon) {
            TrayPopoverView(app: appModel, updater: appDelegate.updater)
                .environment(\.locale, appModel.uiLanguage.locale)
        } label: {
            TrayMenuBarLabel(trayIconState: appDelegate.trayIconState)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Isolated leaf label observing only `trayIconState.trayImage` so AppModel churn never invalidates `MenuBarExtra`.
private struct TrayMenuBarLabel: View {
    let trayIconState: TrayIconState

    var body: some View {
        Image(nsImage: trayIconState.trayImage)
            .accessibilityLabel(ScenaLocalized.appName)
    }
}

private struct TheaterCommands: Commands {
    let appModel: AppModel
    let updater: SparkleUpdaterController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        let _ = appModel.languageRevision
        CommandGroup(after: .appInfo) {
            Button(
                updater.availableUpdateVersion.map { ScenaLocalized.updatesAvailable($0) }
                    ?? ScenaLocalized.updatesCheckForUpdates
            ) {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)
        }

        CommandGroup(replacing: .appTermination) {
            Button(ScenaLocalized.trayQuit) {
                let currentEvent = NSApp?.currentEvent
                if QuitProtectionPolicy.isKeyboardShortcutEvent(currentEvent, key: "q") {
                    guard !QuitProtectionPolicy.isKeyboardRepeatEvent(currentEvent) else { return }
                    ScenaAppDelegate.handleKeyboardQuit()
                } else {
                    ScenaAppDelegate.quitImmediately()
                }
            }
            .keyboardShortcut("q", modifiers: .command)
        }

        CommandGroup(replacing: .saveItem) {
            Button(ScenaLocalized.actionCloseWindow) {
                ScenaAppDelegate.handleCloseWindowCommand()
            }
            .keyboardShortcut("w", modifiers: .command)
        }

        CommandGroup(after: .newItem) {
            Button(ScenaLocalized.actionOpenFile) {
                appModel.promptOpenFile()
            }
            .keyboardShortcut("o", modifiers: .command)

            Button(ScenaLocalized.actionOpenURL) {
                appModel.promptOpenURL()
            }
            .keyboardShortcut("u", modifiers: .command)
        }

        CommandMenu(ScenaLocalized.menuNavigate) {
            Section {
                Button(ScenaLocalized.trayShowWindow) {
                    ScenaAppDelegate.cancelQuitProtectionArm()
                    openWindow(id: "main")
                    NSApp?.unhide(nil)
                    NSApp?.activate(ignoringOtherApps: true)
                    if let win = ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? []) {
                        if win.isMiniaturized { win.deminiaturize(nil) }
                        win.makeKeyAndOrderFront(nil)
                    }
                }
                .keyboardShortcut("0", modifiers: [.shift, .command])

                Button(ScenaLocalized.navToggleSidebar) {
                    appModel.toggleSidebar()
                }
                .keyboardShortcut("s", modifiers: [.option, .command])

                Button(ScenaLocalized.navInspector) {
                    appModel.toggleInspector()
                }
                .keyboardShortcut("i", modifiers: .command)

                Button(appModel.isSecretModeRevealed ? ScenaLocalized.navHideSecretPlugins : ScenaLocalized.navRevealSecretPlugins) {
                    appModel.toggleSecretModeRevealed()
                }
                .keyboardShortcut("h", modifiers: [.command, .option, .shift])

                Button(ScenaLocalized.webChannelReload) {
                    appModel.reloadActiveRoute()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!appModel.canReloadActiveRoute)

                Button(ScenaLocalized.navNowPlaying) {
                    appModel.selectCinema()
                }
                .keyboardShortcut("p", modifiers: [.shift, .command])
                .disabled(appModel.session.currentURL == nil)
            }

            Section {
                let shortcuts = appModel.visibleSidebarShortcuts
                ForEach(1...9, id: \.self) { slot in
                    let target = shortcuts.first(where: { $0.slot == slot })
                    Button(target?.title ?? ScenaLocalized.menuSlot(slot)) {
                        if let target {
                            appModel.handleSidebarSelection(target.sidebarID)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(slot)")), modifiers: .command)
                    .disabled(target == nil)
                }

                Button(ScenaLocalized.webChannelBack) {
                    appModel.navigateBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!appModel.canNavigateBack)

                Button(ScenaLocalized.webChannelForward) {
                    appModel.navigateForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!appModel.canNavigateForward)

                Button(ScenaLocalized.menuFindInPage) {
                    if appModel.theaterRoute == .webChannel, let id = appModel.activeWebChannelDescriptor?.id {
                        appModel.webChannelPool.toggleFindBar(for: id)
                    } else {
                        NotificationCenter.default.post(name: Notification.Name("ScenaFocusSearch"), object: nil)
                    }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(appModel.theaterRoute != .webChannel && appModel.workspaceMode != .library && appModel.workspaceMode != .recentlyWatched)
            }

            if appModel.theaterRoute == .webChannel {
                Section {
                    Button(ScenaLocalized.menuZoomIn) {
                        if let id = appModel.activeWebChannelDescriptor?.id {
                            appModel.webChannelPool.adjustZoom(by: 0.1, for: id)
                        }
                    }
                    .keyboardShortcut("=", modifiers: .command)

                    Button(ScenaLocalized.menuZoomOut) {
                        if let id = appModel.activeWebChannelDescriptor?.id {
                            appModel.webChannelPool.adjustZoom(by: -0.1, for: id)
                        }
                    }
                    .keyboardShortcut("-", modifiers: .command)

                    Button(ScenaLocalized.menuActualSize) {
                        if let id = appModel.activeWebChannelDescriptor?.id {
                            appModel.webChannelPool.resetZoom(for: id)
                        }
                    }
                    .keyboardShortcut("0", modifiers: .command)

                    Button(ScenaLocalized.webChannelCopyLink) {
                        if let desc = appModel.activeWebChannelDescriptor {
                            appModel.webChannelPool.copyCurrentURL(for: desc)
                        }
                    }
                    .keyboardShortcut("l", modifiers: .command)
                }
            }
        }

        CommandMenu(ScenaLocalized.menuPlayback) {
            let menuState = appModel.playbackMenuState
            Section {
                Button(menuState.playPauseTitle) {
                    appModel.playPauseActiveSource()
                }
                .disabled(!menuState.canTogglePlayPause)

                Button(menuState.muteTitle) {
                    appModel.toggleActiveSourceMute()
                }

                Button(ScenaLocalized.actionSkipBack) {
                    appModel.skipWithOSD(by: -10)
                }
                .disabled(!menuState.hasCinemaMedia)

                Button(ScenaLocalized.actionSkipForward) {
                    appModel.skipWithOSD(by: 10)
                }
                .disabled(!menuState.hasCinemaMedia)

                Button(ScenaLocalized.playbackFrameBack) {
                    appModel.stepFrameWithOSD(by: -1)
                }
                .disabled(!menuState.hasCinemaMedia)

                Button(ScenaLocalized.playbackFrameForward) {
                    appModel.stepFrameWithOSD(by: 1)
                }
                .disabled(!menuState.hasCinemaMedia)

                Menu(ScenaLocalized.playbackSpeed) {
                    ForEach(PlaybackRatePreset.all, id: \.self) { preset in
                        Button {
                            appModel.session.setRate(preset)
                            appModel.showOSD(systemImage: "speedometer", text: PlaybackRatePreset.label(for: preset))
                        } label: {
                            if abs(appModel.session.rate - preset) < 0.01 {
                                Label(PlaybackRatePreset.label(for: preset), systemImage: "checkmark")
                            } else {
                                Text(PlaybackRatePreset.label(for: preset))
                            }
                        }
                    }
                }
                .disabled(!menuState.hasCinemaMedia)
            }

            Section {
                Menu(ScenaLocalized.audioOutputDevice) {
                    Section {
                        Button {
                            appModel.selectAudioOutputDevice(uid: nil)
                        } label: {
                            if appModel.audioOutputDeviceManager.selectedDeviceUID == nil {
                                Label(ScenaLocalized.audioOutputSystemDefault, systemImage: "checkmark")
                            } else {
                                Text(ScenaLocalized.audioOutputSystemDefault)
                            }
                        }
                    }
                    if !appModel.audioOutputDeviceManager.devices.isEmpty {
                        Section {
                            ForEach(appModel.audioOutputDeviceManager.devices) { device in
                                Button {
                                    appModel.selectAudioOutputDevice(uid: device.uid)
                                } label: {
                                    if appModel.audioOutputDeviceManager.selectedDeviceUID == device.uid {
                                        Label(device.name, systemImage: "checkmark")
                                    } else {
                                        Text(device.name)
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Text(ScenaLocalized.audioOutputWebChannelNote)
                    }
                }
            }

            Section {
                Menu(ScenaLocalized.audioMenuTitle) {
                    if appModel.session.audioTracks.isEmpty {
                        Text(ScenaLocalized.audioNone)
                    } else {
                        ForEach(appModel.session.audioTracks) { track in
                            Button {
                                appModel.session.selectAudioTrack(track.id)
                            } label: {
                                if track.isSelected {
                                    Label(track.displayName, systemImage: "checkmark")
                                } else {
                                    Text(track.displayName)
                                }
                            }
                        }
                    }
                }
                .disabled(!menuState.hasCinemaMedia)

                Menu(ScenaLocalized.subtitleMenuTitle) {
                    Section {
                        Menu(ScenaLocalized.subtitlePrimarySection) {
                            Button {
                                appModel.session.selectSubtitle(.off)
                                appModel.showOSD(systemImage: "captions.bubble", text: ScenaLocalized.osdSubtitlesOff)
                            } label: {
                                if appModel.session.subtitleSelection == .off {
                                    Label(ScenaLocalized.subtitleOff, systemImage: "checkmark")
                                } else {
                                    Text(ScenaLocalized.subtitleOff)
                                }
                            }

                            if !appModel.session.embeddedSubtitles.isEmpty {
                                Section(ScenaLocalized.subtitleEmbeddedSection) {
                                    ForEach(appModel.session.embeddedSubtitles) { track in
                                        Button {
                                            appModel.session.selectSubtitle(.embedded(track.id))
                                            appModel.showOSD(systemImage: "captions.bubble.fill", text: track.displayName)
                                        } label: {
                                            if appModel.session.subtitleSelection == .embedded(track.id) {
                                                Label(track.displayName, systemImage: "checkmark")
                                            } else {
                                                Text(track.displayName)
                                            }
                                        }
                                    }
                                }
                            }

                            if !appModel.session.externalSubtitles.isEmpty {
                                Section(ScenaLocalized.subtitleExternalSection) {
                                    ForEach(appModel.session.externalSubtitles) { track in
                                        Button {
                                            appModel.session.selectSubtitle(.external(track.id))
                                            appModel.showOSD(systemImage: "captions.bubble.fill", text: track.displayName)
                                        } label: {
                                            if appModel.session.subtitleSelection == .external(track.id) {
                                                Label(track.displayName, systemImage: "checkmark")
                                            } else {
                                                Text(track.displayName)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Menu(ScenaLocalized.subtitleSecondarySection) {
                            Section {
                                Button {
                                    appModel.session.selectSecondarySubtitle(.off)
                                } label: {
                                    if appModel.session.secondarySubtitleSelection == .off {
                                        Label(ScenaLocalized.subtitleOff, systemImage: "checkmark")
                                    } else {
                                        Text(ScenaLocalized.subtitleOff)
                                    }
                                }

                                if !appModel.session.embeddedSubtitles.isEmpty {
                                    Section(ScenaLocalized.subtitleEmbeddedSection) {
                                        ForEach(appModel.session.embeddedSubtitles) { track in
                                            Button {
                                                appModel.session.selectSecondarySubtitle(.embedded(track.id))
                                            } label: {
                                                if appModel.session.secondarySubtitleSelection == .embedded(track.id) {
                                                    Label(track.displayName, systemImage: "checkmark")
                                                } else {
                                                    Text(track.displayName)
                                                }
                                            }
                                        }
                                    }
                                }

                                if !appModel.session.externalSubtitles.isEmpty {
                                    Section(ScenaLocalized.subtitleExternalSection) {
                                        ForEach(appModel.session.externalSubtitles) { track in
                                            Button {
                                                appModel.session.selectSecondarySubtitle(.external(track.id))
                                            } label: {
                                                if appModel.session.secondarySubtitleSelection == .external(track.id) {
                                                    Label(track.displayName, systemImage: "checkmark")
                                                } else {
                                                    Text(track.displayName)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            if let warning = appModel.session.secondarySubtitleWarning {
                                Section {
                                    Text(warning)
                                }
                            }
                        }
                    }

                    Section {
                        Button(ScenaLocalized.subtitleLoadFile) {
                            appModel.promptLoadSubtitle()
                        }
                        .disabled(appModel.session.currentURL == nil)
                    }

                    Section {
                        Button(ScenaLocalized.subtitleDelayMinus) {
                            appModel.adjustSubtitleOffsetWithOSD(by: -0.5)
                        }
                        .disabled(!menuState.canAdjustSubtitleDelay)

                        Button(ScenaLocalized.subtitleDelayPlus) {
                            appModel.adjustSubtitleOffsetWithOSD(by: 0.5)
                        }
                        .disabled(!menuState.canAdjustSubtitleDelay)

                        Button(ScenaLocalized.subtitleDelayReset) {
                            appModel.resetSubtitleOffsetWithOSD()
                        }
                        .disabled(abs(appModel.session.subtitleOffset) < 0.005)

                        Menu(ScenaLocalized.subtitleSecondaryOffsetLabel) {
                            Button(ScenaLocalized.subtitleDelayMinus) {
                                appModel.adjustSecondarySubtitleOffsetWithOSD(by: -0.5)
                            }
                            Button(ScenaLocalized.subtitleDelayPlus) {
                                appModel.adjustSecondarySubtitleOffsetWithOSD(by: 0.5)
                            }
                            Button(ScenaLocalized.subtitleDelayReset) {
                                appModel.resetSecondarySubtitleOffsetWithOSD()
                            }
                            .disabled(abs(appModel.session.secondarySubtitleOffset) < 0.005)
                        }
                        .disabled(!appModel.session.secondarySubtitleSelection.isActive)
                    }

                    Section {
                        Button(ScenaLocalized.subtitleSmallerText) {
                            appModel.adjustSubtitleFontSize(by: -2)
                        }
                        .keyboardShortcut("-", modifiers: [.command, .option])

                        Button(ScenaLocalized.subtitleLargerText) {
                            appModel.adjustSubtitleFontSize(by: 2)
                        }
                        .keyboardShortcut("=", modifiers: [.command, .option])

                        Button(ScenaLocalized.subtitleResetSize) {
                            appModel.resetSubtitleFontSize()
                        }
                    }

                    Section {
                        Button(ScenaLocalized.subtitleOpenSettings) {
                            appModel.selectedSettingsTab = .playback
                            openSettings()
                        }
                    }
                }
                .disabled(!menuState.hasCinemaMedia)

                Button(ScenaLocalized.subtitleLoadFile) {
                    appModel.promptLoadSubtitle()
                }
                .keyboardShortcut("t", modifiers: [.shift, .command])
                .disabled(appModel.session.currentURL == nil)
            }

            Section {
                Button(ScenaLocalized.queuePrevious) {
                    appModel.playPreviousInQueue()
                }
                .disabled(!appModel.session.queue.hasPrevious)

                Button(ScenaLocalized.queueNext) {
                    appModel.playNextInQueue()
                }
                .disabled(!appModel.session.queue.hasNext)

                Button(ScenaLocalized.chaptersPrevious) {
                    appModel.previousChapterWithOSD()
                }
                .disabled(appModel.session.chapters.isEmpty)

                Button(ScenaLocalized.chaptersNext) {
                    appModel.nextChapterWithOSD()
                }
                .disabled(appModel.session.chapters.isEmpty)

                Menu(ScenaLocalized.abLoopSectionTitle) {
                    Button(ScenaLocalized.abLoopSetA) {
                        appModel.setLoopPointAWithOSD()
                    }
                    Button(ScenaLocalized.abLoopSetB) {
                        appModel.setLoopPointBWithOSD()
                    }
                    .disabled(appModel.session.abLoop.pointA == nil)
                    Button(ScenaLocalized.abLoopClear) {
                        appModel.clearABLoopWithOSD()
                    }
                    .disabled(appModel.session.abLoop.pointA == nil && appModel.session.abLoop.pointB == nil)
                }
                .disabled(appModel.session.currentURL == nil)

                Menu(ScenaLocalized.transformSectionTitle) {
                    Section {
                        ForEach(AspectMode.allCases) { mode in
                            Button {
                                appModel.session.videoTransform.aspect = mode
                            } label: {
                                if appModel.session.videoTransform.aspect == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    }
                    Section {
                        Button(ScenaLocalized.transformRotate) {
                            appModel.session.rotateVideoClockwise()
                        }
                        Button(ScenaLocalized.transformFlipH) {
                            appModel.session.videoTransform.flipH.toggle()
                        }
                        Button(ScenaLocalized.transformFlipV) {
                            appModel.session.videoTransform.flipV.toggle()
                        }
                    }
                    Section {
                        Button(ScenaLocalized.transformReset) {
                            appModel.session.resetVideoTransform()
                        }
                        .disabled(appModel.session.videoTransform.isIdentity)
                    }
                }
                .disabled(appModel.session.currentURL == nil)

                Button(ScenaLocalized.screenshotSave) {
                    appModel.captureFrameScreenshot(copyToClipboard: false)
                }
                .keyboardShortcut("s", modifiers: [.shift, .command])
                .disabled(appModel.session.currentURL?.isFileURL != true || appModel.session.isAudioOnly)

                Button(ScenaLocalized.screenshotCopy) {
                    appModel.captureFrameScreenshot(copyToClipboard: true)
                }
                .keyboardShortcut("s", modifiers: [.control, .shift, .command])
                .disabled(appModel.session.currentURL?.isFileURL != true || appModel.session.isAudioOnly)
            }

            Section {
                Menu(ScenaLocalized.queueRepeat) {
                    ForEach(PlaybackRepeatMode.allCases) { mode in
                        Button {
                            appModel.session.repeatMode = mode
                        } label: {
                            let label: String = switch mode {
                            case .off: ScenaLocalized.queueRepeatOff
                            case .all: ScenaLocalized.queueRepeatAll
                            case .one: ScenaLocalized.queueRepeatOne
                            }
                            if appModel.session.repeatMode == mode {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }

                Toggle(
                    ScenaLocalized.queueShuffle,
                    isOn: Binding(
                        get: { appModel.session.queue.shuffleEnabled },
                        set: { appModel.session.queue.setShuffleEnabled($0) }
                    )
                )

                Menu(ScenaLocalized.sleepTimerTitle) {
                    ForEach(SleepTimerPreset.menuPresets) { preset in
                        Button {
                            appModel.setSleepTimerPreset(preset)
                        } label: {
                            if appModel.sleepTimer.activePreset == preset {
                                Label(appModel.sleepTimerOSDLabel(for: preset), systemImage: "checkmark")
                            } else {
                                Text(appModel.sleepTimerOSDLabel(for: preset))
                            }
                        }
                    }
                }
            }

            Section {
                Button(ScenaLocalized.navMiniPlayer) {
                    openWindow(id: "mini-player")
                }
                .keyboardShortcut("m", modifiers: [.shift, .command])
            }
        }

        CommandGroup(before: .windowList) {
            Section {
                Button(ScenaLocalized.trayShowWindow) {
                    ScenaAppDelegate.cancelQuitProtectionArm()
                    openWindow(id: "main")
                    NSApp?.unhide(nil)
                    NSApp?.activate(ignoringOtherApps: true)
                    if let win = ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? []) {
                        if win.isMiniaturized { win.deminiaturize(nil) }
                        win.makeKeyAndOrderFront(nil)
                    }
                }
                Button(ScenaLocalized.navMiniPlayer) {
                    openWindow(id: "mini-player")
                }
            }
        }

        CommandGroup(replacing: .help) {
            Button(ScenaLocalized.shortcutsMenuItem) {
                openWindow(id: "keyboard-shortcuts")
            }
            .keyboardShortcut("/", modifiers: .command)
        }
    }
}
