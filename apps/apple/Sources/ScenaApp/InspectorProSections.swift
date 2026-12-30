import ScenaDesignSystem
import ScenaEngine
import SwiftUI

struct InspectorUpNextSection: View {
    @Bindable var app: AppModel

    var body: some View {
        let queue = app.session.queue
        Section {
            Toggle(
                ScenaLocalized.queueAutoNext,
                isOn: Binding(
                    get: { queue.autoNextEnabled },
                    set: { app.setAutoNextEnabled($0) }
                )
            )
            .controlSize(.small)

            HStack(spacing: ScenaTokens.Space.xs) {
                Toggle(isOn: Binding(
                    get: { queue.shuffleEnabled },
                    set: { queue.setShuffleEnabled($0) }
                )) {
                    Label(ScenaLocalized.queueShuffle, systemImage: "shuffle")
                        .font(.system(size: ScenaTokens.FontSize.caption))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .accessibilityLabel(ScenaLocalized.queueShuffle)

                Button {
                    _ = app.session.cycleRepeatMode()
                } label: {
                    Label(
                        repeatTitle(app.session.repeatMode),
                        systemImage: app.session.repeatMode == .one ? "repeat.1" : "repeat"
                    )
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(app.session.repeatMode == .off ? Color.secondary : Color.accentColor)
                }
                .controlSize(.small)
                .accessibilityLabel(repeatTitle(app.session.repeatMode))

                Spacer(minLength: ScenaTokens.Space.xs)

                Menu {
                    ForEach(SleepTimerPreset.menuPresets) { preset in
                        Button {
                            app.setSleepTimerPreset(preset)
                        } label: {
                            if app.sleepTimer.activePreset == preset {
                                Label(app.sleepTimerOSDLabel(for: preset), systemImage: "checkmark")
                            } else {
                                Text(app.sleepTimerOSDLabel(for: preset))
                            }
                        }
                    }
                } label: {
                    Image(systemName: app.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz")
                        .foregroundStyle(app.sleepTimer.isActive ? Color.accentColor : Color.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(ScenaLocalized.sleepTimerTitle)
                .accessibilityLabel(ScenaLocalized.sleepTimerTitle)
            }

            if queue.isCurrentSessionPrivate {
                Label(ScenaLocalized.queuePrivateBadge, systemImage: "eye.slash")
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(.secondary)
            }

            if queue.items.count <= 1 {
                Text(ScenaLocalized.queueEmpty)
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(queue.items) { item in
                    let isCurrent = item.id == queue.currentItem?.id
                    HStack(spacing: ScenaTokens.Space.xs) {
                        Button {
                            app.playQueueItem(item)
                        } label: {
                            HStack(spacing: ScenaTokens.Space.xs) {
                                Image(systemName: isCurrent ? "play.fill" : "film")
                                    .font(.system(size: ScenaTokens.FontSize.caption))
                                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                    .frame(width: ScenaTokens.Space.base)
                                    .accessibilityHidden(true)
                                Text(item.title)
                                    .font(.system(size: ScenaTokens.FontSize.footnote, weight: isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: ScenaTokens.Space.xs)
                                if let dur = item.duration, dur > 0 {
                                    Text(TimeFormatter.clockString(dur))
                                        .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.borderless)

                        Button {
                            app.removeQueueItem(id: item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(ScenaLocalized.queueRemove)
                        .accessibilityLabel("\(ScenaLocalized.queueRemove): \(item.title)")
                    }
                }
                .onMove { source, destination in
                    queue.move(fromOffsets: source, toOffset: destination)
                }
            }
        } header: {
            Text(ScenaLocalized.queueSectionTitle)
        }
    }

    private func repeatTitle(_ mode: PlaybackRepeatMode) -> String {
        switch mode {
        case .off: return ScenaLocalized.queueRepeatOff
        case .all: return ScenaLocalized.queueRepeatAll
        case .one: return ScenaLocalized.queueRepeatOne
        }
    }
}

struct InspectorChaptersSection: View {
    @Bindable var session: PlaybackSession

    var body: some View {
        let activeID = session.activeChapter?.id
        Section(ScenaLocalized.chaptersSectionTitle) {
            ForEach(session.chapters) { chapter in
                let isCurrent = chapter.id == activeID
                Button {
                    session.seekToChapter(chapter)
                } label: {
                    HStack(spacing: ScenaTokens.Space.xs) {
                        Image(systemName: isCurrent ? "bookmark.fill" : "bookmark")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                            .frame(width: ScenaTokens.Space.base)
                        Text(chapter.title)
                            .font(.system(size: ScenaTokens.FontSize.footnote, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: ScenaTokens.Space.xs)
                        Text(TimeFormatter.clockString(chapter.startTime))
                            .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

struct InspectorVideoTransformSection: View {
    @Bindable var app: AppModel

    var body: some View {
        let session = app.session
        Section(ScenaLocalized.transformSectionTitle) {
            Picker(
                ScenaLocalized.transformAspect,
                selection: Binding(
                    get: { session.videoTransform.aspect },
                    set: { session.videoTransform.aspect = $0 }
                )
            ) {
                ForEach(AspectMode.allCases) { mode in
                    Text(mode.localizedDisplayName).tag(mode)
                }
            }
            .pickerStyle(.menu)

            LabeledContent(ScenaLocalized.transformZoom) {
                HStack(spacing: ScenaTokens.Space.xs) {
                    Slider(
                        value: Binding(
                            get: { session.videoTransform.zoom },
                            set: { session.videoTransform.zoom = $0 }
                        ),
                        in: VideoTransform.minZoom...VideoTransform.maxZoom
                    )
                    .controlSize(.mini)
                    .accessibilityLabel(ScenaLocalized.transformZoom)
                    .accessibilityValue(String(format: "%.2f×", session.videoTransform.zoom))
                    Text(String(format: "%.2f×", session.videoTransform.zoom))
                        .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                        .frame(width: ScenaTokens.Space.timeLabelWidth, alignment: .trailing)
                }
            }

            HStack(spacing: ScenaTokens.Space.xs) {
                Button {
                    session.rotateVideoClockwise()
                } label: {
                    Label(ScenaLocalized.transformRotate, systemImage: "rotate.right")
                        .labelStyle(.iconOnly)
                }
                .controlSize(.small)
                .help(ScenaLocalized.transformRotate)
                .accessibilityLabel(ScenaLocalized.transformRotate)

                Toggle(isOn: Binding(
                    get: { session.videoTransform.flipH },
                    set: { session.videoTransform.flipH = $0 }
                )) {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(ScenaLocalized.transformFlipH)
                .accessibilityLabel(ScenaLocalized.transformFlipH)

                Toggle(isOn: Binding(
                    get: { session.videoTransform.flipV },
                    set: { session.videoTransform.flipV = $0 }
                )) {
                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(ScenaLocalized.transformFlipV)
                .accessibilityLabel(ScenaLocalized.transformFlipV)

                Spacer()

                Button(ScenaLocalized.transformReset) {
                    session.resetVideoTransform()
                }
                .buttonStyle(.borderless)
                .font(.system(size: ScenaTokens.FontSize.caption))
                .disabled(session.videoTransform.isIdentity)
            }

            VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                Text(ScenaLocalized.abLoopSectionTitle)
                    .font(.system(size: ScenaTokens.FontSize.footnote))
                    .foregroundStyle(.secondary)
                HStack(spacing: ScenaTokens.Space.xs) {
                    Button(ScenaLocalized.abLoopSetA) {
                        app.setLoopPointAWithOSD()
                    }
                    .controlSize(.small)

                    Button(ScenaLocalized.abLoopSetB) {
                        app.setLoopPointBWithOSD()
                    }
                    .controlSize(.small)
                    .disabled(session.abLoop.pointA == nil)

                    Button(ScenaLocalized.abLoopClear) {
                        app.clearABLoopWithOSD()
                    }
                    .controlSize(.small)
                    .disabled(session.abLoop.pointA == nil && session.abLoop.pointB == nil)
                }
                if let a = session.abLoop.pointA {
                    let bLabel = session.abLoop.pointB.map { TimeFormatter.clockString($0) } ?? "…"
                    Text("A \(TimeFormatter.clockString(a)) → B \(bLabel)")
                        .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                        .foregroundStyle(session.abLoop.isActive ? Color.accentColor : Color.secondary)
                }
            }

            HStack(spacing: ScenaTokens.Space.xs) {
                Button {
                    app.captureFrameScreenshot(copyToClipboard: false)
                } label: {
                    Label(ScenaLocalized.screenshotSave, systemImage: "camera")
                }
                .controlSize(.small)
                .disabled(session.currentURL?.isFileURL != true)
            }
        }
    }
}

extension AspectMode {
    var localizedDisplayName: String {
        switch self {
        case .fit: return ScenaLocalized.aspectFit
        case .fill: return ScenaLocalized.aspectFill
        case .r16x9, .r4x3, .r21x9, .r235x1: return displayName
        }
    }
}
