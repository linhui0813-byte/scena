import ScenaDesignSystem
import SwiftUI

public struct LibraryMediaSourceView: View {
    @Bindable var store: LibraryStore
    let topShelf: AnyView?
    @State private var isSearchPresented = false
    @State private var pendingRemoveFolder: URL?
    @State private var selectedShowID: String?
    @Environment(\.colorScheme) private var colorScheme

    public init(store: LibraryStore, topShelf: AnyView? = nil) {
        self.store = store
        self.topShelf = topShelf
    }

    private let columns: [GridItem] = [
        GridItem(
            .adaptive(minimum: ScenaTokens.Space.cardMinWidth, maximum: ScenaTokens.Space.cardMaxWidth),
            spacing: ScenaTokens.Space.base
        )
    ]

    private var selectedShow: LibraryTVShowGroup? {
        guard let selectedShowID else { return nil }
        return store.tvShowGroups.first(where: { $0.id == selectedShowID })
    }

    private var detailItem: LibraryVideoItem? {
        guard let id = store.activeDetailItemID else { return nil }
        return store.visibleItems.first(where: { $0.id == id })
    }

    private var fixMatchItem: LibraryVideoItem? {
        guard let id = store.activeFixMatchItemID else { return nil }
        return store.visibleItems.first(where: { $0.id == id })
    }

    public var body: some View {
        ZStack {
            ScenaTokens.Palette.canvasBackground(for: colorScheme)
                .ignoresSafeArea()

            if store.folderURLs.isEmpty {
                emptyNoFoldersView
            } else if let show = selectedShow {
                LibraryTVShowDetailView(
                    store: store,
                    show: show,
                    onBack: { selectedShowID = nil },
                    onOpenEpisodeDetail: { store.activeDetailItemID = $0.id },
                    onFixMatch: { store.activeFixMatchItemID = $0.id }
                )
            } else {
                VStack(spacing: ScenaTokens.Space.none) {
                    sourceFilterStrip
                    libraryContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $store.searchQuery, isPresented: $isSearchPresented, placement: .toolbar, prompt: ScenaLocalized.librarySearchVideos)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ScenaFocusSearch"))) { _ in
            isSearchPresented = true
        }
        .background {
            Color.clear
                .sheet(
                    item: Binding(
                        get: { detailItem },
                        set: { store.activeDetailItemID = $0?.id }
                    )
                ) { item in
                    LibraryDetailView(
                        store: store,
                        item: item,
                        onFixMatch: {
                            let id = item.id
                            store.activeDetailItemID = nil
                            store.activeFixMatchItemID = id
                        },
                        onClose: { store.activeDetailItemID = nil }
                    )
                    .frame(
                        minWidth: ScenaTokens.Space.settingsMinWidth,
                        idealWidth: ScenaTokens.Space.settingsWidth,
                        minHeight: ScenaTokens.Space.shortcutsSheetHeight,
                        idealHeight: ScenaTokens.Space.settingsHeight
                    )
                }
        }
        .background {
            Color.clear
                .sheet(
                    item: Binding(
                        get: { fixMatchItem },
                        set: { store.activeFixMatchItemID = $0?.id }
                    )
                ) { item in
                    FixMatchSheetView(store: store, item: item, onDismiss: { store.activeFixMatchItemID = nil })
                        .frame(
                            minWidth: ScenaTokens.Space.channelSettingsSheetWidth,
                            idealWidth: ScenaTokens.Space.shortcutsSheetWidth,
                            minHeight: ScenaTokens.Space.channelSettingsSheetHeight,
                            idealHeight: ScenaTokens.Space.shortcutsSheetHeight
                        )
                }
        }
        .background {
            Color.clear
                .confirmationDialog(
                    ScenaLocalized.libraryRemoveFolderTitle(pendingRemoveFolder?.lastPathComponent ?? ""),
                    isPresented: Binding(get: { pendingRemoveFolder != nil }, set: { if !$0 { pendingRemoveFolder = nil } }),
                    titleVisibility: .visible,
                    presenting: pendingRemoveFolder
                ) { folderURL in
                    Button(ScenaLocalized.libraryRemoveFolderButton(folderURL.lastPathComponent), role: .destructive) {
                        store.removeFolder(folderURL)
                    }
                    Button(ScenaLocalized.openURLCancel, role: .cancel) {}
                } message: { _ in
                    Text(ScenaLocalized.libraryRemoveFolderMessage)
                }
        }
    }

    @ViewBuilder
    private var emptyNoFoldersView: some View {
        if let topShelf {
            ScrollView {
                VStack(alignment: .leading, spacing: ScenaTokens.Space.xl) {
                    topShelf
                    addFolderEmptyState.padding(.vertical, ScenaTokens.Space.xl)
                }
                .padding(ScenaTokens.Space.lg)
            }
            .softTopScrollEdge()
        } else {
            addFolderEmptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var addFolderEmptyState: some View {
        ContentUnavailableView {
            Label(ScenaLocalized.emptyLibraryTitle, systemImage: "film.stack")
        } description: {
            Text(ScenaLocalized.emptyLibrarySubtitle)
        } actions: {
            Button(ScenaLocalized.actionAddFolder) { store.promptAddFolder() }
                .adaptiveGlassButton(prominent: true)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var libraryContent: some View {
        let isEmpty = store.selectedFilter == .tvShows ? store.filteredTVShows.isEmpty : store.filteredItems.isEmpty
        if isEmpty && store.isScanning {
            ContentUnavailableView {
                ProgressView()
                    .controlSize(.regular)
                    .padding(.bottom, ScenaTokens.Space.xs)
                Text(ScenaLocalized.libraryScanningTitle)
            } description: {
                Text(ScenaLocalized.libraryScanningSubtitle)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isEmpty {
            emptyFilteredState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: ScenaTokens.Space.xl) {
                    switch store.selectedFilter {
                    case .allMedia:
                        allMediaSections
                    case .movies:
                        sectionHeader(ScenaLocalized.libraryFilterMovies, count: store.filteredMovies.count)
                        movieGrid(store.filteredMovies)
                    case .tvShows:
                        sectionHeader(ScenaLocalized.libraryFilterTVShows, count: store.filteredTVShows.count)
                        showGrid(store.filteredTVShows)
                    case .audio:
                        sectionHeader(ScenaLocalized.libraryFilterAudio, count: store.filteredAudio.count)
                        audioList(store.filteredAudio)
                    case .continueWatching:
                        sectionHeader(ScenaLocalized.libraryInProgress, count: store.filteredItems.count)
                        movieGrid(store.filteredItems)
                    }
                }
                .padding(ScenaTokens.Space.lg)
            }
            .softTopScrollEdge()
        }
    }

    @ViewBuilder
    private var allMediaSections: some View {
        if store.searchQuery.isEmpty && store.selectedFolderPath == nil {
            if let topShelf {
                topShelf
            } else if !store.continueWatchingItems.isEmpty {
                sectionHeader(ScenaLocalized.navRecentlyWatched, count: store.continueWatchingItems.count)
                movieGrid(store.continueWatchingItems)
            }
        }
        if !store.filteredTVShows.isEmpty {
            sectionHeader(ScenaLocalized.libraryFilterTVShows, count: store.filteredTVShows.count)
            showGrid(store.filteredTVShows)
        }
        if !store.filteredMovies.isEmpty {
            sectionHeader(ScenaLocalized.libraryFilterMovies, count: store.filteredMovies.count)
            movieGrid(store.filteredMovies)
        }
        if !store.filteredAudio.isEmpty {
            sectionHeader(ScenaLocalized.libraryFilterAudio, count: store.filteredAudio.count)
            audioList(store.filteredAudio)
        }
    }

    private func movieGrid(_ items: [LibraryVideoItem]) -> some View {
        LazyVGrid(columns: columns, spacing: ScenaTokens.Space.base) {
            ForEach(items) { item in
                LibraryPosterCard(
                    store: store,
                    item: item,
                    onOpenDetail: { store.activeDetailItemID = item.id },
                    onFixMatch: { store.activeFixMatchItemID = item.id },
                    onRequestRemoveFolder: { pendingRemoveFolder = $0 }
                )
            }
        }
    }

    private func showGrid(_ shows: [LibraryTVShowGroup]) -> some View {
        LazyVGrid(columns: columns, spacing: ScenaTokens.Space.base) {
            ForEach(shows) { show in
                LibraryShowCard(
                    store: store,
                    show: show,
                    onOpen: { selectedShowID = show.id },
                    onFixMatch: { store.activeFixMatchItemID = show.representativeItem.id }
                )
            }
        }
    }

    private func audioList(_ items: [LibraryVideoItem]) -> some View {
        LazyVStack(spacing: ScenaTokens.Space.sm) {
            ForEach(items) { item in
                LibraryAudioRow(store: store, item: item)
            }
        }
    }

    @ViewBuilder
    private var emptyFilteredState: some View {
        if !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: store.searchQuery)
        } else if store.selectedFilter == .movies {
            filteredEmptyView(title: ScenaLocalized.libraryEmptyMovies, icon: "film", hint: ScenaLocalized.libraryEmptyMoviesHint)
        } else if store.selectedFilter == .tvShows {
            filteredEmptyView(title: ScenaLocalized.libraryEmptyTVShows, icon: "tv", hint: ScenaLocalized.libraryEmptyTVShowsHint)
        } else if store.selectedFilter == .audio {
            filteredEmptyView(title: ScenaLocalized.libraryEmptyAudio, icon: "waveform", hint: ScenaLocalized.libraryEmptyAudioHint)
        } else if store.selectedFilter == .continueWatching {
            filteredEmptyView(title: ScenaLocalized.libraryEmptyInProgress, icon: "clock.arrow.circlepath", hint: ScenaLocalized.libraryEmptyInProgressHint)
        } else if let selectedPath = store.selectedFolderPath {
            let skipped = store.unsupportedVideoCountByFolder[selectedPath] ?? 0
            let hint = skipped > 0
                ? ScenaLocalized.libraryUnsupportedOnlyFolder(skipped)
                : ScenaLocalized.libraryEmptyFolderHint
            filteredEmptyView(title: ScenaLocalized.libraryEmptyFolder, icon: "folder", hint: hint)
        } else {
            let totalSkipped = store.unsupportedVideoCountByFolder.values.reduce(0, +)
            if totalSkipped > 0 {
                filteredEmptyView(
                    title: ScenaLocalized.libraryEmptyFolder,
                    icon: "folder",
                    hint: ScenaLocalized.libraryUnsupportedOnlyFolder(totalSkipped)
                )
            } else {
                addFolderEmptyState
            }
        }
    }

    private func filteredEmptyView(title: String, icon: String, hint: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(hint)
        } actions: {
            Button(ScenaLocalized.libraryFilterAllMedia) {
                store.selectedFilter = .allMedia
                store.selectedFolderPath = nil
            }
            .adaptiveGlassButton(prominent: true)
        }
    }

    private var sourceFilterStrip: some View {
        HStack(spacing: ScenaTokens.Space.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ScenaTokens.Space.sm) {
                    filterChip(ScenaLocalized.libraryFilterAllMedia, icon: "film.stack", count: store.visibleItems.count, selected: store.selectedFolderPath == nil && store.selectedFilter == .allMedia) {
                        selectedShowID = nil; store.selectedFolderPath = nil; store.selectedFilter = .allMedia
                    }
                    filterChip(ScenaLocalized.libraryFilterMovies, icon: "film", count: store.movieItems.count, selected: store.selectedFolderPath == nil && store.selectedFilter == .movies) {
                        selectedShowID = nil; store.selectedFolderPath = nil; store.selectedFilter = .movies
                    }
                    filterChip(ScenaLocalized.libraryFilterTVShows, icon: "tv", count: store.tvShowGroups.count, selected: store.selectedFolderPath == nil && store.selectedFilter == .tvShows) {
                        selectedShowID = nil; store.selectedFolderPath = nil; store.selectedFilter = .tvShows
                    }
                    filterChip(ScenaLocalized.libraryFilterAudio, icon: "waveform", count: store.audioItems.count, selected: store.selectedFolderPath == nil && store.selectedFilter == .audio) {
                        selectedShowID = nil; store.selectedFolderPath = nil; store.selectedFilter = .audio
                    }
                    filterChip(ScenaLocalized.libraryInProgress, icon: "clock.arrow.circlepath", count: store.continueWatchingItems.count, selected: store.selectedFolderPath == nil && store.selectedFilter == .continueWatching) {
                        selectedShowID = nil; store.selectedFolderPath = nil; store.selectedFilter = .continueWatching
                    }

                    if !store.folderURLs.isEmpty {
                        Divider().frame(height: ScenaTokens.Space.wallHudDividerHeight) // faber-allow: semantic-separator separate status chips from folder source chips
                        ForEach(store.folderURLs, id: \.path) { folder in
                            let std = folder.standardizedFileURL
                            filterChip(std.lastPathComponent, icon: "folder", count: store.itemCount(inFolder: std.path), selected: store.selectedFolderPath == std.path) {
                                selectedShowID = nil; store.selectedFolderPath = std.path; store.selectedFilter = .allMedia
                            }
                            .contextMenu {
                                Button(ScenaLocalized.libraryRemoveSource, role: .destructive) { store.removeFolder(std) }
                            }
                        }
                    }
                }
            }

            Menu {
                ForEach(LibrarySortMode.allCases) { mode in
                    Button { store.sortMode = mode } label: {
                        if store.sortMode == mode { Label(mode.displayName, systemImage: "checkmark") }
                        else { Text(mode.displayName) }
                    }
                }
            } label: {
                Label(store.sortMode.displayName, systemImage: "arrow.up.arrow.down")
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(ScenaLocalized.librarySort)
            .accessibilityLabel(ScenaLocalized.librarySort)
        }
        .padding(.horizontal, ScenaTokens.Space.lg)
        .padding(.vertical, ScenaTokens.Space.sm)
    }

    private func filterChip(_ title: String, icon: String, count: Int?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: ScenaTokens.Space.xs) {
                Image(systemName: icon).font(.system(size: ScenaTokens.FontSize.caption))
                Text(title)
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? AnyShapeStyle(Color.white.opacity(ScenaTokens.Opacity.wallRimActive)) : AnyShapeStyle(.secondary))
                }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, ScenaTokens.Space.wallFilterChipPadH)
            .frame(height: ScenaTokens.Space.wallFilterChipHeight)
            .background(selected ? Color.accentColor : Color.primary.opacity(ScenaTokens.Opacity.subtleFill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ScenaTokens.Space.sm) {
            Text(title)
                .font(.system(size: ScenaTokens.FontSize.title, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("\(count)")
                .font(.system(size: ScenaTokens.FontSize.footnote).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}
