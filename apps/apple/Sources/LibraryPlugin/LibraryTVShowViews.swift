import ScenaDesignSystem
import SwiftUI

struct LibraryTVShowDetailView: View {
    let store: LibraryStore
    let show: LibraryTVShowGroup
    let onBack: () -> Void
    let onOpenEpisodeDetail: (LibraryVideoItem) -> Void
    let onFixMatch: (LibraryVideoItem) -> Void

    @State private var selectedSeasonNumber: Int = 1
    @State private var backdrop: NSImage?
    @State private var poster: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    private var activeSeason: LibrarySeasonGroup? {
        show.seasons.first(where: { $0.seasonNumber == selectedSeasonNumber }) ?? show.seasons.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.lg) {
                heroHeader

                if !show.genres.isEmpty || show.overview != nil {
                    VStack(alignment: .leading, spacing: ScenaTokens.Space.sm) {
                        if let overview = show.overview, !overview.isEmpty {
                            Text(ScenaLocalized.librarySynopsis)
                                .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                            Text(overview)
                                .font(.system(size: ScenaTokens.FontSize.body))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, ScenaTokens.Space.lg)
                }

                if !show.cast.isEmpty {
                    castStrip
                }

                VStack(alignment: .leading, spacing: ScenaTokens.Space.md) {
                    HStack(spacing: ScenaTokens.Space.md) {
                        if show.seasons.count >= 2 {
                            Picker(ScenaLocalized.librarySeasons, selection: $selectedSeasonNumber) {
                                ForEach(show.seasons) { season in
                                    Text(ScenaLocalized.librarySeasonNumber(season.seasonNumber))
                                        .tag(season.seasonNumber)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: ScenaTokens.Space.librarySeasonPickerMaxWidth)
                        } else if let only = show.seasons.first {
                            Text(ScenaLocalized.librarySeasonNumber(only.seasonNumber))
                                .font(.system(size: ScenaTokens.FontSize.title, weight: .semibold))
                        }

                        Spacer()

                        if let season = activeSeason {
                            Text(ScenaLocalized.librarySeasonWatchedCount(season.watchedCount, season.totalCount))
                                .font(.system(size: ScenaTokens.FontSize.footnote).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let season = activeSeason {
                        LazyVStack(spacing: ScenaTokens.Space.sm) {
                            ForEach(season.episodes) { episode in
                                LibraryEpisodeRow(
                                    store: store,
                                    episode: episode,
                                    onDetails: { onOpenEpisodeDetail(episode) },
                                    onFixMatch: { onFixMatch(episode) }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, ScenaTokens.Space.lg)
                .padding(.bottom, ScenaTokens.Space.xl)
            }
        }
        .softTopScrollEdge()
        .onAppear {
            if let nextSeason = show.nextUpEpisode?.season,
               show.seasons.contains(where: { $0.seasonNumber == nextSeason }) {
                selectedSeasonNumber = nextSeason
            } else if let first = show.seasons.first?.seasonNumber {
                selectedSeasonNumber = first
            }
        }
        .task(id: show.id) {
            async let loadPoster = store.loadThumbnailIfNeeded(for: show.representativeItem, role: .poster)
            async let loadBackdrop = store.loadThumbnailIfNeeded(for: show.representativeItem, role: .backdrop)
            let (p, b) = await (loadPoster, loadBackdrop)
            if !Task.isCancelled {
                poster = p
                backdrop = b
            }
        }
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: ScenaTokens.Space.libraryShowHeroHeight)
                .overlay {
                    if let backdrop {
                        Image(nsImage: backdrop).resizable().scaledToFill()
                    } else {
                        LinearGradient(
                            colors: [Color.accentColor.opacity(ScenaTokens.Opacity.curveFill), ScenaTokens.Palette.canvasBackground(for: colorScheme)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(
                        colors: [
                            ScenaTokens.Palette.canvasBackground(for: colorScheme).opacity(ScenaTokens.Opacity.wallScrim),
                            ScenaTokens.Palette.canvasBackground(for: colorScheme)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .overlay {
                    LinearGradient(
                        colors: [
                            ScenaTokens.Palette.canvasBackground(for: colorScheme).opacity(ScenaTokens.Opacity.overlayBackdrop),
                            ScenaTokens.Palette.canvasBackground(for: colorScheme).opacity(ScenaTokens.Opacity.subtleFill)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }

            VStack(alignment: .leading, spacing: ScenaTokens.Space.md) {
                Button(action: onBack) {
                    Label(ScenaLocalized.libraryBackToLibrary, systemImage: "chevron.left")
                }
                .adaptiveGlassButton()

                HStack(alignment: .bottom, spacing: ScenaTokens.Space.lg) {
                    Color.clear
                        .frame(width: ScenaTokens.Space.libraryHeroPosterWidth, height: ScenaTokens.Space.libraryHeroPosterHeight)
                        .overlay {
                            if let poster {
                                Image(nsImage: poster).resizable().scaledToFill()
                            } else {
                                ZStack {
                                    ScenaTokens.Palette.cinemaStage
                                    Image(systemName: "tv")
                                        .font(.system(size: ScenaTokens.Space.controlMd))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.md))

                    VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                        Text(show.title)
                            .font(.system(size: ScenaTokens.FontSize.hero, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if let original = show.originalTitle, original != show.title {
                            Text(original)
                                .font(.system(size: ScenaTokens.FontSize.headline))
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: ScenaTokens.Space.sm) {
                            if let years = show.yearRange {
                                Text(years).monospacedDigit()
                            }
                            if !show.genres.isEmpty {
                                Text(show.genres.prefix(3).joined(separator: " · "))
                            }
                            if let rating = show.preferredRating {
                                Text(rating.displayLabel)
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                            }
                        }
                        .font(.system(size: ScenaTokens.FontSize.footnote))
                        .foregroundStyle(.secondary)

                        HStack(spacing: ScenaTokens.Space.sm) {
                            if let next = show.nextUpEpisode {
                                Button { store.openItem(next) } label: {
                                    Label(
                                        next.episodeCode.map { ScenaLocalized.libraryContinueEpisode($0) }
                                            ?? ScenaLocalized.libraryPlayNextUnwatched,
                                        systemImage: "play.fill"
                                    )
                                }
                                .adaptiveGlassButton(prominent: true)
                            }
                            Button { onFixMatch(show.representativeItem) } label: {
                                Label(ScenaLocalized.libraryFixMatch, systemImage: "wand.and.stars")
                            }
                            .adaptiveGlassButton()
                        }
                        .padding(.top, ScenaTokens.Space.xs)
                    }
                    Spacer()
                }
            }
            .padding(ScenaTokens.Space.lg)
        }
    }

    private var castStrip: some View {
        VStack(alignment: .leading, spacing: ScenaTokens.Space.sm) {
            Text(ScenaLocalized.libraryCast)
                .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                .padding(.horizontal, ScenaTokens.Space.lg)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ScenaTokens.Space.sm) {
                    ForEach(Array(show.cast.enumerated()), id: \.offset) { _, member in
                        VStack(alignment: .leading, spacing: ScenaTokens.Space.none) {
                            Text(member.name)
                                .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                            if let role = member.role, !role.isEmpty {
                                Text(role)
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, ScenaTokens.Space.md)
                        .padding(.vertical, ScenaTokens.Space.xs)
                        .background(Color.primary.opacity(ScenaTokens.Opacity.subtleFill), in: Capsule())
                    }
                }
                .padding(.horizontal, ScenaTokens.Space.lg)
            }
        }
    }
}

private struct LibraryEpisodeRow: View {
    let store: LibraryStore
    let episode: LibraryVideoItem
    let onDetails: () -> Void
    let onFixMatch: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: ScenaTokens.Space.md) {
            Button { store.openItem(episode) } label: {
                HStack(spacing: ScenaTokens.Space.md) {
                    Text(episode.episodeCode ?? ScenaLocalized.libraryEpisodeNumber(episode.episode ?? 1))
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: ScenaTokens.Space.metadataLabelWidth, alignment: .leading)

                    VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                        HStack(spacing: ScenaTokens.Space.sm) {
                            Text(episode.displayTitle)
                                .font(.system(size: ScenaTokens.FontSize.body, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if episode.isCompleted {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: ScenaTokens.FontSize.caption))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        if episode.isInProgress {
                            ProgressView(value: episode.progress)
                                .progressViewStyle(.linear)
                                .frame(maxWidth: ScenaTokens.Space.cardMaxWidth)
                        }
                    }

                    Spacer()

                    Text(episode.formattedDuration)
                        .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                store.setWatched(!episode.isCompleted, for: episode)
            } label: {
                Image(systemName: episode.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: ScenaTokens.FontSize.body))
                    .foregroundStyle(episode.isCompleted ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(episode.isCompleted ? ScenaLocalized.libraryMarkUnwatched : ScenaLocalized.libraryMarkWatched)
            .accessibilityLabel(episode.isCompleted ? ScenaLocalized.libraryMarkUnwatched : ScenaLocalized.libraryMarkWatched)
        }
        .padding(.horizontal, ScenaTokens.Space.md)
        .padding(.vertical, ScenaTokens.Space.sm)
        .background(
            ScenaTokens.Palette.cardSurface(for: colorScheme),
            in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm)
        )
        .contextMenu {
            Button { store.openItem(episode) } label: {
                Label(episode.isInProgress ? ScenaLocalized.libraryResume : ScenaLocalized.libraryPlay, systemImage: "play.fill")
            }
            Button(action: onDetails) { Label(ScenaLocalized.libraryDetails, systemImage: "info.circle") }
            Button(action: onFixMatch) { Label(ScenaLocalized.libraryFixMatch, systemImage: "wand.and.stars") }
            Button { store.openFromStart(episode) } label: {
                Label(ScenaLocalized.libraryPlayFromStart, systemImage: "arrow.counterclockwise")
            }
            Button { store.revealInFinder(episode) } label: {
                Label(ScenaLocalized.historyRevealInFinder, systemImage: "folder")
            }
        }
    }
}
