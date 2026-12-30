import AVFoundation
import AppKit
import SwiftUI
import TubeWallCore
import ScenaDesignSystem
import ScenaPluginSDK

/// Lightweight NSViewRepresentable hosting a single tile's `AVQueuePlayer` layer with native continuous corners.
struct WallPlayerLayerView: NSViewRepresentable {
    let player: AVQueuePlayer
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> WallLayerContainerView {
        let view = WallLayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.applyCornerRadius(cornerRadius)
        return view
    }

    func updateNSView(_ nsView: WallLayerContainerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.applyCornerRadius(cornerRadius)
    }
}

final class WallLayerContainerView: NSView {
    let playerLayer = AVPlayerLayer()
    private var appliedCornerRadius: CGFloat = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = playerLayer
        layer?.backgroundColor = NSColor.black.cgColor
    }

    func applyCornerRadius(_ radius: CGFloat) {
        let clamped = max(0, radius)
        guard abs(appliedCornerRadius - clamped) > 0.01 else { return }
        appliedCornerRadius = clamped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.cornerRadius = clamped
        playerLayer.cornerCurve = .continuous
        playerLayer.masksToBounds = clamped > 0
        CATransaction.commit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct WallTileView: View {
    @Bindable var tile: WallTileController
    let isHero: Bool
    var tileCount: Int = 2
    let anticipation: AnticipationCue?
    let isFavorite: Bool
    let isSuperFavorite: Bool
    let collections: [String]
    let knownCollections: [String]
    let bookmarks: [MomentBookmark]
    let cornerRadius: CGFloat
    let tileWidth: CGFloat
    let onPromoteHero: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleSuperFavorite: () -> Void
    let onToggleCollection: (String) -> Void
    let onBookmarkMoment: () -> Void
    let onTrimClip: () -> Void
    let onMoveToTrash: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseActive = false
    @State private var heroBadgeVisible = true
    @State private var heroBadgeFadeTask: Task<Void, Never>?

    private var isUpcoming: Bool {
        anticipation?.upcomingHeroID == tile.id
    }

    private var showFullBar: Bool {
        tileWidth >= ScenaTokens.Wall.fullChromeMinTileWidth || isHero
    }

    private var showInteractiveChrome: Bool {
        tile.isHovered
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            WallPlayerLayerView(player: tile.player, cornerRadius: cornerRadius)
                .contentShape(shape)
                .onTapGesture {
                    if tile.loadError != nil { return }
                    if !isHero {
                        onPromoteHero()
                    } else {
                        tile.togglePlayPause()
                    }
                }

            if let errorMessage = tile.loadError {
                VStack(spacing: ScenaTokens.Space.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: ScenaTokens.FontSize.title))
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(ScenaLocalized.wallTileLoadFailed)
                        .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(errorMessage)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.white.opacity(ScenaTokens.Opacity.wallMutedDim))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Button(ScenaLocalized.wallTileRetry) {
                        tile.retry()
                    }
                    .adaptiveGlassButton(prominent: true)
                    .controlSize(.small)
                }
                .padding(ScenaTokens.Space.base)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(ScenaTokens.Opacity.wallScrim), in: shape)
            }

            VStack(spacing: ScenaTokens.Space.none) {
                topOverlayBar
                Spacer(minLength: ScenaTokens.Space.none)
                if showInteractiveChrome {
                    bottomPlaybackBar
                        .transition(.opacity)
                }
            }
            .padding(ScenaTokens.Space.sm)
        }
        .animation(reduceMotion ? nil : ScenaTokens.Motion.subtleSnap, value: showInteractiveChrome)
        .overlay(tileBorder(shape: shape))
        .onHover { hovering in
            tile.isHovered = hovering
        }
        .contextMenu {
            Button(isHero ? (tile.isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay) : ScenaLocalized.wallTileMakeHero) {
                if isHero {
                    tile.togglePlayPause()
                } else {
                    onPromoteHero()
                }
            }
            Button(isFavorite ? ScenaLocalized.wallTileRemoveFavorite : ScenaLocalized.tubeWallFavorite) {
                onToggleFavorite()
            }
            Button(isSuperFavorite ? ScenaLocalized.wallTileRemoveSuperFavorite : ScenaLocalized.tubeWallSuperFavorite) {
                onToggleSuperFavorite()
            }
            Button(ScenaLocalized.tubeWallBookmarkMoment) {
                onBookmarkMoment()
            }
            Button(ScenaLocalized.tubeWallTrimClip) {
                onTrimClip()
            }
            if !knownCollections.isEmpty {
                Menu(ScenaLocalized.wallCollections) {
                    ForEach(knownCollections, id: \.self) { name in
                        Button {
                            onToggleCollection(name)
                        } label: {
                            if collections.contains(name) {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                }
            }
            Section {
                Button(ScenaLocalized.tubeWallMoveToTrash, role: .destructive) {
                    onMoveToTrash()
                }
            }
        }
        .onChange(of: isUpcoming) { _, upcoming in
            if upcoming && !reduceMotion {
                withAnimation(ScenaTokens.Motion.wallAnticipationPulse) {
                    pulseActive = true
                }
            } else {
                pulseActive = false
            }
        }
        .onAppear {
            if isUpcoming && !reduceMotion {
                withAnimation(ScenaTokens.Motion.wallAnticipationPulse) {
                    pulseActive = true
                }
            }
            scheduleHeroBadgeFadeIfNeeded()
        }
        .onChange(of: isHero) { _, _ in
            scheduleHeroBadgeFadeIfNeeded()
        }
        .onChange(of: tile.isHovered) { _, hovering in
            if hovering {
                heroBadgeFadeTask?.cancel()
                heroBadgeVisible = true
            } else {
                scheduleHeroBadgeFadeIfNeeded()
            }
        }
        .onChange(of: tileCount) { _, _ in
            scheduleHeroBadgeFadeIfNeeded()
        }
        .onDisappear {
            heroBadgeFadeTask?.cancel()
            heroBadgeFadeTask = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tile.displayTitle)
    }

    private func scheduleHeroBadgeFadeIfNeeded() {
        heroBadgeFadeTask?.cancel()
        heroBadgeFadeTask = nil
        heroBadgeVisible = true
        guard isHero, tileCount == 2, !tile.isHovered, !isUpcoming else {
            return
        }
        heroBadgeFadeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, isHero, tileCount == 2, !tile.isHovered else { return }
            withAnimation(reduceMotion ? nil : ScenaTokens.Motion.lightsDownEase) {
                heroBadgeVisible = false
            }
        }
    }

    @ViewBuilder
    private func tileBorder(shape: RoundedRectangle) -> some View {
        if isUpcoming {
            shape.strokeBorder(
                ScenaTokens.Palette.anticipationAmber.opacity(
                    pulseActive ? ScenaTokens.Opacity.wallRimGlowHigh : ScenaTokens.Opacity.wallRimGlowLow
                ),
                lineWidth: ScenaTokens.Space.wallAnticipationWidth
            )
        } else if isHero {
            shape.strokeBorder(
                Color.accentColor.opacity(ScenaTokens.Opacity.wallMutedDim),
                lineWidth: ScenaTokens.Space.wallActiveRimWidth
            )
        } else {
            shape.strokeBorder(
                ScenaTokens.Palette.separator.opacity(ScenaTokens.Opacity.wallRimIdle),
                lineWidth: ScenaTokens.Space.strokeHairline
            )
        }
    }

    private var showsOnStageBadge: Bool {
        guard isHero else { return false }
        if tileCount >= 3 || showInteractiveChrome || isUpcoming {
            return true
        }
        return heroBadgeVisible
    }

    private var topOverlayBar: some View {
        HStack(alignment: .top, spacing: ScenaTokens.Space.xs) {
            if isUpcoming || showsOnStageBadge || showInteractiveChrome {
                topLeftBadgePill
            }
            Spacer(minLength: ScenaTokens.Space.xs)
            if showInteractiveChrome {
                HStack(spacing: ScenaTokens.Space.sm) {
                    topRightCurationPill
                    Button(action: onMoveToTrash) {
                        Image(systemName: "trash")
                            .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(ScenaLocalized.tubeWallMoveToTrash)
                    .accessibilityLabel(ScenaLocalized.tubeWallMoveToTrash)
                    .padding(ScenaTokens.Space.badgePadV)
                    .background(Color.black.opacity(ScenaTokens.Opacity.wallScrim), in: Circle())
                }
                .transition(.opacity)
            }
        }
    }

    private var topLeftBadgePill: some View {
        HStack(spacing: ScenaTokens.Space.xs) {
            if isUpcoming, let cue = anticipation {
                Label("\(ScenaLocalized.tubeWallUpNext) · \(cue.displaySeconds)s", systemImage: "sparkles")
                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, ScenaTokens.Space.wallBadgePadH)
                    .padding(.vertical, ScenaTokens.Space.wallBadgePadV)
                    .background(ScenaTokens.Palette.anticipationAmber, in: Capsule())
            } else if showsOnStageBadge {
                Text(ScenaLocalized.tubeWallOnStage)
                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, ScenaTokens.Space.wallBadgePadH)
                    .padding(.vertical, ScenaTokens.Space.wallBadgePadV)
                    .background(Color.accentColor, in: Capsule())
            }

            if showInteractiveChrome {
                HStack(spacing: ScenaTokens.Space.xs) {
                    if tile.isMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium))
                            .foregroundStyle(.white.opacity(ScenaTokens.Opacity.wallRimActive))
                    }
                    if !tile.isPlaying {
                        Image(systemName: "pause.fill")
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    if abs(tile.rate - 1.0) > 0.01 {
                        Text(String(format: "%.2g×", tile.rate))
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium))
                            .foregroundStyle(ScenaTokens.Palette.favoriteRose)
                    }
                    if isSuperFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium))
                            .foregroundStyle(ScenaTokens.Palette.superFavoriteViolet)
                    }
                    Text(tile.displayTitle)
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, ScenaTokens.Space.wallBadgePadH)
                .padding(.vertical, ScenaTokens.Space.wallBadgePadV)
                .background(Color.black.opacity(ScenaTokens.Opacity.wallScrim), in: Capsule())
            }
        }
    }

    private var topRightCurationPill: some View {
        HStack(spacing: ScenaTokens.Space.badgePadV) {
            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                    .foregroundStyle(isFavorite ? ScenaTokens.Palette.favoriteRose : .white)
                    .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(ScenaLocalized.tubeWallFavorite)
            .accessibilityLabel(ScenaLocalized.tubeWallFavorite)
            .contextMenu {
                Section {
                    Button(isSuperFavorite ? ScenaLocalized.wallTileRemoveSuperFavorite : ScenaLocalized.tubeWallSuperFavorite) {
                        onToggleSuperFavorite()
                    }
                }
                Section {
                    ForEach(knownCollections, id: \.self) { name in
                        Button {
                            onToggleCollection(name)
                        } label: {
                            if collections.contains(name) {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                }
            }

            Button(action: onBookmarkMoment) {
                Image(systemName: bookmarks.isEmpty ? "bookmark" : "bookmark.fill")
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                    .foregroundStyle(bookmarks.isEmpty ? .white : ScenaTokens.Palette.bookmarkGold)
                    .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(ScenaLocalized.tubeWallBookmarkMoment)
            .accessibilityLabel(ScenaLocalized.tubeWallBookmarkMoment)

            if showFullBar {
                Button(action: onTrimClip) {
                    Image(systemName: "scissors")
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(ScenaLocalized.tubeWallTrimClip)
                .accessibilityLabel(ScenaLocalized.tubeWallTrimClip)
            }
        }
        .padding(.horizontal, ScenaTokens.Space.xs)
        .padding(.vertical, ScenaTokens.Space.badgePadV)
        .background(Color.black.opacity(ScenaTokens.Opacity.wallScrim), in: Capsule())
    }

    private var bottomPlaybackBar: some View {
        VStack(spacing: ScenaTokens.Space.badgePadV) {
            if let overlay = tile.activityOverlay, overlay.points.count >= 2, showFullBar {
                WallMiniCurveView(overlay: overlay) { fraction in
                    if tile.duration > 0 {
                        tile.seek(to: fraction * tile.duration)
                    }
                }
            }

            WallScrubberRow(
                tile: tile,
                showFullBar: showFullBar,
                bookmarks: bookmarks
            )
        }
        .padding(.horizontal, ScenaTokens.Space.sm)
        .padding(.vertical, ScenaTokens.Space.xs)
        .background(
            Color.black.opacity(ScenaTokens.Opacity.wallScrim),
            in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.wallBadge, style: .continuous)
        )
    }
}

/// Isolated leaf view owning `tile.currentTime` observation so `WallTileView` never invalidates at 1–2 Hz.
private struct WallScrubberRow: View {
    @Bindable var tile: WallTileController
    let showFullBar: Bool
    let bookmarks: [MomentBookmark]

    var body: some View {
        VStack(spacing: ScenaTokens.Space.badgePadV) {
            WallBookmarkScrubber(
                currentTime: tile.currentTime,
                duration: max(tile.duration, 1),
                bookmarks: bookmarks
            ) { target in
                tile.seek(to: target)
            }

            HStack(spacing: ScenaTokens.Space.xs) {
                Button {
                    tile.togglePlayPause()
                } label: {
                    Image(systemName: tile.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.white)
                        .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(tile.isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay)
                .accessibilityLabel(tile.isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay)

                if showFullBar {
                    Button {
                        tile.skip(by: -10)
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.white)
                            .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(ScenaLocalized.actionSkipBack)
                    .accessibilityLabel(ScenaLocalized.actionSkipBack)

                    Button {
                        tile.skip(by: 10)
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.white)
                            .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(ScenaLocalized.actionSkipForward)
                    .accessibilityLabel(ScenaLocalized.actionSkipForward)
                }

                Text(WallStageController.formatClock(tile.currentTime))
                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: ScenaTokens.Space.wallTimeBadgeWidth, alignment: .leading)

                Spacer(minLength: ScenaTokens.Space.none)

                if showFullBar {
                    Menu {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                            Button(String(format: "%.2g×", speed)) {
                                tile.setRate(speed)
                            }
                        }
                    } label: {
                        Text(String(format: "%.2g×", tile.rate))
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Button {
                    tile.toggleMute()
                } label: {
                    Image(systemName: tile.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.white)
                        .frame(width: ScenaTokens.Space.wallTileControlSize, height: ScenaTokens.Space.wallTileControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(tile.isMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute)
                .accessibilityLabel(tile.isMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute)
            }
            .frame(height: ScenaTokens.Space.wallTileBarHeight)
        }
    }
}

private struct WallMiniCurveView: View {
    let overlay: ExternalTimelineOverlay
    let onSeekFraction: (Double) -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        Canvas { context, size in
            let pts = overlay.points
            guard pts.count >= 2, size.width > 0, size.height > 0 else { return }
            let denom = CGFloat(pts.count - 1)
            let baseline = size.height
            var path = Path()
            path.move(to: CGPoint(x: 0, y: baseline))
            for (idx, v) in pts.enumerated() {
                let x = (CGFloat(idx) / denom) * size.width
                let y = baseline - CGFloat(max(0, min(1, v))) * size.height
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: size.width, y: baseline))
            path.closeSubpath()
            context.fill(path, with: .color(ScenaTokens.Palette.curveAccent.opacity(ScenaTokens.Opacity.curveFill)))

            var stroke = Path()
            for (idx, v) in pts.enumerated() {
                let x = (CGFloat(idx) / denom) * size.width
                let y = baseline - CGFloat(max(0, min(1, v))) * size.height
                if idx == 0 {
                    stroke.move(to: CGPoint(x: x, y: y))
                } else {
                    stroke.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.stroke(
                stroke,
                with: .color(ScenaTokens.Palette.curveAccent.opacity(ScenaTokens.Opacity.curveStroke)),
                lineWidth: ScenaTokens.Space.strokeThin
            )
        }
        .frame(height: ScenaTokens.Space.wallTileCurveHeight)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                guard width > 0 else { return }
                onSeekFraction(max(0, min(1, Double(value.location.x / width))))
            }
        )
    }
}

private struct WallBookmarkScrubber: View {
    let currentTime: Double
    let duration: Double
    let bookmarks: [MomentBookmark]
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            let w = max(1, proxy.size.width)
            let progress = max(0, min(1, currentTime / max(1, duration)))
            let thumbOffset = progress * w

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(ScenaTokens.Opacity.wallChipFill))
                    .frame(height: ScenaTokens.Space.wallProgressTrackHeight)

                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(ScenaTokens.Space.wallProgressTrackHeight, thumbOffset), height: ScenaTokens.Space.wallProgressTrackHeight)

                ForEach(bookmarks) { marker in
                    let frac = max(0, min(1, marker.time / max(1, duration)))
                    Rectangle()
                        .fill(ScenaTokens.Palette.bookmarkGold)
                        .overlay(
                            Rectangle().stroke(Color.black, lineWidth: ScenaTokens.Space.wallBookmarkStroke)
                        )
                        .frame(width: ScenaTokens.Space.wallBookmarkSize, height: ScenaTokens.Space.wallBookmarkSize)
                        .rotationEffect(.degrees(ScenaTokens.Wall.diamondRotationDegrees))
                        .position(x: frac * w, y: proxy.size.height * 0.5)
                        .help("Bookmark \(marker.label)")
                }

                Circle()
                    .fill(Color.white)
                    .frame(width: ScenaTokens.Space.wallThumbWidth, height: ScenaTokens.Space.wallThumbWidth)
                    .position(x: thumbOffset, y: proxy.size.height * 0.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    let frac = max(0, min(1, Double(value.location.x / w)))
                    onSeek(frac * duration)
                }
            )
        }
        .frame(height: ScenaTokens.Space.wallTileScrubberHeight)
    }
}
