import ScenaDesignSystem
import ScenaEngine
import ScenaPluginSDK
import SwiftUI
import TubeWallCore
import TubeWallPlugin
import WebChannelCore

public struct InspectorContainerView: View {
    @Bindable var app: AppModel

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        let pluginPanes = app.activeInspectorPanes
        let hasPluginTabs = app.theaterRoute == .cinema && !pluginPanes.isEmpty

        ZStack(alignment: .top) {
            ScenaTokens.Palette.controlBackground
                .ignoresSafeArea()

            VStack(spacing: ScenaTokens.Space.none) {
                if hasPluginTabs {
                    Picker(ScenaLocalized.inspectorSectionPickerLabel, selection: $app.selectedInspectorTabID) {
                        Text(ScenaLocalized.inspectorTracksInfo).tag("core.tracks")
                        ForEach(pluginPanes) { pane in
                            Text(pane.title).tag(pane.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal, ScenaTokens.Space.md)
                    .padding(.vertical, ScenaTokens.Space.sm)
                    Divider() // faber-allow: semantic-separator separate segmented tab bar from inspector content
                }

                Group {
                    switch app.theaterRoute {
                    case .webChannel:
                        webChannelInspectorView
                    case .tubeWall:
                        videoWallInspectorView
                    case .cinema:
                        if app.selectedInspectorTabID == "core.tracks" {
                            tracksAndInfoView
                        } else if let pane = pluginPanes.first(where: { $0.id == app.selectedInspectorTabID }) {
                            pane.view
                        } else {
                            tracksAndInfoView
                        }
                    case .library, .podcasts:
                        tracksAndInfoView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(minWidth: ScenaTokens.Space.sidebarMinWidth, idealWidth: ScenaTokens.Space.inspectorWidth)
    }

    @ViewBuilder
    private var webChannelInspectorView: some View {
        if let descriptor = app.activeWebChannelDescriptor,
           let state = app.activeWebChannelState {
            let activeURL = state.currentURL ?? descriptor.effectiveHomeURL(selectedRegionID: state.activeRegionID)
            let activeRegion = descriptor.activeRegion(selectedID: state.activeRegionID)

            List {
                Section(ScenaLocalized.inspectorChannelInfo) {
                    inspectorRow(ScenaLocalized.inspectorChannelService, value: descriptor.name)
                    if let host = activeURL?.host {
                        inspectorRow(ScenaLocalized.inspectorChannelHost, value: host)
                    }
                    if let region = activeRegion {
                        Picker(
                            ScenaLocalized.webChannelRegion,
                            selection: Binding(
                                get: { region.id },
                                set: { app.webChannelPool.selectRegion($0, for: descriptor) }
                            )
                        ) {
                            ForEach(descriptor.regionPresets) { preset in
                                Text(preset.label).tag(preset.id)
                            }
                        }
                    }
                    inspectorRow(
                        ScenaLocalized.inspectorChannelSession,
                        value: app.webChannelPool.isChannelPlaying(descriptor.id)
                            ? ScenaLocalized.statusPlaying
                            : (state.isLoading ? ScenaLocalized.inspectorChannelLoading : ScenaLocalized.statusReady)
                    )
                    inspectorRow(ScenaLocalized.inspectorChannelZoom, value: "\(Int((state.pageZoom * 100).rounded()))%")
                }

                if let rating = app.activeWebChannelRating {
                    Section(ScenaLocalized.inspectorRatingsSection) {
                        RatingPillView(
                            items: rating.toPillItems(),
                            mode: .full,
                            onOpenURL: { app.openRatingURL($0) }
                        )
                        if rating.status == .ambiguous {
                            Text(ScenaLocalized.ratingsAmbiguousMatch)
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .foregroundStyle(.secondary)
                        }
                        if !rating.imdbIndexPresent {
                            Text(ScenaLocalized.inspectorRatingsDownloadHint)
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .foregroundStyle(.secondary)
                            Button {
                                Task { await app.refreshIMDbRatings(force: false) }
                            } label: {
                                Label(
                                    app.isRefreshingIMDb
                                        ? ScenaLocalized.settingsRatingsIMDbRefreshing
                                        : ScenaLocalized.ratingsIMDbIndexMissingShort,
                                    systemImage: "arrow.down.circle"
                                )
                            }
                            .disabled(app.isRefreshingIMDb)
                        }
                    }
                }

                AvailableOnSectionView(app: app)

                Section(ScenaLocalized.inspectorActions) {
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

                    Button(role: .destructive) {
                        app.webChannelPool.requestClearSession(for: descriptor.id)
                    } label: {
                        Label(ScenaLocalized.webChannelSignOut, systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        } else {
            ContentUnavailableView {
                Label(ScenaLocalized.inspectorChannelInfo, systemImage: "globe")
            } description: {
                Text(ScenaLocalized.inspectorSelectChannelHint)
            }
        }
    }

    private var videoWallInspectorView: some View {
        let controller = app.tubeWallPlugin.controller
        let heroTile = controller.visibleTiles.first(where: { $0.id == controller.heroTileID })
        let heroRecord = heroTile.flatMap { controller.favoriteRecord(for: $0) }

        return List {
            Section(ScenaLocalized.inspectorWallInfo) {
                inspectorRow(ScenaLocalized.inspectorTiles, value: "\(controller.visibleTiles.count)")
                inspectorRow(ScenaLocalized.tubeWallLayout, value: controller.layoutStyle.localizedDisplayName)
                if let heroTile {
                    inspectorRow(ScenaLocalized.inspectorHero, value: heroTile.displayTitle)
                    inspectorRow(ScenaLocalized.inspectorHeroTime, value: WallStageController.formatClock(heroTile.currentTime))
                }
                Picker(
                    ScenaLocalized.wallDirectorPacing,
                    selection: Binding(
                        get: { controller.activeDirectorPreset ?? .balanced },
                        set: { controller.applyDirectorPreset($0) }
                    )
                ) {
                    ForEach(DirectorPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section(ScenaLocalized.inspectorBookmarks) {
                if let bookmarks = heroRecord?.bookmarks, !bookmarks.isEmpty, let heroTile {
                    ForEach(bookmarks) { marker in
                        Button {
                            heroTile.seek(to: marker.time)
                        } label: {
                            HStack {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(ScenaTokens.Palette.bookmarkGold)
                                Text(marker.label)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(WallStageController.formatClock(marker.time))
                                    .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                } else {
                    Text(ScenaLocalized.inspectorNoBookmarks)
                        .font(.system(size: ScenaTokens.FontSize.footnote))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var tracksAndInfoView: some View {
        let session = app.session
        if let info = session.mediaInfo {
            List {
                Section(ScenaLocalized.inspectorMediaInfo) {
                    inspectorRow(ScenaLocalized.inspectorTitle, value: info.title)
                    inspectorRow(ScenaLocalized.inspectorContainer, value: info.container)
                    inspectorRow(ScenaLocalized.inspectorQuality, value: session.mediaSummaryLabel)
                    inspectorRow(ScenaLocalized.inspectorDuration, value: TimeFormatter.clockString(info.duration))
                    if let res = info.resolutionLabel {
                        inspectorRow(ScenaLocalized.inspectorResolution, value: res)
                    }
                    if let bytes = info.fileSizeBytes {
                        inspectorRow(ScenaLocalized.inspectorSize, value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    }
                }

                Section(ScenaLocalized.inspectorAudioTrack) {
                    if session.audioTracks.isEmpty {
                        Text(ScenaLocalized.audioNone)
                            .foregroundStyle(.secondary)
                    } else {
                        let selectedID = session.audioTracks.first(where: \.isSelected)?.id ?? session.audioTracks[0].id
                        Picker(
                            ScenaLocalized.inspectorAudioTrack,
                            selection: Binding(
                                get: { selectedID },
                                set: { session.selectAudioTrack($0) }
                            )
                        ) {
                            ForEach(session.audioTracks) { track in
                                Text(track.displayName).tag(track.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    AudioDSPControlsView(
                        session: session,
                        compact: true,
                        outputDeviceManager: app.audioOutputDeviceManager,
                        onSelectOutputDevice: { app.selectAudioOutputDevice(uid: $0) }
                    )
                }

                Section(ScenaLocalized.inspectorSubtitles) {
                    Picker(
                        ScenaLocalized.subtitlePrimarySection,
                        selection: Binding(
                            get: { session.subtitleSelection },
                            set: { session.selectSubtitle($0) }
                        )
                    ) {
                        Text(ScenaLocalized.subtitleOff).tag(SubtitleSelection.off)
                        ForEach(session.embeddedSubtitles) { track in
                            Text("\(track.displayName) · \(ScenaLocalized.subtitleEmbeddedLabel)")
                                .tag(SubtitleSelection.embedded(track.id))
                        }
                        ForEach(session.externalSubtitles) { track in
                            Text("\(track.displayName) · \(ScenaLocalized.subtitleExternalLabel)")
                                .tag(SubtitleSelection.external(track.id))
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(
                        ScenaLocalized.subtitleSecondarySection,
                        selection: Binding(
                            get: { session.secondarySubtitleSelection },
                            set: { session.selectSecondarySubtitle($0) }
                        )
                    ) {
                        Text(ScenaLocalized.subtitleOff).tag(SubtitleSelection.off)
                        ForEach(session.embeddedSubtitles) { track in
                            Text("\(track.displayName) · \(ScenaLocalized.subtitleEmbeddedLabel)")
                                .tag(SubtitleSelection.embedded(track.id))
                        }
                        ForEach(session.externalSubtitles) { track in
                            Text("\(track.displayName) · \(ScenaLocalized.subtitleExternalLabel)")
                                .tag(SubtitleSelection.external(track.id))
                        }
                    }
                    .pickerStyle(.menu)

                    if let warning = session.secondarySubtitleWarning {
                        Label(warning, systemImage: "info.circle")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(ScenaTokens.Palette.anticipationAmber)
                    }

                    Button {
                        app.promptLoadSubtitle()
                    } label: {
                        Label(ScenaLocalized.subtitleLoadFile, systemImage: "captions.bubble")
                    }

                    VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                        Text(ScenaLocalized.inspectorSubtitleOffset)
                            .font(.system(size: ScenaTokens.FontSize.footnote))
                            .foregroundStyle(.secondary)

                        HStack(spacing: ScenaTokens.Space.xs) {
                            Button(ScenaLocalized.subtitleDelayMinus) {
                                app.adjustSubtitleOffsetWithOSD(by: -0.5)
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!session.subtitleSelection.isActive)

                            Text(session.formattedSubtitleOffset)
                                .font(.system(size: ScenaTokens.FontSize.footnote).monospacedDigit())
                                .frame(minWidth: ScenaTokens.Space.timeLabelWidth, alignment: .center)
                                .fixedSize()

                            Button(ScenaLocalized.subtitleDelayPlus) {
                                app.adjustSubtitleOffsetWithOSD(by: 0.5)
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!session.subtitleSelection.isActive)

                            Spacer(minLength: ScenaTokens.Space.xs)

                            Button(ScenaLocalized.inspectorReset) {
                                app.resetSubtitleOffsetWithOSD()
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .fixedSize()
                            .disabled(abs(session.subtitleOffset) < 0.005)
                        }
                    }

                    if session.secondarySubtitleSelection.isActive {
                        VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                            Text(ScenaLocalized.subtitleSecondaryOffsetLabel)
                                .font(.system(size: ScenaTokens.FontSize.footnote))
                                .foregroundStyle(.secondary)

                            HStack(spacing: ScenaTokens.Space.xs) {
                                Button(ScenaLocalized.subtitleDelayMinus) {
                                    app.adjustSecondarySubtitleOffsetWithOSD(by: -0.5)
                                }
                                .controlSize(.small)
                                .fixedSize()

                                Text(session.formattedSecondarySubtitleOffset)
                                    .font(.system(size: ScenaTokens.FontSize.footnote).monospacedDigit())
                                    .frame(minWidth: ScenaTokens.Space.timeLabelWidth, alignment: .center)
                                    .fixedSize()

                                Button(ScenaLocalized.subtitleDelayPlus) {
                                    app.adjustSecondarySubtitleOffsetWithOSD(by: 0.5)
                                }
                                .controlSize(.small)
                                .fixedSize()

                                Spacer(minLength: ScenaTokens.Space.xs)

                                Button(ScenaLocalized.inspectorReset) {
                                    app.resetSecondarySubtitleOffsetWithOSD()
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .fixedSize()
                                .disabled(abs(session.secondarySubtitleOffset) < 0.005)
                            }
                        }
                    }
                }

                InspectorVideoTransformSection(app: app)

                if !session.chapters.isEmpty {
                    InspectorChaptersSection(session: session)
                }

                InspectorUpNextSection(app: app)

                Section(ScenaLocalized.inspectorTracks) {
                    if session.tracks.isEmpty && session.externalSubtitles.isEmpty {
                        Text(ScenaLocalized.inspectorNoTracks)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(session.tracks) { track in
                            VStack(alignment: .leading, spacing: ScenaTokens.Space.badgePadV) {
                                HStack {
                                    Text(track.title)
                                        .font(.system(size: ScenaTokens.FontSize.footnote, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if let codec = TrackLanguageFormatter.codecLabel(for: track.codec) ?? track.codec {
                                        Text(codec)
                                            .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold).monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(track.kind.rawValue.capitalized)
                                    .font(.system(size: ScenaTokens.FontSize.caption))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, ScenaTokens.Space.badgePadV)
                        }

                        ForEach(session.externalSubtitles) { sub in
                            let isActiveSub = (session.subtitleSelection == .external(sub.id))
                            VStack(alignment: .leading, spacing: ScenaTokens.Space.badgePadV) {
                                HStack {
                                    Text(sub.displayName)
                                        .font(.system(size: ScenaTokens.FontSize.footnote, weight: isActiveSub ? .semibold : .medium))
                                        .foregroundStyle(isActiveSub ? Color.accentColor : Color.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(sub.format.rawValue.uppercased())
                                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold).monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Text(isActiveSub ? ScenaLocalized.inspectorSubtitleExternalActive : ScenaLocalized.inspectorSubtitleExternal)
                                    .font(.system(size: ScenaTokens.FontSize.caption))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, ScenaTokens.Space.badgePadV)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        } else {
            ContentUnavailableView {
                Label(ScenaLocalized.inspectorNoMediaOpen, systemImage: "info.circle")
            } description: {
                Text(ScenaLocalized.inspectorNoMediaOpenHint)
            }
        }
    }

    private func inspectorRow(_ label: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        } label: {
            Text(label)
                .foregroundStyle(.secondary)
        }
    }
}
