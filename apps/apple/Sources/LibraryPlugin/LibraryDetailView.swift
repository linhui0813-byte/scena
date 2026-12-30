import RatingsCore
import ScenaDesignSystem
import SwiftUI

public struct LibraryDetailView: View {
    let store: LibraryStore
    let item: LibraryVideoItem
    let onFixMatch: () -> Void
    let onClose: () -> Void

    @State private var poster: NSImage?
    @State private var backdrop: NSImage?
    @State private var resolvedPayload: RatingDisplayPayload?
    @State private var watchAvailability: WatchAvailabilityResult?
    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.lg) {
                heroSection

                VStack(alignment: .leading, spacing: ScenaTokens.Space.md) {
                    if !item.sourceTags.isEmpty {
                        HStack(spacing: ScenaTokens.Space.xs) {
                            Text(ScenaLocalized.libraryQuality)
                                .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(item.sourceTags, id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold))
                                    .padding(.horizontal, ScenaTokens.Space.badgePadH)
                                    .padding(.vertical, ScenaTokens.Space.badgePadV)
                                    .background(Color.primary.opacity(ScenaTokens.Opacity.subtleFill), in: Capsule())
                            }
                        }
                    }

                    let pills = ratingPillItems
                    if !pills.isEmpty {
                        RatingPillView(
                            items: pills,
                            mode: .full,
                            onOpenURL: store.onOpenRatingURL
                        )
                    }
                    if resolvedPayload?.status == .ambiguous {
                        Text(ScenaLocalized.ratingsAmbiguousMatch)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }

                    availableOnSection

                    if let overview = item.overview, !overview.isEmpty {
                        VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                            Text(ScenaLocalized.librarySynopsis)
                                .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                            Text(overview)
                                .font(.system(size: ScenaTokens.FontSize.body))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if !item.cast.isEmpty {
                        VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                            Text(ScenaLocalized.libraryCast)
                                .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: ScenaTokens.Space.sm) {
                                    ForEach(Array(item.cast.enumerated()), id: \.offset) { _, member in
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
                            }
                        }
                    }
                }
                .padding(.horizontal, ScenaTokens.Space.lg)
                .padding(.bottom, ScenaTokens.Space.lg)
            }
        }
        .frame(
            minWidth: ScenaTokens.Space.settingsMinWidth,
            idealWidth: ScenaTokens.Space.settingsWidth,
            minHeight: ScenaTokens.Space.shortcutsSheetHeight,
            idealHeight: ScenaTokens.Space.settingsHeight
        )
        .task(id: "\(item.id)|\(item.tmdbPosterPath ?? "")|\(item.tmdbBackdropPath ?? "")|\(store.ratingsRevision)|\(store.tmdbRevision)") {
            async let p = store.loadThumbnailIfNeeded(for: item, role: .poster)
            async let b = store.loadThumbnailIfNeeded(for: item, role: .backdrop)
            async let r = store.resolveRatings(for: item)
            async let a = store.resolveWatchAvailability(for: item)
            let (loadedPoster, loadedBackdrop, loadedRating, loadedAvailability) = await (p, b, r, a)
            if !Task.isCancelled {
                poster = loadedPoster
                backdrop = loadedBackdrop
                resolvedPayload = loadedRating
                watchAvailability = loadedAvailability
            }
        }
    }

    private var ratingPillItems: [RatingPillItem] {
        if let payload = resolvedPayload {
            let entries = payload.orderedEntries
            if !entries.isEmpty {
                return entries.map { entry in
                    RatingPillItem(
                        id: entry.id,
                        badgeText: entry.label,
                        votesText: RatingPillItem.formattedVotes(entry.votes),
                        url: entry.url,
                        isFallback: entry.isSearchFallback,
                        accessibilityText: entry.isSearchFallback
                            ? ScenaLocalized.ratingsSearchOnDouban
                            : entry.label
                    )
                }
            }
        }
        let ordered = RatingOrdering.resolve(
            title: item.displayTitle,
            originalTitle: item.originalTitle,
            isCNChannel: false
        )
        let sortedBadges = item.ratings.sorted { lhs, rhs in
            if ordered == .doubanFirst {
                return lhs.source == "douban" && rhs.source != "douban"
            }
            return lhs.source == "imdb" && rhs.source != "imdb"
        }
        return sortedBadges.map { badge in
            let url: URL?
            switch badge.source {
            case "imdb":
                url = item.imdbID.flatMap { RatingLinkValidator.imdbTitleURL(id: $0) }
            case "douban":
                url = item.doubanID.flatMap { RatingLinkValidator.doubanSubjectURL(id: $0) }
                    ?? RatingLinkValidator.doubanSearchURL(title: item.displayTitle, originalTitle: item.originalTitle)
            default:
                url = nil
            }
            return RatingPillItem(
                id: badge.source,
                badgeText: badge.displayLabel,
                votesText: RatingPillItem.formattedVotes(badge.votes),
                url: url,
                isFallback: false
            )
        }
    }

    @ViewBuilder
    private var availableOnSection: some View {
        if let result = watchAvailability, !result.providers.isEmpty {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                Text(ScenaLocalized.availabilitySectionTitle)
                    .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ScenaTokens.Space.sm) {
                        ForEach(result.providers) { provider in
                            Button {
                                if let handler = store.onOpenAvailabilityProvider {
                                    handler(provider)
                                } else if let url = provider.webURL {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                HStack(spacing: ScenaTokens.Space.xs) {
                                    if let key = provider.symbolKey,
                                       let image = ChannelSymbolLoader.shared.templateImage(named: key, side: ScenaTokens.Space.faviconSize) {
                                        Image(nsImage: image)
                                            .renderingMode(.template)
                                            .resizable()
                                            .interpolation(.high)
                                            .scaledToFit()
                                            .frame(width: ScenaTokens.Space.faviconSize, height: ScenaTokens.Space.faviconSize)
                                            .accessibilityHidden(true)
                                    }
                                    Text(provider.name)
                                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                                }
                                .padding(.horizontal, ScenaTokens.Space.md)
                                .padding(.vertical, ScenaTokens.Space.xs)
                                .background(Color.primary.opacity(ScenaTokens.Opacity.subtleFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(
                                (provider.scenaChannelPluginID.flatMap { store.isChannelPluginEnabled?($0) } == true)
                                    ? ScenaLocalized.availabilityOpenInScena
                                    : ScenaLocalized.availabilityOpenInBrowser
                            )
                        }
                    }
                }
                if result.attribution != nil {
                    Text(ScenaLocalized.availabilityAttributionTMDB)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.secondary)
                }
            }
        } else if store.tmdbClientStatus == .disabled {
            Text(ScenaLocalized.availabilityEmptyNoTMDbKey)
                .font(.system(size: ScenaTokens.FontSize.caption))
                .foregroundStyle(.secondary)
        }
    }

    private var heroSection: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: ScenaTokens.Space.libraryDetailHeroHeight)
                .overlay {
                    if let backdrop {
                        Image(nsImage: backdrop).resizable().scaledToFill()
                    } else if let poster {
                        Color.clear
                            .overlay {
                                Image(nsImage: poster)
                                    .resizable()
                                    .scaledToFill()
                                    .blur(radius: ScenaTokens.Radius.hud)
                            }
                            .clipped()
                            .overlay(Color.black.opacity(ScenaTokens.Opacity.wallScrim))
                    } else {
                        ScenaTokens.Palette.cinemaStage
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
                HStack {
                    if item.hasManualOverride {
                        Label(ScenaLocalized.libraryFixMatchPinnedBadge, systemImage: "pin.fill")
                            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold))
                            .padding(.horizontal, ScenaTokens.Space.badgePadH)
                            .padding(.vertical, ScenaTokens.Space.badgePadV)
                            .background(Color.accentColor.opacity(ScenaTokens.Opacity.badgeFill), in: Capsule())
                    }
                    Spacer()
                    Button(ScenaLocalized.libraryClose, action: onClose)
                        .adaptiveGlassButton()
                        .keyboardShortcut(.cancelAction)
                }

                HStack(alignment: .bottom, spacing: ScenaTokens.Space.lg) {
                    Color.clear
                        .frame(width: ScenaTokens.Space.libraryHeroPosterWidth, height: ScenaTokens.Space.libraryHeroPosterHeight)
                        .overlay {
                            if let poster {
                                Image(nsImage: poster).resizable().scaledToFill()
                            } else {
                                ZStack {
                                    ScenaTokens.Palette.cinemaStage
                                    Image(systemName: item.parsedKind == .audio ? "waveform" : "film")
                                        .font(.system(size: ScenaTokens.Space.controlMd))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.md))

                    VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                        if let code = item.episodeCode {
                            Text(code)
                                .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                        }
                        Text(item.displayTitle)
                            .font(.system(size: ScenaTokens.FontSize.hero, weight: .bold))
                            .lineLimit(2)

                        if let original = item.originalTitle, original != item.displayTitle {
                            Text(original)
                                .font(.system(size: ScenaTokens.FontSize.headline))
                                .foregroundStyle(.secondary)
                        }

                        metadataLine

                        actionButtons
                    }
                    Spacer()
                }
            }
            .padding(ScenaTokens.Space.lg)
        }
    }

    private var metadataLine: some View {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if let runtime = item.formattedRuntime { parts.append(runtime) }
        if !item.genres.isEmpty { parts.append(item.genres.prefix(3).joined(separator: ", ")) }
        return Text(parts.joined(separator: " · "))
            .font(.system(size: ScenaTokens.FontSize.footnote))
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private var actionButtons: some View {
        HStack(spacing: ScenaTokens.Space.sm) {
            Button {
                store.openItem(item)
                onClose()
            } label: {
                Label(
                    item.isInProgress ? ScenaLocalized.libraryResume : ScenaLocalized.libraryPlay,
                    systemImage: "play.fill"
                )
            }
            .adaptiveGlassButton(prominent: true)

            if item.isInProgress || item.isCompleted {
                Button {
                    store.openFromStart(item)
                    onClose()
                } label: {
                    Label(ScenaLocalized.libraryPlayFromStart, systemImage: "arrow.counterclockwise")
                }
                .adaptiveGlassButton()
            }

            Button {
                store.setWatched(!item.isCompleted, for: item)
            } label: {
                Label(
                    item.isCompleted ? ScenaLocalized.libraryMarkUnwatched : ScenaLocalized.libraryMarkWatched,
                    systemImage: item.isCompleted ? "circle" : "checkmark.circle"
                )
            }
            .adaptiveGlassButton()

            Menu {
                Button { store.revealInFinder(item) } label: {
                    Label(ScenaLocalized.historyRevealInFinder, systemImage: "folder")
                }
                Button(action: onFixMatch) {
                    Label(ScenaLocalized.libraryFixMatch, systemImage: "wand.and.stars")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: ScenaTokens.FontSize.body))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.top, ScenaTokens.Space.xs)
    }
}
