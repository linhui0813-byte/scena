import RatingsCore
import ScenaDesignSystem
import SwiftUI

public struct FixMatchSheetView: View {
    let store: LibraryStore
    let item: LibraryVideoItem
    let onDismiss: () -> Void

    @State private var searchQuery: String = ""
    @State private var candidates: [TMDbSearchCandidate] = []
    @State private var imdbCandidates: [IMDbSuggestionCandidate] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var didSearch = false

    @State private var title: String = ""
    @State private var originalTitle: String = ""
    @State private var yearText: String = ""
    @State private var imdbText: String = ""
    @State private var doubanIDText: String = ""
    @State private var doubanScoreText: String = ""
    @State private var validationError: String?
    @State private var matchFeedback: String?

    private var mediaType: TMDbMediaType {
        item.parsedKind == .episode ? .tv : .movie
    }

    public var body: some View {
        VStack(spacing: ScenaTokens.Space.none) {
            Form {
                Section(ScenaLocalized.libraryFixMatchIMDbResults) {
                    HStack(spacing: ScenaTokens.Space.sm) {
                        TextField(ScenaLocalized.libraryFixMatchSearchIMDbPlaceholder, text: $searchQuery)
                            .onSubmit { performIMDbSearch() }
                        Button(ScenaLocalized.libraryFixMatchSearchIMDbButton) {
                            performIMDbSearch()
                        }
                        .disabled(isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if store.activeTMDbClient()?.isConfigured == true {
                        Button(ScenaLocalized.libraryFixMatchSearchButton) {
                            performSearch()
                        }
                        .controlSize(.small)
                        .disabled(isSearching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let matchFeedback {
                        Text(matchFeedback)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }
                    if isSearching {
                        ProgressView(ScenaLocalized.libraryFixMatchSearching)
                    } else if let searchError {
                        Text(searchError)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.red)
                    } else if didSearch && candidates.isEmpty && imdbCandidates.isEmpty {
                        Text(ScenaLocalized.libraryFixMatchNoResults)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(imdbCandidates.prefix(8)) { candidate in
                            Button {
                                title = candidate.title
                                if let y = candidate.year { yearText = String(y) }
                                imdbText = candidate.id
                                validationError = nil
                                matchFeedback = ScenaLocalized.libraryFixMatchAppliedMatch
                            } label: {
                                HStack(spacing: ScenaTokens.Space.sm) {
                                    VStack(alignment: .leading, spacing: ScenaTokens.Space.none) {
                                        Text(candidate.title)
                                            .font(.system(size: ScenaTokens.FontSize.body, weight: .medium))
                                        HStack(spacing: ScenaTokens.Space.xs) {
                                            if let y = candidate.year { Text(String(y)).monospacedDigit() }
                                            Text(candidate.id).monospaced()
                                            if let q = candidate.qid { Text(q) }
                                        }
                                        .font(.system(size: ScenaTokens.FontSize.caption))
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(candidates.prefix(8)) { candidate in
                            Button {
                                applyCandidate(candidate)
                            } label: {
                                HStack(spacing: ScenaTokens.Space.sm) {
                                    VStack(alignment: .leading, spacing: ScenaTokens.Space.none) {
                                        Text(candidate.title)
                                            .font(.system(size: ScenaTokens.FontSize.body, weight: .medium))
                                        HStack(spacing: ScenaTokens.Space.xs) {
                                            if let y = candidate.year { Text(String(y)).monospacedDigit() }
                                            if let orig = candidate.originalTitle, orig != candidate.title {
                                                Text(orig).lineLimit(1)
                                            }
                                        }
                                        .font(.system(size: ScenaTokens.FontSize.caption))
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let score = candidate.voteAverage, score > 0 {
                                        Text(String(format: "%.1f", score))
                                            .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(ScenaLocalized.libraryFixMatchManualSection) {
                    TextField(ScenaLocalized.libraryTitleField, text: $title)
                    TextField(ScenaLocalized.libraryFixMatchOriginalTitle, text: $originalTitle)
                    TextField(ScenaLocalized.libraryFixMatchYear, text: $yearText)
                    TextField(ScenaLocalized.libraryFixMatchIMDbID, text: $imdbText)
                    TextField(ScenaLocalized.libraryFixMatchDoubanID, text: $doubanIDText)
                    TextField(ScenaLocalized.libraryFixMatchDoubanScore, text: $doubanScoreText)
                    if let validationError {
                        Text(validationError)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: ScenaTokens.Space.sm) {
                if item.hasManualOverride {
                    Button(ScenaLocalized.libraryFixMatchClear, role: .destructive) {
                        store.clearMatch(for: item)
                        onDismiss()
                    }
                }
                Spacer()
                Button(ScenaLocalized.openURLCancel, role: .cancel, action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Button(ScenaLocalized.libraryFixMatchPin) {
                    saveManualMatch()
                }
                .adaptiveGlassButton(prominent: true)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(ScenaTokens.Space.base)
        }
        .navigationTitle(ScenaLocalized.libraryFixMatchTitle)
        .frame(
            minWidth: ScenaTokens.Space.channelSettingsSheetWidth,
            idealWidth: ScenaTokens.Space.shortcutsSheetWidth,
            minHeight: ScenaTokens.Space.channelSettingsSheetHeight,
            idealHeight: ScenaTokens.Space.shortcutsSheetHeight
        )
        .onAppear {
            let baseTitle = item.parsedKind == .episode ? (item.showTitle ?? item.displayTitle) : item.displayTitle
            searchQuery = baseTitle
            title = baseTitle
            originalTitle = item.originalTitle ?? ""
            yearText = item.year.map(String.init) ?? ""
            imdbText = item.imdbID ?? ""
            doubanIDText = item.doubanID ?? ""
            if let existingDouban = item.ratings.first(where: { $0.source == "douban" }) {
                doubanScoreText = String(format: "%.1f", existingDouban.value)
            }
        }
    }

    private func performIMDbSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        searchError = nil
        matchFeedback = nil
        candidates = []
        imdbCandidates = []
        didSearch = true
        Task {
            do {
                imdbCandidates = try await store.searchIMDbCandidates(query: q)
            } catch {
                searchError = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func performSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        searchError = nil
        matchFeedback = nil
        candidates = []
        imdbCandidates = []
        didSearch = true
        let parsedYear = Int(yearText.trimmingCharacters(in: .whitespacesAndNewlines))
        Task {
            do {
                candidates = try await store.searchTMDb(query: q, year: parsedYear, type: mediaType)
            } catch {
                searchError = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func applyCandidate(_ candidate: TMDbSearchCandidate) {
        isSearching = true
        searchError = nil
        matchFeedback = nil
        Task {
            if let detail = try? await store.fetchTMDbDetail(id: candidate.id, type: candidate.mediaType) {
                let override = LibraryMatchOverride(
                    title: detail.title.isEmpty ? candidate.title : detail.title,
                    originalTitle: detail.originalTitle ?? candidate.originalTitle,
                    year: detail.year ?? candidate.year,
                    imdbID: detail.imdbID,
                    tmdbID: detail.id,
                    tmdbType: detail.mediaType.rawValue,
                    overview: detail.overview ?? candidate.overview,
                    genres: detail.genres,
                    cast: detail.cast.map { NFOCastMember(name: $0.name, role: $0.character) },
                    runtimeMinutes: detail.runtimeMinutes,
                    posterPath: detail.posterPath ?? candidate.posterPath,
                    backdropPath: detail.backdropPath ?? candidate.backdropPath
                )
                store.pinMatch(override, for: item)
                matchFeedback = ScenaLocalized.libraryFixMatchAppliedMatch
                isSearching = false
                onDismiss()
                return
            }
            let override = LibraryMatchOverride(
                title: candidate.title,
                originalTitle: candidate.originalTitle,
                year: candidate.year,
                tmdbID: candidate.id,
                tmdbType: candidate.mediaType.rawValue,
                overview: candidate.overview,
                posterPath: candidate.posterPath,
                backdropPath: candidate.backdropPath
            )
            store.pinMatch(override, for: item)
            matchFeedback = ScenaLocalized.libraryFixMatchAppliedMatch
            isSearching = false
            onDismiss()
        }
    }

    private func saveManualMatch() {
        validationError = nil
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }

        let scoreTrim = doubanScoreText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedScore: Double?
        if !scoreTrim.isEmpty {
            guard let s = Double(scoreTrim), s.isFinite, (0...10).contains(s) else {
                validationError = ScenaLocalized.libraryFixMatchInvalidScore
                return
            }
            parsedScore = s
        }

        let yearTrim = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedYear: Int?
        if !yearTrim.isEmpty {
            guard let y = Int(yearTrim), (1888...2200).contains(y) else {
                validationError = ScenaLocalized.libraryFixMatchInvalidYear
                return
            }
            parsedYear = y
        }

        let imdbTrim = imdbText.trimmingCharacters(in: .whitespacesAndNewlines)
        var imdbID: String?
        if !imdbTrim.isEmpty {
            guard let extracted = MediaIdentityNormalizer.extractIMDbID(from: imdbTrim) else {
                validationError = ScenaLocalized.libraryFixMatchInvalidIMDbID
                return
            }
            imdbID = extracted
        }

        let doubanTrim = doubanIDText.trimmingCharacters(in: .whitespacesAndNewlines)
        var doubanID: String?
        if !doubanTrim.isEmpty {
            guard let extracted = MediaIdentityNormalizer.extractDoubanID(from: doubanTrim) else {
                validationError = ScenaLocalized.libraryFixMatchInvalidDoubanID
                return
            }
            doubanID = extracted
        }

        let origTrim = originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let override = LibraryMatchOverride(
            title: cleanTitle,
            originalTitle: origTrim.isEmpty ? nil : origTrim,
            year: parsedYear,
            imdbID: imdbID,
            doubanID: doubanID,
            doubanScore: parsedScore
        )
        store.pinMatch(override, for: item)
        matchFeedback = ScenaLocalized.libraryFixMatchAppliedMatch
        onDismiss()
    }
}
