import LibraryPlugin
import PodcastsPlugin
import RatingsCore
import ScenaDesignSystem
import ScenaEngine
import ScenaPluginSDK
import StreamingChannelsPlugin
import SwiftUI
import TubeWallCore
import TubeWallPlugin
import UniformTypeIdentifiers
import WebChannelCore

public struct MainShellView: View {
    @Bindable var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var pointerMonitor: TheaterPointerMonitor?
    @State private var keyboardMonitor: TheaterKeyboardMonitor?
    @State private var cinemaContextMenuBuilder: CinemaContextMenuBuilder?
    @State private var isSyncingVisibility = false
    @State private var pendingProgrammaticVisibility: NavigationSplitViewVisibility?
    @State private var syncFallbackTask: Task<Void, Never>?
    @State private var hudHeight: CGFloat = ScenaTokens.Space.none
    @State private var stageHeight: CGFloat = ScenaTokens.Space.windowDefaultHeight
    @Environment(\.dismissWindow) private var dismissWindow

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        let _ = app.languageRevision
        let chrome = app.theaterChromeOutput

        let base = Group {
            if app.hasSidebarPlugins {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    ScenaSidebarView(app: app, openWindow: openWindow)
                        .navigationSplitViewColumnWidth(
                            min: ScenaTokens.Space.sidebarMinWidth,
                            ideal: ScenaTokens.Space.sidebarIdealWidth
                        )
                } detail: {
                    detailContent(chrome: chrome)
                        .navigationTitle(chrome.showsTopToolbarContent ? app.currentWindowTitle : "")
                }
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            } else {
                cinemaStage(chrome: chrome)
                    .navigationTitle(chrome.showsTopToolbarContent ? app.currentWindowTitle : "")
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
        }
        attachShellAlerts(base, chrome: chrome)
        .background(
            CinemaTitlebarFadeBridge(
                fadesNativeTitlebar: chrome.fadesNativeTitlebar,
                usesDarkStageAppearance: app.usesDarkStageWindowAppearance,
                reduceMotion: reduceMotion
            )
        )
        .background(
            WindowGeometryBridge(
                store: app.windowGeometryStore,
                kind: .main(
                    minSize: NSSize(
                        width: ScenaTokens.Space.windowMinWidth,
                        height: ScenaTokens.Space.windowMinHeight
                    )
                )
            )
        )
        .inspector(isPresented: $app.inspectorVisible) {
            InspectorContainerView(app: app)
                .inspectorColumnWidth(
                    min: ScenaTokens.Space.sidebarMinWidth,
                    ideal: ScenaTokens.Space.inspectorWidth
                )
        }
        .toolbar {
            contextualToolbarContent(chrome: chrome)
        }
        .toolbarColorScheme(app.usesDarkStageWindowAppearance ? .dark : nil, for: .windowToolbar)
        .preferredColorScheme(app.usesDarkStageWindowAppearance ? .dark : app.appearanceMode.colorScheme)
        .onDrop(of: [.fileURL, .url], isTargeted: nil) { providers in
            handleWindowDrop(providers)
        }
        .sheet(isPresented: $app.isOpenURLSheetPresented, onDismiss: {
            if app.isResolvingURL {
                app.cancelOpenURLResolution()
            }
        }) {
            OpenURLSheetView(app: app)
                .accessibilityIdentifier("open-url-sheet")
                .preferredColorScheme(app.appearanceMode.colorScheme)
        }
        .onChange(of: chrome.effectiveSidebarVisible) { _, shouldShow in
            applySidebarVisibility(shouldShow)
        }
        .onChange(of: columnVisibility) { _, newValue in
            if isSyncingVisibility || newValue == pendingProgrammaticVisibility {
                if newValue == pendingProgrammaticVisibility {
                    pendingProgrammaticVisibility = nil
                    isSyncingVisibility = false
                    syncFallbackTask?.cancel()
                    syncFallbackTask = nil
                }
                return
            }
            app.syncSidebarVisibilityFromUser(newValue != .detailOnly)
        }
        .onChange(of: chrome.isLightsDown) { _, _ in
            syncPointerMonitor(chrome: app.theaterChromeOutput)
        }
        .onChange(of: chrome.chromeOpacity) { _, opacity in
            app.tubeWallPlugin.controller.chromeOpacity = opacity
        }
        .onChange(of: app.activeInspectorPanes.map(\.title)) { _, _ in
            app.resolvePendingInspectorTab()
        }
        .onChange(of: app.libraryPlugin.store.items.count) { _, _ in
            if app.pluginManager.isEnabled(TubeWallPlugin.pluginID),
               app.tubeWallPlugin.controller.isStageActive {
                app.tubeWallPlugin.controller.refreshSourcesInBackground()
            }
        }
        .onAppear {
            let monitor = TheaterPointerMonitor { atTopEdge, idleSeconds in
                app.updatePointerState(atTopEdge: atTopEdge, idleSeconds: idleSeconds)
            }
            pointerMonitor = monitor
            let keyMonitor = TheaterKeyboardMonitor(
                resolveScope: { window in
                    resolveKeyScope(for: window)
                },
                onAction: { action, window in
                    handleKeyboardAction(action, window: window)
                }
            )
            keyMonitor.start()
            keyboardMonitor = keyMonitor
            syncPointerMonitor(chrome: chrome)
            applySidebarVisibility(chrome.effectiveSidebarVisible, animated: false)
            cinemaContextMenuBuilder = CinemaContextMenuBuilder(app: app)
            app.tubeWallPlugin.controller.chromeOpacity = chrome.chromeOpacity
            app.webChannelPool.onOpenAuthPopupWindow = { popupID in
                openWindow(id: "web-auth-popup", value: popupID)
            }
        }
        .onDisappear {
            syncFallbackTask?.cancel()
            syncFallbackTask = nil
            pointerMonitor?.stop()
            pointerMonitor = nil
            keyboardMonitor?.stop()
            keyboardMonitor = nil
        }
        .onChange(of: app.shouldOpenSettingsOnLaunch) { _, shouldOpen in
            guard shouldOpen else { return }
            app.shouldOpenSettingsOnLaunch = false
            openSettings()
        }
        .task {
            ScenaAppDelegate.setOpenMainWindowFallback {
                openWindow(id: "main")
            }
            app.resolvePendingInspectorTab()
            if app.shouldShowInspectorOnLaunch {
                app.shouldShowInspectorOnLaunch = false
                try? await Task.sleep(for: .milliseconds(250))
                app.resolvePendingInspectorTab()
                app.inspectorVisible = true
            }
            if app.shouldOpenSettingsOnLaunch {
                app.shouldOpenSettingsOnLaunch = false
                openSettings()
            }
            if app.shouldOpenURLSheetOnLaunch {
                app.shouldOpenURLSheetOnLaunch = false
                try? await Task.sleep(for: .milliseconds(250))
                app.promptOpenURL()
            }
            if app.shouldOpenMiniPlayerOnLaunch {
                app.shouldOpenMiniPlayerOnLaunch = false
                try? await Task.sleep(for: .milliseconds(250))
                openWindow(id: "mini-player")
            }
            if app.shouldOpenTrayPopoverOnLaunch {
                app.shouldOpenTrayPopoverOnLaunch = false
                try? await Task.sleep(for: .milliseconds(250))
                openWindow(id: "tray-popover-preview")
            }
            app.preconnectLastUsedWebChannel()
        }
    }

    private func attachShellAlerts<Content: View>(_ content: Content, chrome: TheaterChromeOutput) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let closingWindow = note.object as? NSWindow,
                      closingWindow === ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? []) else {
                    return
                }
                let hasVisibleMiniPlayer = (NSApp?.windows ?? []).contains { win in
                    win.isVisible && (win.identifier?.rawValue.contains("mini-player") == true || win.title == ScenaLocalized.navMiniPlayer)
                }
                app.handleMainWindowWillClose(hasVisibleMiniPlayer: hasVisibleMiniPlayer)
            }
            .alert(
                ScenaLocalized.alertFileNotFoundTitle(app.missingFileName ?? ""),
                isPresented: Binding(
                    get: { app.missingFileName != nil },
                    set: { if !$0 { app.missingFileName = nil; app.missingFileEntry = nil } }
                )
            ) {
                if let entry = app.missingFileEntry {
                    Button(ScenaLocalized.alertRemoveFromHistory, role: .destructive) {
                        app.removeHistoryEntry(id: entry.id)
                        app.missingFileEntry = nil
                        app.missingFileName = nil
                    }
                    Button(ScenaLocalized.alertLocate) {
                        app.missingFileEntry = nil
                        app.missingFileName = nil
                        app.locateMissingHistoryEntry(entry)
                    }
                }
                Button(ScenaLocalized.openURLCancel, role: .cancel) {
                    app.missingFileEntry = nil
                    app.missingFileName = nil
                }
            } message: {
                Text(ScenaLocalized.alertFileNotFoundMessage)
            }
            .alert(
                ScenaLocalized.alertMoveHeroTitle,
                isPresented: Binding(
                    get: { app.pendingTrashHeroTile != nil },
                    set: { if !$0 { app.pendingTrashHeroTile = nil } }
                ),
                presenting: app.pendingTrashHeroTile
            ) { tile in
                Button(ScenaLocalized.tubeWallMoveToTrash, role: .destructive) {
                    app.tubeWallPlugin.controller.moveTileToTrash(tile: tile)
                    app.pendingTrashHeroTile = nil
                }
                Button(ScenaLocalized.openURLCancel, role: .cancel) {
                    app.pendingTrashHeroTile = nil
                }
            } message: { tile in
                Text(ScenaLocalized.alertMoveHeroMessage(tile.displayTitle))
            }
    }

    private func syncPointerMonitor(chrome: TheaterChromeOutput) {
        pointerMonitor?.configure(isLightsDown: chrome.isLightsDown)
    }

    private func applySidebarVisibility(_ visible: Bool, animated: Bool = true) {
        let target: NavigationSplitViewVisibility = visible ? .all : .detailOnly
        guard columnVisibility != target else {
            pendingProgrammaticVisibility = nil
            isSyncingVisibility = false
            syncFallbackTask?.cancel()
            syncFallbackTask = nil
            return
        }
        syncFallbackTask?.cancel()
        pendingProgrammaticVisibility = target
        isSyncingVisibility = true
        if animated && !reduceMotion {
            withAnimation(ScenaTokens.Motion.lightsDownEase, completionCriteria: .logicallyComplete) {
                columnVisibility = target
            } completion: {
                if pendingProgrammaticVisibility == target {
                    pendingProgrammaticVisibility = nil
                    isSyncingVisibility = false
                }
                syncFallbackTask?.cancel()
                syncFallbackTask = nil
            }
        } else {
            columnVisibility = target
            syncFallbackTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if pendingProgrammaticVisibility == target {
                    pendingProgrammaticVisibility = nil
                    isSyncingVisibility = false
                }
                syncFallbackTask = nil
            }
        }
    }

    @ToolbarContentBuilder
    private func contextualToolbarContent(chrome: TheaterChromeOutput) -> some ToolbarContent {
        let opacity = chrome.chromeOpacity
        let isInteractive = chrome.showsTopToolbarContent
        let items = app.activeToolbarItems
        let fadeAnim: Animation? = reduceMotion ? nil : ScenaTokens.Motion.lightsDownEase

        navigationToolbarItems(opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
        switch app.theaterRoute {
        case .library:
            if app.workspaceMode == .library {
                libraryToolbarItems(items: items, opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
            }
        case .podcasts:
            podcastsToolbarItems(items: items, opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
        case .cinema:
            cinemaToolbarItems(items: items, opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
        case .webChannel:
            webChannelToolbarItems(items: items, opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
        case .tubeWall:
            tubeWallToolbarItems(items: items, opacity: opacity, isInteractive: isInteractive, fadeAnim: fadeAnim)
        }
    }

    @ToolbarContentBuilder
    private func navigationToolbarItems(opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                app.navigateBack()
            } label: {
                Label(ScenaLocalized.webChannelBack, systemImage: "chevron.left")
            }
            .disabled(!app.canNavigateBack)
            .help(ScenaLocalized.webChannelBack)
            .accessibilityLabel(ScenaLocalized.webChannelBack)
            .opacity(opacity)
            .allowsHitTesting(isInteractive)
            .accessibilityHidden(!isInteractive)
            .animation(fadeAnim, value: opacity)

            Button {
                app.navigateForward()
            } label: {
                Label(ScenaLocalized.webChannelForward, systemImage: "chevron.right")
            }
            .disabled(!app.canNavigateForward)
            .help(ScenaLocalized.webChannelForward)
            .accessibilityLabel(ScenaLocalized.webChannelForward)
            .opacity(opacity)
            .allowsHitTesting(isInteractive)
            .accessibilityHidden(!isInteractive)
            .animation(fadeAnim, value: opacity)

            if app.theaterRoute == .webChannel,
               let descriptor = app.activeWebChannelDescriptor,
               let state = app.activeWebChannelState {
                Button {
                    app.webChannelPool.reloadOrStop(for: descriptor.id)
                } label: {
                    Label(
                        state.isLoading ? ScenaLocalized.toolbarStop : ScenaLocalized.webChannelReload,
                        systemImage: state.isLoading ? "xmark" : "arrow.clockwise"
                    )
                }
                .help(state.isLoading ? ScenaLocalized.webChannelStop : ScenaLocalized.webChannelReload)
                .accessibilityLabel(state.isLoading ? ScenaLocalized.webChannelStop : ScenaLocalized.webChannelReload)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ToolbarContentBuilder
    private func podcastsToolbarItems(items: [TheaterToolbarItem], opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        if items.contains(.podcastsAddFeed) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.isPodcastAddFeedSheetPresented = true
                } label: {
                    Label(ScenaLocalized.toolbarAddFeed, systemImage: "plus")
                }
                .help(ScenaLocalized.podcastsAddFeed)
                .accessibilityLabel(ScenaLocalized.podcastsAddFeed)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.podcastsRefresh) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await app.podcastsPlugin.store.refreshAll() }
                } label: {
                    Label(ScenaLocalized.toolbarRefresh, systemImage: "arrow.clockwise")
                }
                .disabled(app.podcastsPlugin.store.shows.isEmpty || app.podcastsPlugin.store.isRefreshing)
                .help(ScenaLocalized.podcastsRefreshAll)
                .accessibilityLabel(ScenaLocalized.podcastsRefreshAll)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ToolbarContentBuilder
    private func webChannelToolbarItems(items: [TheaterToolbarItem], opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        if let rating = app.activeWebChannelRating {
            let imdbEntry = rating.orderedEntries.first(where: { $0.source == .imdb && !$0.isSearchFallback })
            let doubanEntry = app.showDoubanInToolbar
                ? rating.orderedEntries.first(where: { $0.source == .douban })
                : nil
            if (imdbEntry?.url != nil) || (doubanEntry?.url != nil) {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let imdb = imdbEntry, let imdbURL = imdb.url {
                        Button {
                            app.openRatingURL(imdbURL)
                        } label: {
                            Label {
                                Text(ScenaLocalized.ratingsIMDbShort)
                            } icon: {
                                toolbarRatingIcon(symbolKey: "imdb", fallbackSystemImage: "film", score: imdb.value)
                            }
                        }
                        .help(toolbarRatingTooltip(name: ScenaLocalized.ratingsIMDbShort, entry: imdb))
                        .accessibilityLabel(toolbarRatingTooltip(name: ScenaLocalized.ratingsIMDbShort, entry: imdb))
                        .opacity(opacity)
                        .allowsHitTesting(isInteractive)
                        .accessibilityHidden(!isInteractive)
                        .animation(fadeAnim, value: opacity)
                    }
                    if let douban = doubanEntry, let doubanURL = douban.url {
                        let baseName = douban.isSearchFallback
                            ? ScenaLocalized.ratingsSearchOnDouban
                            : ScenaLocalized.ratingsDoubanShort
                        Button {
                            app.openRatingURL(doubanURL)
                        } label: {
                            Label {
                                Text(ScenaLocalized.ratingsDoubanShort)
                            } icon: {
                                toolbarRatingIcon(symbolKey: "douban", fallbackSystemImage: "star.circle", score: douban.value)
                            }
                        }
                        .help(toolbarRatingTooltip(name: baseName, entry: douban))
                        .accessibilityLabel(toolbarRatingTooltip(name: baseName, entry: douban))
                        .opacity(opacity)
                        .allowsHitTesting(isInteractive)
                        .accessibilityHidden(!isInteractive)
                        .animation(fadeAnim, value: opacity)
                    }
                }
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
            }
        }
        if items.contains(.webOverflowMenu), let descriptor = app.activeWebChannelDescriptor, let state = app.activeWebChannelState {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if descriptor.regionPresets.count > 1 {
                        let activePreset = descriptor.activeRegion(selectedID: state.activeRegionID)
                        Section {
                            Menu {
                                ForEach(descriptor.regionPresets) { preset in
                                    Button {
                                        app.webChannelPool.selectRegion(preset.id, for: descriptor)
                                    } label: {
                                        if preset.id == activePreset?.id {
                                            Label(preset.label, systemImage: "checkmark")
                                        } else {
                                            Text(preset.label)
                                        }
                                    }
                                }
                            } label: {
                                Label(
                                    "\(ScenaLocalized.webChannelRegion): \(activePreset?.id.uppercased() ?? "")",
                                    systemImage: "globe"
                                )
                            }
                        }
                    }

                    Section {
                        Button {
                            app.sendActiveWebChannelToVideoWall()
                        } label: {
                            Label(ScenaLocalized.webChannelSendToVideoWall, systemImage: "square.grid.3x3")
                        }
                        .disabled(!app.pluginManager.isEnabled(TubeWallPlugin.pluginID))

                        Button {
                            app.webChannelPool.openCurrentInSafari(for: descriptor)
                        } label: {
                            Label(ScenaLocalized.webChannelOpenInSafari, systemImage: "safari")
                        }

                        Button {
                            app.webChannelPool.reloadOrStop(for: descriptor.id)
                        } label: {
                            Label(
                                state.isLoading ? ScenaLocalized.webChannelStop : ScenaLocalized.webChannelReload,
                                systemImage: state.isLoading ? "xmark" : "arrow.clockwise"
                            )
                        }

                        Button {
                            app.webChannelPool.copyCurrentURL(for: descriptor)
                        } label: {
                            Label(ScenaLocalized.webChannelCopyLink, systemImage: "doc.on.doc")
                        }

                        Button {
                            app.webChannelPool.goHome(for: descriptor)
                        } label: {
                            Label(ScenaLocalized.webChannelHome, systemImage: "house")
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            app.webChannelPool.requestClearSession(for: descriptor.id)
                        } label: {
                            Label(ScenaLocalized.webChannelSignOut, systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    Label(ScenaLocalized.toolbarMore, systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                .help(ScenaLocalized.webChannelMore)
                .accessibilityLabel(ScenaLocalized.webChannelMore)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ViewBuilder
    private func toolbarRatingIcon(symbolKey: String, fallbackSystemImage: String, score: Double?) -> some View {
        HStack(spacing: ScenaTokens.Space.xs) {
            if let image = ChannelSymbolLoader.shared.templateImage(named: symbolKey, side: ScenaTokens.Space.faviconSize) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: ScenaTokens.Space.faviconSize, height: ScenaTokens.Space.faviconSize)
            } else {
                Image(systemName: fallbackSystemImage)
            }
            if let score {
                Text(String(format: "%.1f", score))
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold).monospacedDigit())
            }
        }
    }

    private func toolbarRatingTooltip(name: String, entry: RatingDisplayEntry) -> String {
        guard let value = entry.value else { return name }
        let formatted = String(format: "%.1f", value)
        if let votes = RatingPillItem.formattedVotes(entry.votes) {
            return "\(name) \(formatted) (\(votes))"
        }
        return "\(name) \(formatted)"
    }

    @ToolbarContentBuilder
    private func libraryToolbarItems(items: [TheaterToolbarItem], opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        if items.contains(.addFolder) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.promptAddLibraryFolder()
                } label: {
                    Label(ScenaLocalized.toolbarAddFolder, systemImage: "folder.badge.plus")
                }
                .help(ScenaLocalized.actionAddFolder)
                .accessibilityLabel(ScenaLocalized.actionAddFolder)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.openFile) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.promptOpenFile()
                } label: {
                    Label(ScenaLocalized.toolbarOpenFile, systemImage: "doc.badge.plus")
                }
                .help(ScenaLocalized.actionOpenFile)
                .accessibilityLabel(ScenaLocalized.actionOpenFile)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.openURL) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.promptOpenURL()
                } label: {
                    Label(ScenaLocalized.toolbarOpenURL, systemImage: "link.badge.plus")
                }
                .help(ScenaLocalized.actionOpenURL)
                .accessibilityLabel(ScenaLocalized.actionOpenURL)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.refreshLibrary) {
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.refreshLibrary()
                } label: {
                    Label(ScenaLocalized.toolbarRefresh, systemImage: "arrow.clockwise")
                }
                .help(ScenaLocalized.toolbarRefreshLibrary)
                .accessibilityLabel(ScenaLocalized.toolbarRefreshLibrary)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ToolbarContentBuilder
    private func tubeWallToolbarItems(items: [TheaterToolbarItem], opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        if items.contains(.tubeWallOpenFolder) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.tubeWallPlugin.controller.promptOpenFolder()
                } label: {
                    Label(ScenaLocalized.toolbarOpenFolder, systemImage: "folder.badge.plus")
                }
                .help(ScenaLocalized.tubeWallOpenFolder)
                .accessibilityLabel(ScenaLocalized.tubeWallOpenFolder)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.tubeWallStreamURL) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.tubeWallPlugin.controller.isStreamSheetPresented = true
                } label: {
                    Label(ScenaLocalized.toolbarStreamURL, systemImage: "globe")
                }
                .help(ScenaLocalized.tubeWallStreamURL)
                .accessibilityLabel(ScenaLocalized.tubeWallStreamURL)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }

        if items.contains(.tubeWallDirectorMenu) {
            let wall = app.tubeWallPlugin.controller
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Section(ScenaLocalized.tubeWallDirector) {
                        ForEach(DirectorMode.allCases) { mode in
                            Button {
                                wall.applyDirectorMode(mode)
                            } label: {
                                if wall.directorMode == mode {
                                    Label(mode.localizedDisplayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.localizedDisplayName)
                                }
                            }
                        }
                    }

                    Section {
                        Button {
                            wall.togglePreCue()
                        } label: {
                            Label(
                                ScenaLocalized.tubeWallPreCue,
                                systemImage: wall.preCueEnabled ? "checkmark.circle.fill" : "bolt.slash"
                            )
                        }

                        Button {
                            wall.triggerNextCut()
                        } label: {
                            Label("\(ScenaLocalized.tubeWallNextCut) (N)", systemImage: "forward.end.fill")
                        }
                    }

                    Section(ScenaLocalized.tubeWallLayout) {
                        ForEach(WallLayoutStyle.allCases) { style in
                            Button {
                                wall.applyLayoutStyle(style)
                            } label: {
                                if wall.layoutStyle == style {
                                    Label(style.localizedDisplayName, systemImage: "checkmark")
                                } else {
                                    Label(style.localizedDisplayName, systemImage: style.systemImage)
                                }
                            }
                        }
                    }
                } label: {
                    Label(ScenaLocalized.tubeWallDirector, systemImage: "wand.and.stars")
                }
                .menuIndicator(.hidden)
                .help(ScenaLocalized.tubeWallDirector)
                .accessibilityLabel(ScenaLocalized.tubeWallDirector)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ToolbarContentBuilder
    private func cinemaToolbarItems(items: [TheaterToolbarItem], opacity: Double, isInteractive: Bool, fadeAnim: Animation?) -> some ToolbarContent {
        if items.contains(.inspectorToggle) {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.toggleInspector()
                } label: {
                    Label(ScenaLocalized.navInspector, systemImage: "sidebar.trailing")
                }
                .help(ScenaLocalized.navInspector)
                .accessibilityLabel(ScenaLocalized.navInspector)
                .opacity(opacity)
                .allowsHitTesting(isInteractive)
                .accessibilityHidden(!isInteractive)
                .animation(fadeAnim, value: opacity)
            }
        }
    }

    @ViewBuilder
    private func detailContent(chrome: TheaterChromeOutput) -> some View {
        if let channel = app.activeWebChannel {
            let descriptor = channel.descriptor
            WebChannelStageView(
                descriptor: descriptor,
                pluginDirectoryURL: channel.directoryURL,
                isEdgeToEdge: chrome.isEdgeToEdge,
                pool: app.webChannelPool
            )
            .id(descriptor.id)
        } else if let stagePlugin = app.activeWorkspaceStagePlugin {
            if stagePlugin.manifest.id == TubeWallPlugin.pluginID {
                WallStageView(
                    controller: app.tubeWallPlugin.controller,
                    isAnyModalPresented: app.isOpenURLSheetPresented
                )
            } else if stagePlugin.manifest.id == PodcastsPlugin.pluginID {
                PodcastsStageView(
                    store: app.podcastsPlugin.store,
                    isAddFeedSheetPresented: $app.isPodcastAddFeedSheetPresented,
                    onPlayEpisode: { episode, show in
                        app.playPodcastEpisode(episode, show: show)
                    },
                    onApplyVoiceClarity: {
                        app.applyVoiceClarityEQPreset()
                    },
                    onSelectShowSpeed: { show, rate in
                        if let currentURL = app.session.currentURL,
                           let match = app.podcastsPlugin.store.findEpisode(byPlaybackURL: currentURL),
                           match.1.id == show.id {
                            app.session.setRate(rate ?? 1.0)
                        }
                    }
                )
            } else if let stageView = stagePlugin.makeWorkspaceStageView() {
                stageView
            }
        } else if app.workspaceMode == .recentlyWatched {
            RecentlyWatchedView(app: app)
        } else if app.workspaceMode == .library,
                  app.pluginManager.isEnabled(LibraryPlugin.pluginID) {
            let shelf: AnyView? = app.visibleWatchHistoryEntries.isEmpty
                ? nil
                : AnyView(WatchHistoryShelfView(app: app))
            LibraryMediaSourceView(store: app.libraryPlugin.store, topShelf: shelf)
        } else if app.workspaceMode == .library,
                  let sourcePlugin = app.pluginManager.mediaSourcePlugins.first,
                  let sourceView = sourcePlugin.makeMediaSourceView() {
            sourceView
        } else {
            cinemaStage(chrome: chrome)
        }
    }

    private func cinemaStage(chrome: TheaterChromeOutput) -> some View {
        let isHUDShown = chrome.chromeOpacity > 0.01 && app.session.currentURL != nil
        let subtitleLift: CGFloat = isHUDShown && hudHeight > 0
            ? hudHeight + ScenaTokens.Space.hudBottomOffset + ScenaTokens.Space.subtitleHudGap
            : ScenaTokens.Space.subtitleBottomMargin
        let fadeAnim: Animation? = reduceMotion ? nil : ScenaTokens.Motion.lightsDownEase

        return ZStack(alignment: .bottom) {
            ScenaTokens.Palette.cinemaStage
                .ignoresSafeArea()

            if app.session.currentURL != nil {
                if app.session.isAudioOnly {
                    AudioNowPlayingStageView(app: app)
                } else {
                    PlayerSurfaceView(
                        player: app.session.avPlayer,
                        activeBackendKind: app.session.activeBackendKind,
                        mpvBackend: app.session.mpvBackend,
                        singleClickPauseEnabled: app.singleClickPause,
                        videoTransform: app.session.videoTransform,
                        naturalAspectRatio: app.session.naturalVideoAspectRatio,
                        onSingleClick: {
                            app.togglePlayPauseWithOSD()
                        },
                        onDoubleClick: { window in
                            app.toggleFullScreen(in: window)
                        },
                        onPlayPause: {
                            app.togglePlayPauseWithOSD()
                        },
                        onSkip: { delta in
                            app.skipWithOSD(by: delta)
                        },
                        onFirstVideoFrameReady: {
                            app.session.markFirstVideoFrameRendered()
                        },
                        contextMenuBuilder: {
                            cinemaContextMenuBuilder?.buildMenu()
                        }
                    )
                    .ignoresSafeArea()

                    if !app.session.hasRenderedFirstVideoFrame {
                        cinemaStartupPosterOverlay()
                            .allowsHitTesting(false)
                            .ignoresSafeArea()
                            .transition(.opacity)
                    }

                    if app.session.isExternalPlaybackActive {
                        airPlayActiveStageCard(session: app.session)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(ScenaLocalized.emptyPlayerTitle, systemImage: "play.circle")
                } description: {
                    Text(ScenaLocalized.emptyPlayerSubtitle)
                } actions: {
                    Button(ScenaLocalized.actionOpenFile) {
                        app.promptOpenFile()
                    }
                    .adaptiveGlassButton(prominent: true)
                }
                .foregroundStyle(.secondary)
            }

            if app.session.currentURL != nil {
                if isHUDShown {
                    LinearGradient(
                        colors: [
                            .clear,
                            ScenaTokens.Palette.cinemaStage.opacity(ScenaTokens.Opacity.hudScrimBottom)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: ScenaTokens.Space.hudScrimHeight)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .ignoresSafeArea(edges: .bottom)
                    .transition(.opacity)
                }

                SubtitleOverlayView(
                    text: app.session.activeSubtitleText,
                    secondaryText: app.session.activeSecondaryCueText,
                    secondaryTopAnchored: app.secondarySubtitleTopAnchored,
                    compact: false,
                    bottomLift: isHUDShown && hudHeight > 0 ? subtitleLift : 0,
                    appearance: app.subtitleAppearance,
                    stageHeight: stageHeight,
                    topSafeInset: ScenaTokens.Space.toolbarHeight + ScenaTokens.Space.base
                )
            }

            PlaybackOSDView(message: app.osdMessage)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            if app.session.shouldShowBufferingIndicator {
                let bufferingBottomLift: CGFloat = isHUDShown && hudHeight > 0
                    ? hudHeight + ScenaTokens.Space.hudBottomOffset + ScenaTokens.Space.md
                    : ScenaTokens.Space.lg
                HStack(spacing: ScenaTokens.Space.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(bufferingStatusText)
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, ScenaTokens.Space.md)
                .padding(.vertical, ScenaTokens.Space.sm)
                .adaptiveGlass(in: Capsule())
                .padding(.bottom, bufferingBottomLift)
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if let errorText = app.session.statusError {
                VStack {
                    HStack(spacing: ScenaTokens.Space.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)

                        Text(errorText)
                            .font(.system(size: ScenaTokens.FontSize.footnote))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Spacer(minLength: ScenaTokens.Space.xs)

                        Button(ScenaLocalized.actionRetry) {
                            app.retryCurrentMedia()
                        }
                        .adaptiveGlassButton()
                        .controlSize(.small)

                        Button(ScenaLocalized.actionOpenInDefaultApp) {
                            app.openCurrentMediaInDefaultApp()
                        }
                        .adaptiveGlassButton()
                        .controlSize(.small)
                        .disabled(app.session.currentURL == nil)

                        Button(ScenaLocalized.actionDismiss) {
                            app.session.dismissError()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                    }
                    .padding(.horizontal, ScenaTokens.Space.base)
                    .padding(.vertical, ScenaTokens.Space.sm)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.hud))
                    .frame(maxWidth: ScenaTokens.Space.errorPillMaxWidth)
                    .padding(.top, ScenaTokens.Space.lg)
                    .padding(.horizontal, ScenaTokens.Space.lg)
                    Spacer()
                }
            }

            if isHUDShown {
                TransportHUDView(app: app, isVisible: isHUDShown) {
                    openWindow(id: "mini-player")
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    hudHeight = newHeight
                }
                .padding(.horizontal, ScenaTokens.Space.lg)
                .padding(.bottom, ScenaTokens.Space.hudBottomOffset)
                .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if newHeight > 0 {
                stageHeight = newHeight
            }
        }
        .animation(fadeAnim, value: isHUDShown)
        .animation(reduceMotion ? nil : .easeOut(duration: ScenaTokens.Motion.baseSeconds), value: app.session.hasRenderedFirstVideoFrame)
        .animation(reduceMotion ? nil : ScenaTokens.Motion.subtleSnap, value: app.session.shouldShowBufferingIndicator)
        .onChange(of: isHUDShown) { _, shown in
            app.session.setTimeDisplayVisible(shown, for: "cinema-hud")
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bufferingStatusText: String {
        let base = ScenaLocalized.inspectorChannelLoading
        guard let progress = app.session.bufferingProgress,
              progress.isFinite,
              progress >= 0,
              progress <= 1 else {
            return base
        }
        let pct = Int((progress * 100).rounded())
        return "\(base) \(pct)%"
    }

    @ViewBuilder
    private func cinemaStartupPosterOverlay() -> some View {
        if let data = app.session.artworkData, let nsImage = NSImage(data: data) {
            ZStack {
                ScenaTokens.Palette.cinemaStage
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ScenaTokens.Palette.cinemaStage
                    .opacity(ScenaTokens.Opacity.wallScrim)
            }
        } else if let raw = app.activeRemoteArtworkURL,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" {
            ZStack {
                ScenaTokens.Palette.cinemaStage
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Color.clear
                    }
                }
                ScenaTokens.Palette.cinemaStage
                    .opacity(ScenaTokens.Opacity.wallScrim)
            }
        }
    }

    private func airPlayActiveStageCard(session: PlaybackSession) -> some View {
        VStack(spacing: ScenaTokens.Space.md) {
            Image(systemName: "airplayvideo")
                .font(.system(size: ScenaTokens.Space.controlLg, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(spacing: ScenaTokens.Space.xs) {
                Text(ScenaLocalized.airplayActiveTitle)
                    .font(.system(size: ScenaTokens.FontSize.title, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(session.title)
                    .font(.system(size: ScenaTokens.FontSize.headline))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            if case .external = session.subtitleSelection {
                HStack(spacing: ScenaTokens.Space.xs) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .accessibilityHidden(true)
                    Text(ScenaLocalized.airplayExternalSubtitleNote)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, ScenaTokens.Space.md)
                .padding(.vertical, ScenaTokens.Space.rowPadV)
                .background(
                    Color.primary.opacity(ScenaTokens.Opacity.subtleFill),
                    in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm, style: .continuous)
                )
            }
        }
        .padding(.horizontal, ScenaTokens.Space.xl)
        .padding(.vertical, ScenaTokens.Space.lg)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.lg, style: .continuous))
        .frame(maxWidth: ScenaTokens.Space.errorPillMaxWidth)
        .padding(.horizontal, ScenaTokens.Space.lg)
        .accessibilityElement(children: .combine)
    }

    private func resolveKeyScope(for window: NSWindow?) -> TheaterKeyScope {
        if let window {
            let identifier = window.identifier?.rawValue ?? ""
            if identifier.contains("mini-player") || window.title == ScenaLocalized.navMiniPlayer {
                return .miniPlayer
            }
            let lowerID = identifier.lowercased()
            let mainWin = ScenaIconPresenceController.preferredMainWindow(in: NSApp?.windows ?? [])
            let isMainWindow = (mainWin != nil && window === mainWin)
                || lowerID.contains("main")
            guard isMainWindow,
                  !lowerID.contains("settings"),
                  !lowerID.contains("keyboard-shortcuts"),
                  !lowerID.contains("web-auth-popup"),
                  !lowerID.contains("tray-popover-preview") else {
                return .none
            }
        }
        if app.workspaceMode == .cinema && app.session.currentURL != nil {
            return .cinema
        }
        if app.workspaceMode == .stage(pluginID: TubeWallPlugin.pluginID)
            && !app.isOpenURLSheetPresented
            && !app.tubeWallPlugin.controller.isStreamSheetPresented
            && !app.tubeWallPlugin.controller.isShortcutsPopoverPresented
            && app.pendingTrashHeroTile == nil
            && app.tubeWallPlugin.controller.pendingRenameCollection == nil {
            return .tubeWall
        }
        return .none
    }

    private func handleKeyboardAction(_ action: TheaterKeyboardMonitor.TheaterKeyAction, window: NSWindow?) -> Bool {
        switch action {
        case .togglePlayPause:
            if resolveKeyScope(for: window) == .miniPlayer {
                app.togglePlayPauseWithOSD()
            } else if app.workspaceMode == .stage(pluginID: TubeWallPlugin.pluginID) {
                app.tubeWallPlugin.controller.toggleHeroPlayPause()
            } else {
                app.togglePlayPauseWithOSD()
            }
            return true
        case .skip(let delta):
            app.skipWithOSD(by: delta)
            return true
        case .adjustVolume(let delta):
            app.adjustVolumeWithOSD(by: delta)
            return true
        case .toggleMute:
            app.toggleMuteWithOSD()
            return true
        case .toggleFullScreen:
            app.toggleFullScreen(in: window)
            return true
        case .escape:
            if window?.styleMask.contains(.fullScreen) == true {
                app.toggleFullScreen(in: window)
                return true
            }
            if resolveKeyScope(for: window) == .miniPlayer {
                dismissWindow(id: "mini-player")
                return true
            }
            if app.session.statusError != nil {
                app.session.dismissError()
                return true
            }
            return false
        case .adjustSpeed(let delta):
            app.adjustSpeedWithOSD(by: delta)
            return true
        case .stepFrame(let count):
            app.stepFrameWithOSD(by: count)
            return true
        case .seekFraction(let fraction):
            app.seekFractionWithOSD(fraction)
            return true
        case .toggleSubtitles:
            app.toggleSubtitlesWithOSD()
            return true
        case .nextQueueItem:
            guard app.session.queue.hasNext else { return false }
            app.playNextInQueue()
            return true
        case .previousQueueItem:
            guard app.session.queue.hasPrevious else { return false }
            app.playPreviousInQueue()
            return true
        case .nextChapter:
            guard !app.session.chapters.isEmpty else { return false }
            app.nextChapterWithOSD()
            return true
        case .previousChapter:
            guard !app.session.chapters.isEmpty else { return false }
            app.previousChapterWithOSD()
            return true
        case .setLoopA:
            app.setLoopPointAWithOSD()
            return true
        case .setLoopB:
            app.setLoopPointBWithOSD()
            return true
        case .clearABLoop:
            app.clearABLoopWithOSD()
            return true
        case .wallNextCut:
            app.tubeWallPlugin.controller.triggerNextCut()
            return true
        case .wallToggleFavorite:
            if let hero = app.tubeWallPlugin.controller.visibleTiles.first(where: { $0.id == app.tubeWallPlugin.controller.heroTileID }) {
                app.tubeWallPlugin.controller.toggleFavorite(tile: hero)
                return true
            }
            return false
        case .wallBookmarkMoment:
            if let hero = app.tubeWallPlugin.controller.visibleTiles.first(where: { $0.id == app.tubeWallPlugin.controller.heroTileID }) {
                app.tubeWallPlugin.controller.bookmarkCurrentMoment(tile: hero)
                return true
            }
            return false
        case .wallUndoTrash:
            guard app.tubeWallPlugin.controller.undoRecord != nil else { return false }
            app.tubeWallPlugin.controller.undoLastTrash()
            return true
        case .wallRequestTrashHero:
            if let hero = app.tubeWallPlugin.controller.visibleTiles.first(where: { $0.id == app.tubeWallPlugin.controller.heroTileID }) {
                app.pendingTrashHeroTile = hero
                return true
            }
            return false
        }
    }

    private func handleWindowDrop(_ providers: [NSItemProvider]) -> Bool {
        final class CollectedURLs: @unchecked Sendable {
            let lock = NSLock()
            var urls: [URL] = []
            func append(_ url: URL) {
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
            func snapshot() -> [URL] {
                lock.lock()
                defer { lock.unlock() }
                return urls
            }
        }
        let bucket = CollectedURLs()
        let group = DispatchGroup()
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    if let url { bucket.append(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    if let url { bucket.append(url) }
                }
            }
        }
        guard accepted else { return false }
        group.notify(queue: .main) {
            app.openDroppedURLs(bucket.snapshot())
        }
        return true
    }
}

/// Isolated sidebar view so pointer-idle ticks, HUD height changes, and Lights-Down
/// opacity fades in `MainShellView` never re-evaluate the sidebar `List` or channel badges.
private struct ScenaSidebarView: View {
    @Bindable var app: AppModel
    let openWindow: OpenWindowAction

    private var sidebarSelectionBinding: Binding<String?> {
        Binding(
            get: { app.effectiveSidebarID },
            set: { app.handleSidebarSelection($0) }
        )
    }

    var body: some View {
        let grouped = app.groupedSidebarSections()

        List(selection: sidebarSelectionBinding) {
            Section(ScenaLocalized.navLibrarySection) {
                if app.session.currentURL != nil {
                    sidebarRow(
                        title: ScenaLocalized.navNowPlaying,
                        systemImage: "play.rectangle.fill",
                        isLivePlaying: app.session.isPlaying,
                        isMuted: app.session.isMuted,
                        onToggleMute: {
                            app.toggleMuteWithOSD()
                        },
                        badgeCount: nil
                    )
                    .tag(AppModel.nowPlayingSidebarID)
                    .contextMenu {
                        Section {
                            Button(app.session.isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay) {
                                app.togglePlayPauseWithOSD()
                            }
                            Button(app.session.isMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute) {
                                app.toggleMuteWithOSD()
                            }
                            Button(ScenaLocalized.navMiniPlayer) {
                                openWindow(id: "mini-player")
                            }
                            if let url = app.session.currentURL, url.isFileURL {
                                Button(ScenaLocalized.historyRevealInFinder) {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                        }
                        Section {
                            Button(ScenaLocalized.actionCloseMedia, role: .destructive) {
                                app.session.close()
                            }
                        }
                    }
                }

                sidebarRow(
                    title: ScenaLocalized.navRecentlyWatched,
                    systemImage: "clock.arrow.circlepath",
                    isLivePlaying: false,
                    isMuted: false,
                    onToggleMute: nil,
                    badgeCount: app.visibleWatchHistoryEntries.isEmpty ? nil : app.visibleWatchHistoryEntries.count
                )
                .tag(AppModel.recentlyWatchedSidebarID)

                ForEach(grouped.libraryItems) { item in
                    watchStageRow(item)
                }
            }

            if grouped.showsVideoSection {
                Section(ScenaLocalized.navSectionVideo) {
                    ForEach(grouped.videoStageItems) { item in
                        watchStageRow(item)
                    }
                    ForEach(grouped.videoChannelItems) { item in
                        channelSidebarRow(item)
                    }
                }
            }

            if grouped.showsAudioSection {
                Section(ScenaLocalized.navSectionAudio) {
                    ForEach(grouped.audioStageItems) { item in
                        watchStageRow(item)
                    }
                    ForEach(grouped.audioChannelItems) { item in
                        channelSidebarRow(item)
                    }
                }
            }

            if grouped.showsReadingSection {
                Section(ScenaLocalized.navSectionReading) {
                    ForEach(grouped.readingChannelItems) { item in
                        channelSidebarRow(item)
                    }
                }
            }

            if grouped.showsOtherSection {
                Section(ScenaLocalized.navSectionOther) {
                    ForEach(grouped.otherChannelItems) { item in
                        channelSidebarRow(item)
                    }
                }
            }

            if grouped.showsSecretSection {
                Section(ScenaLocalized.navSectionSecret) {
                    ForEach(grouped.secretChannelItems) { item in
                        channelSidebarRow(item)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func watchStageRow(_ item: SidebarNavItem) -> some View {
        let isWall = (item.id == TubeWallPlugin.stageSidebarID)
        let isLib = (item.id == LibraryPlugin.allVideosSidebarID)
        return sidebarRow(
            title: item.title,
            systemImage: item.systemImage,
            isLivePlaying: isWall && app.tubeWallPlugin.isAnyTilePlaying,
            isMuted: isWall && app.tubeWallPlugin.controller.globalMuted,
            onToggleMute: isWall ? { app.tubeWallPlugin.controller.toggleGlobalMute() } : nil,
            badgeCount: item.badgeCount
        )
        .tag(item.id)
        .contextMenu {
            Button(ScenaLocalized.actionOpen) {
                app.handleSidebarSelection(item.id)
            }
            if isLib {
                Button(ScenaLocalized.toolbarRefresh) {
                    app.refreshLibrary()
                }
                .disabled(!app.canRefreshLibrary)
            } else if isWall {
                Button(ScenaLocalized.tubeWallNextCut) {
                    app.tubeWallPlugin.controller.triggerNextCut()
                }
                Button(app.tubeWallPlugin.controller.globalMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute) {
                    app.tubeWallPlugin.controller.toggleGlobalMute()
                }
            }
        }
    }

    private func channelSidebarRow(_ item: SidebarNavItem) -> some View {
        let channel = app.webChannelsPlugin.channel(forSidebarItemID: item.id)
        let descriptor = channel?.descriptor
        let channelID = channel.map { $0.descriptor.id }
        let pluginDir = channel?.directoryURL
        let channelSymbol = ChannelSymbolLoader.shared.symbol(
            forChannelID: channelID,
            homeURL: descriptor?.homeURL,
            pluginDirectoryURL: pluginDir
        )
        let isSelected = app.effectiveSidebarID == item.id
        let isChannelLive = channelID.map { app.webChannelPool.isChannelPlaying($0) } ?? false
        let isChannelMuted = channelID.map { app.webChannelPool.isChannelMuted($0) } ?? false
        let isPinned = channel.map { app.webChannelsPlugin.catalogStore.isChannelPinned($0.id) } ?? false
        return sidebarRow(
            title: item.title,
            systemImage: item.systemImage,
            channelSymbol: channelSymbol,
            isChannelRow: true,
            isSelected: isSelected,
            isLivePlaying: isChannelLive,
            isMuted: isChannelMuted,
            onToggleMute: channelID.map { id in { app.webChannelPool.toggleChannelMute(for: id) } },
            badgeCount: nil
        )
        .tag(item.id)
        .contextMenu {
            if let desc = descriptor, let channel {
                Section {
                    Button(ScenaLocalized.webChannelOpenInSafari) {
                        app.webChannelPool.openCurrentInSafari(for: desc)
                    }
                    Button(ScenaLocalized.webChannelCopyLink) {
                        app.webChannelPool.copyCurrentURL(for: desc)
                    }
                    Button(isChannelMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute) {
                        app.webChannelPool.toggleChannelMute(for: desc.id)
                    }
                    Button(isPinned ? ScenaLocalized.channelsUnpin : ScenaLocalized.channelsPin) {
                        app.webChannelsPlugin.catalogStore.togglePinChannel(channel.id)
                    }
                    if app.pluginManager.isEnabled(TubeWallPlugin.pluginID) {
                        Button(ScenaLocalized.webChannelSendToVideoWall) {
                            app.selectWebChannel(pluginID: channel.id)
                            app.sendActiveWebChannelToVideoWall()
                        }
                    }
                }
                Section {
                    Button(ScenaLocalized.webChannelSignOut, role: .destructive) {
                        app.webChannelPool.requestClearSession(for: desc.id)
                    }
                }
            }
        }
        .onAppear {
            ChannelSymbolLoader.shared.ensureExternalSymbolLoaded(for: pluginDir)
        }
        .onHover { hovering in
            guard let desc = descriptor, !app.isChannelSecret(desc.id) else { return }
            if hovering {
                app.webChannelPool.schedulePreconnect(for: desc)
            } else {
                app.webChannelPool.cancelPendingPreconnect(for: desc.id)
            }
        }
    }

    @ViewBuilder
    private func sidebarRow(
        title: String,
        systemImage: String,
        channelSymbol: ChannelSVGDocument? = nil,
        isChannelRow: Bool = false,
        isSelected: Bool = false,
        isLivePlaying: Bool,
        isMuted: Bool,
        onToggleMute: (() -> Void)?,
        badgeCount: Int?
    ) -> some View {
        let row = HStack(spacing: ScenaTokens.Space.sm) {
            Group {
                if isChannelRow {
                    ChannelIconBadge.sidebar(
                        symbol: channelSymbol,
                        systemImage: systemImage
                    )
                    .foregroundStyle(isSelected ? .primary : .secondary)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: ScenaTokens.FontSize.body, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(
                            width: ScenaTokens.Space.channelBadgeSidebar,
                            height: ScenaTokens.Space.channelBadgeSidebar
                        )
                        .accessibilityHidden(true)
                }
            }
            .frame(
                width: ScenaTokens.Space.channelBadgeSidebar,
                height: ScenaTokens.Space.channelBadgeSidebar
            )

            Text(title)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: ScenaTokens.Space.none)
            if isLivePlaying {
                if let onToggleMute {
                    Button(action: onToggleMute) {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(isMuted ? Color.secondary : Color.accentColor)
                            .frame(width: ScenaTokens.Space.webControlHitSize, height: ScenaTokens.Space.webControlHitSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(isMuted ? ScenaLocalized.navUnmuteSource : ScenaLocalized.navMuteSource)
                    .accessibilityLabel(isMuted ? ScenaLocalized.navUnmuteSource : ScenaLocalized.navMuteSource)
                } else {
                    Circle()
                        .fill(Color.accentColor.opacity(ScenaTokens.Opacity.liveDotActive))
                        .frame(
                            width: ScenaTokens.Space.curveMarkerDot,
                            height: ScenaTokens.Space.curveMarkerDot
                        )
                        .accessibilityLabel(ScenaLocalized.statusPlaying)
                }
            }
        }

        if let badgeCount, badgeCount > 0 {
            row.badge(badgeCount)
        } else {
            row
        }
    }
}
