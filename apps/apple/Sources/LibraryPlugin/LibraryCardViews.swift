import ScenaDesignSystem
import SwiftUI

struct LibraryPosterCard: View {
    let store: LibraryStore
    let item: LibraryVideoItem
    let onOpenDetail: () -> Void
    let onFixMatch: () -> Void
    let onRequestRemoveFolder: ((URL) -> Void)?

    @State private var thumbnail: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onOpenDetail) {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.sm) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(
                        ScenaTokens.Space.libraryHeroPosterWidth / ScenaTokens.Space.libraryHeroPosterHeight,
                        contentMode: .fit
                    )
                    .overlay {
                        posterArtwork
                    }
                    .overlay(alignment: .topTrailing) {
                        if let badge = item.preferredRating {
                            Text(badge.displayLabel)
                                .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                .padding(.vertical, ScenaTokens.Space.badgePadV)
                                .background(
                                    Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop),
                                    in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                                )
                                .padding(ScenaTokens.Space.sm)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: ScenaTokens.Space.none) {
                            HStack {
                                if let tag = item.sourceTags.first {
                                    Text(tag)
                                        .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                        .padding(.vertical, ScenaTokens.Space.badgePadV)
                                        .background(
                                            Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop),
                                            in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                                        )
                                }
                                Spacer()
                                Text(item.formattedDuration)
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                    .padding(.vertical, ScenaTokens.Space.badgePadV)
                                    .background(
                                        Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop),
                                        in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                                    )
                            }
                            .padding(ScenaTokens.Space.sm)
                            .padding(.bottom, item.isInProgress ? ScenaTokens.Space.xs : ScenaTokens.Space.none)

                            if item.isInProgress {
                                GeometryReader { proxy in
                                    let barWidth = max(ScenaTokens.Space.xs, proxy.size.width * item.progress)
                                    ZStack(alignment: .leading) {
                                        Rectangle().fill(Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop))
                                        Rectangle()
                                            .fill(Color.accentColor)
                                            .frame(width: barWidth)
                                    }
                                }
                                .frame(height: ScenaTokens.Space.xs)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.md))

                VStack(alignment: .leading, spacing: ScenaTokens.Space.badgePadV) {
                    Text(item.displayTitle)
                        .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: ScenaTokens.Space.xs) {
                        if let year = item.year {
                            Text(String(year))
                                .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text(item.fileExtension)
                                .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        if let remaining = item.remainingLabel {
                            Text("· \(remaining)")
                                .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                        } else if item.isCompleted {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: ScenaTokens.FontSize.caption))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(ScenaLocalized.libraryWatched)
                        }
                        if item.hasManualOverride {
                            Image(systemName: "pin.fill")
                                .font(.system(size: ScenaTokens.FontSize.wallMicro))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(ScenaLocalized.libraryFixMatchPinnedBadge)
                        }
                    }
                }
            }
            .padding(ScenaTokens.Space.sm)
            .background(
                ScenaTokens.Palette.cardSurface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.md)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ScenaTokens.Radius.md)
                    .strokeBorder(
                        ScenaTokens.Palette.separator.opacity(ScenaTokens.Opacity.cardStroke),
                        lineWidth: ScenaTokens.Space.strokeThin
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.openItem(item) } label: {
                Label(item.isInProgress ? ScenaLocalized.libraryResume : ScenaLocalized.libraryPlay, systemImage: "play.fill")
            }
            Button(action: onOpenDetail) {
                Label(ScenaLocalized.libraryDetails, systemImage: "info.circle")
            }
            if item.isInProgress || item.isCompleted {
                Button { store.openFromStart(item) } label: {
                    Label(ScenaLocalized.libraryPlayFromStart, systemImage: "arrow.counterclockwise")
                }
            }
            Section {
                Button(action: onFixMatch) {
                    Label(ScenaLocalized.libraryFixMatch, systemImage: "wand.and.stars")
                }
            }
            Section {
                Button { store.revealInFinder(item) } label: {
                    Label(ScenaLocalized.historyRevealInFinder, systemImage: "folder")
                }
                if item.mediaKind == .video {
                    Button { store.openInVideoWall(item) } label: {
                        Label(ScenaLocalized.libraryOpenInVideoWall, systemImage: "square.grid.3x3")
                    }
                }
                Button { store.setWatched(!item.isCompleted, for: item) } label: {
                    Label(
                        item.isCompleted ? ScenaLocalized.libraryMarkUnwatched : ScenaLocalized.libraryMarkWatched,
                        systemImage: item.isCompleted ? "circle" : "checkmark.circle"
                    )
                }
            }
            Section {
                Button { store.hideFolder(for: item) } label: {
                    Label(ScenaLocalized.libraryHideFolder, systemImage: "eye.slash")
                }
                Button(role: .destructive) { onRequestRemoveFolder?(item.folderURL) } label: {
                    Label(ScenaLocalized.libraryRemoveFolderButton(item.folderURL.lastPathComponent), systemImage: "trash")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayTitle), \(item.formattedDuration)")
        .task(id: "\(item.id)|\(item.tmdbPosterPath ?? "")|\(item.posterURL?.path ?? "")") {
            if let hit = store.cachedThumbnail(for: item.id, role: .poster) {
                thumbnail = hit
                return
            }
            thumbnail = nil
            let loaded = await store.loadThumbnailIfNeeded(for: item, role: .poster)
            if !Task.isCancelled { thumbnail = loaded }
        }
    }

    @ViewBuilder
    private var posterArtwork: some View {
        if let thumbnail {
            let isLandscapeFrame = item.posterURL == nil && item.tmdbPosterPath == nil && thumbnail.size.width > thumbnail.size.height
            if isLandscapeFrame {
                Color.clear
                    .overlay {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: ScenaTokens.Radius.lg)
                    }
                    .clipped()
                    .overlay {
                        Color.black.opacity(ScenaTokens.Opacity.wallScrim)
                    }
                    .overlay {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs))
                            .padding(ScenaTokens.Space.xs)
                    }
            } else {
                Color.clear
                    .overlay {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            }
        } else {
            ZStack {
                ScenaTokens.Palette.cinemaStage
                Image(systemName: "film")
                    .font(.system(size: ScenaTokens.Space.controlMd))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct LibraryShowCard: View {
    let store: LibraryStore
    let show: LibraryTVShowGroup
    let onOpen: () -> Void
    let onFixMatch: () -> Void

    @State private var thumbnail: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.sm) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(
                        ScenaTokens.Space.libraryHeroPosterWidth / ScenaTokens.Space.libraryHeroPosterHeight,
                        contentMode: .fit
                    )
                    .overlay {
                        showArtwork
                    }
                    .overlay(alignment: .topTrailing) {
                        VStack(alignment: .trailing, spacing: ScenaTokens.Space.xs) {
                            if show.unwatchedEpisodes > 0 {
                                Text(ScenaLocalized.libraryUnwatchedCount(show.unwatchedEpisodes))
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                    .padding(.vertical, ScenaTokens.Space.badgePadV)
                                    .background(Color.accentColor, in: Capsule())
                            } else if show.isAllWatched {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: ScenaTokens.FontSize.body))
                                    .foregroundStyle(.white)
                                    .padding(ScenaTokens.Space.xs)
                                    .background(Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop), in: Circle())
                            }
                            if let badge = show.preferredRating {
                                Text(badge.displayLabel)
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                    .padding(.vertical, ScenaTokens.Space.badgePadV)
                                    .background(
                                        Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop),
                                        in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                                    )
                            }
                        }
                        .padding(ScenaTokens.Space.sm)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.md))

                VStack(alignment: .leading, spacing: ScenaTokens.Space.badgePadV) {
                    Text(show.title)
                        .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: ScenaTokens.Space.xs) {
                        if let yearRange = show.yearRange {
                            Text(yearRange)
                                .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text("· \(ScenaLocalized.librarySeasonWatchedCount(show.watchedEpisodes, show.totalEpisodes))")
                            .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(ScenaTokens.Space.sm)
            .background(
                ScenaTokens.Palette.cardSurface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.md)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ScenaTokens.Radius.md)
                    .strokeBorder(
                        ScenaTokens.Palette.separator.opacity(ScenaTokens.Opacity.cardStroke),
                        lineWidth: ScenaTokens.Space.strokeThin
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let next = show.nextUpEpisode {
                Button { store.openItem(next) } label: {
                    Label(
                        next.episodeCode.map { ScenaLocalized.libraryContinueEpisode($0) } ?? ScenaLocalized.libraryPlayNextUnwatched,
                        systemImage: "play.fill"
                    )
                }
            }
            Button(action: onOpen) {
                Label(ScenaLocalized.libraryDetails, systemImage: "info.circle")
            }
            Button(action: onFixMatch) {
                Label(ScenaLocalized.libraryFixMatch, systemImage: "wand.and.stars")
            }
        }
        .task(id: show.representativeItem.id) {
            if let hit = store.cachedThumbnail(for: show.representativeItem.id, role: .poster) {
                thumbnail = hit
                return
            }
            let loaded = await store.loadThumbnailIfNeeded(for: show.representativeItem, role: .poster)
            if !Task.isCancelled { thumbnail = loaded }
        }
    }

    @ViewBuilder
    private var showArtwork: some View {
        if let thumbnail {
            let isLandscape = show.posterURL == nil && show.representativeItem.tmdbPosterPath == nil && thumbnail.size.width > thumbnail.size.height
            if isLandscape {
                Color.clear
                    .overlay {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: ScenaTokens.Radius.lg)
                    }
                    .clipped()
                    .overlay {
                        Color.black.opacity(ScenaTokens.Opacity.wallScrim)
                    }
                    .overlay {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs))
                            .padding(ScenaTokens.Space.xs)
                    }
            } else {
                Color.clear
                    .overlay {
                        Image(nsImage: thumbnail).resizable().scaledToFill()
                    }
                    .clipped()
            }
        } else {
            ZStack {
                ScenaTokens.Palette.cinemaStage
                Image(systemName: "tv")
                    .font(.system(size: ScenaTokens.Space.controlMd))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct LibraryAudioRow: View {
    let store: LibraryStore
    let item: LibraryVideoItem
    @State private var thumbnail: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button { store.openItem(item) } label: {
            HStack(spacing: ScenaTokens.Space.md) {
                Color.clear
                    .frame(width: ScenaTokens.Space.podcastRowArtworkSize, height: ScenaTokens.Space.podcastRowArtworkSize)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail).resizable().scaledToFill()
                        } else {
                            ZStack {
                                Color.primary.opacity(ScenaTokens.Opacity.subtleFill)
                                Image(systemName: "waveform")
                                    .font(.system(size: ScenaTokens.FontSize.body))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm))

                VStack(alignment: .leading, spacing: ScenaTokens.Space.badgePadV) {
                    Text(item.displayTitle)
                        .font(.system(size: ScenaTokens.FontSize.body, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    let subtitle = [item.artist, item.album].compactMap { $0 }.joined(separator: " · ")
                    Text(subtitle.isEmpty ? item.fileExtension : subtitle)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(item.formattedDuration)
                    .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, ScenaTokens.Space.md)
            .padding(.vertical, ScenaTokens.Space.rowPadV)
            .background(
                ScenaTokens.Palette.cardSurface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { store.openItem(item) } label: { Label(ScenaLocalized.libraryPlay, systemImage: "play.fill") }
            Button { store.revealInFinder(item) } label: { Label(ScenaLocalized.historyRevealInFinder, systemImage: "folder") }
            Button { store.hideFolder(for: item) } label: { Label(ScenaLocalized.libraryHideFolder, systemImage: "eye.slash") }
        }
        .task(id: item.id) {
            if let hit = store.cachedThumbnail(for: item.id, role: .poster) {
                thumbnail = hit
                return
            }
            let loaded = await store.loadThumbnailIfNeeded(for: item, role: .poster)
            if !Task.isCancelled { thumbnail = loaded }
        }
    }
}
