import LibraryPlugin
import RatingsCore
import ScenaDesignSystem
import SwiftUI

struct LibraryRatingsSettingsSection: View {
    @Bindable var app: AppModel
    @Bindable var store: LibraryStore

    @State private var apiKeyDraft: String = ""
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false
    @State private var cacheBytes: Int64 = 0

    @State private var doubanEndpointDraft: String = ""
    @State private var doubanTokenDraft: String = ""
    @State private var doubanFeedback: String?
    @State private var doubanFeedbackIsError = false

    var body: some View {
        imdbSection
        doubanSection
        tmdbSection
    }

    private var imdbSection: some View {
        Section {
            HStack(spacing: ScenaTokens.Space.sm) {
                Circle()
                    .fill(imdbStatusColor)
                    .frame(width: ScenaTokens.Space.sm, height: ScenaTokens.Space.sm)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: ScenaTokens.Space.none) {
                    Text(imdbStatusLabel)
                        .font(.system(size: ScenaTokens.FontSize.body))
                    if let runDate = app.imdbDatabaseStatus?.runDate, !runDate.isEmpty {
                        Text(ScenaLocalized.settingsRatingsIMDbRunDate(runDate))
                            .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if app.isRefreshingIMDb {
                    ProgressView()
                        .controlSize(.small)
                    Text(ScenaLocalized.settingsRatingsIMDbRefreshing)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.secondary)
                } else {
                    Button(app.imdbDatabaseStatus?.exists == true
                           ? ScenaLocalized.settingsRatingsIMDbRefresh
                           : ScenaLocalized.settingsRatingsIMDbDownload) {
                        Task { await app.refreshIMDbRatings(force: false) }
                    }
                    .controlSize(.small)
                }
            }

            if let fb = app.imdbRefreshFeedback {
                Text(fb)
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(app.imdbRefreshIsError ? Color.red : Color.secondary)
            }

            if app.imdbDatabaseStatus?.exists == true {
                Toggle(
                    ScenaLocalized.settingsRatingsIMDbAutoRefresh,
                    isOn: Binding(
                        get: { app.imdbAutoRefreshWeekly },
                        set: { app.setIMDbAutoRefreshWeekly($0) }
                    )
                )
            }
        } header: {
            Text(ScenaLocalized.settingsRatingsIMDbSection)
        } footer: {
            Text(ScenaLocalized.settingsRatingsIMDbAttribution)
                .font(.system(size: ScenaTokens.FontSize.caption))
                .foregroundStyle(.secondary)
        }
        .task {
            await app.refreshRatingsStatus()
        }
    }

    private var doubanSection: some View {
        Section {
            Toggle(
                ScenaLocalized.settingsRatingsDoubanEnable,
                isOn: Binding(
                    get: { app.doubanPoliteLookupEnabled },
                    set: { app.setDoubanPoliteLookupEnabled($0) }
                )
            )

            Toggle(
                ScenaLocalized.settingsRatingsDoubanShowInToolbar,
                isOn: Binding(
                    get: { app.showDoubanInToolbar },
                    set: { app.setShowDoubanInToolbar($0) }
                )
            )

            LabeledContent(ScenaLocalized.settingsRatingsDoubanEndpointLabel) {
                HStack(spacing: ScenaTokens.Space.sm) {
                    TextField("", text: $doubanEndpointDraft, prompt: Text(ScenaLocalized.settingsRatingsDoubanEndpointPlaceholder))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveDoubanEndpoint() }
                    Button(ScenaLocalized.settingsTMDbSaveKey) {
                        saveDoubanEndpoint()
                    }
                    .controlSize(.small)
                }
            }

            LabeledContent(ScenaLocalized.settingsRatingsDoubanTokenLabel) {
                HStack(spacing: ScenaTokens.Space.sm) {
                    SecureField("", text: $doubanTokenDraft, prompt: Text(ScenaLocalized.settingsRatingsDoubanTokenPlaceholder))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveDoubanToken() }
                    Button(ScenaLocalized.settingsTMDbSaveKey) {
                        saveDoubanToken()
                    }
                    .controlSize(.small)
                    .disabled(doubanTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if app.hasDoubanToken {
                        Button(ScenaLocalized.settingsTMDbRemoveKey, role: .destructive) {
                            removeDoubanToken()
                        }
                        .controlSize(.small)
                    }
                }
            }

            if app.doubanBreakerUntil != nil {
                Label(ScenaLocalized.settingsRatingsDoubanBreakerActive, systemImage: "pause.circle")
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(ScenaTokens.Palette.anticipationAmber)
            }

            if let doubanFeedback {
                Text(doubanFeedback)
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(doubanFeedbackIsError ? Color.red : Color.secondary)
            }
        } header: {
            Text(ScenaLocalized.settingsRatingsDoubanSection)
        } footer: {
            Text(ScenaLocalized.settingsRatingsDoubanFooter)
                .font(.system(size: ScenaTokens.FontSize.caption))
                .foregroundStyle(.secondary)
        }
        .onAppear {
            doubanEndpointDraft = app.doubanEndpointURLString
        }
    }

    private var tmdbSection: some View {
        Section {
            LabeledContent(ScenaLocalized.settingsTMDbKeyLabel) {
                HStack(spacing: ScenaTokens.Space.sm) {
                    SecureField("", text: $apiKeyDraft, prompt: Text(ScenaLocalized.settingsTMDbKeyPlaceholder))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveKey() }
                    Button(ScenaLocalized.settingsTMDbSaveKey) {
                        saveKey()
                    }
                    .controlSize(.small)
                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if isKeyConfigured {
                        Button(ScenaLocalized.settingsTMDbRemoveKey, role: .destructive) {
                            removeKey()
                        }
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: ScenaTokens.Space.sm) {
                Circle()
                    .fill(statusColor)
                    .frame(width: ScenaTokens.Space.sm, height: ScenaTokens.Space.sm)
                    .accessibilityHidden(true)
                Text(statusText)
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(.secondary)
                Spacer()
                if let feedbackMessage {
                    Text(feedbackMessage)
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(feedbackIsError ? Color.red : Color.secondary)
                }
            }

            Picker(
                ScenaLocalized.settingsTMDbLanguage,
                selection: Binding(
                    get: { store.tmdbLanguageCode ?? "auto" },
                    set: { store.tmdbLanguageCode = $0 == "auto" ? nil : $0 }
                )
            ) {
                Text(ScenaLocalized.settingsTMDbLanguageAuto).tag("auto")
                Text("English (en-US)").tag(TMDbLanguage.enUS.rawValue)
                Text("简体中文 (zh-CN)").tag(TMDbLanguage.zhCN.rawValue)
            }

            HStack {
                Text(ScenaLocalized.settingsTMDbCacheSize(formattedCacheSize))
                    .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(ScenaLocalized.settingsTMDbPurgeCache) {
                    purgeCache()
                }
                .controlSize(.small)
                .disabled(cacheBytes == 0)
            }
        } header: {
            Text(ScenaLocalized.settingsTMDbSection)
        } footer: {
            Text(ScenaLocalized.settingsTMDbFooter)
                .font(.system(size: ScenaTokens.FontSize.caption))
                .foregroundStyle(.secondary)
        }
        .onAppear {
            cacheBytes = store.tmdbCacheSizeBytes()
        }
        .onChange(of: store.tmdbRevision) { _, _ in
            cacheBytes = store.tmdbCacheSizeBytes()
        }
    }

    private var imdbStatusColor: Color {
        app.imdbDatabaseStatus?.exists == true ? .green : .secondary
    }

    private var imdbStatusLabel: String {
        if let st = app.imdbDatabaseStatus, st.exists {
            return ScenaLocalized.settingsRatingsIMDbStatusReady(st.rowCount)
        }
        return ScenaLocalized.settingsRatingsIMDbStatusMissing
    }

    private var isKeyConfigured: Bool {
        _ = store.tmdbRevision
        return store.tmdbClientStatus != .disabled
    }

    private var statusColor: Color {
        _ = store.tmdbRevision
        switch store.tmdbClientStatus {
        case .disabled: return .secondary
        case .configured: return .green
        case .invalidKey, .error: return .red
        case .rateLimited: return .orange
        }
    }

    private var statusText: String {
        _ = store.tmdbRevision
        switch store.tmdbClientStatus {
        case .disabled: return ScenaLocalized.settingsTMDbStatusDisabled
        case .configured: return ScenaLocalized.settingsTMDbStatusConfigured
        case .invalidKey: return ScenaLocalized.settingsTMDbStatusInvalid
        case .rateLimited: return ScenaLocalized.settingsTMDbStatusRateLimited
        case .error(let msg): return msg
        }
    }

    private var formattedCacheSize: String {
        ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)
    }

    private func saveDoubanEndpoint() {
        if app.saveDoubanEndpoint(doubanEndpointDraft) {
            doubanFeedbackIsError = false
            doubanFeedback = nil
        } else {
            doubanFeedbackIsError = true
            doubanFeedback = ScenaLocalized.settingsRatingsDoubanEndpointInvalid
        }
    }

    private func saveDoubanToken() {
        let draft = doubanTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        do {
            try app.saveDoubanToken(draft)
            doubanTokenDraft = ""
            doubanFeedbackIsError = false
            doubanFeedback = ScenaLocalized.settingsRatingsDoubanTokenSaved
        } catch {
            doubanFeedbackIsError = true
            doubanFeedback = error.localizedDescription
        }
    }

    private func removeDoubanToken() {
        do {
            try app.deleteDoubanToken()
            doubanTokenDraft = ""
            doubanFeedbackIsError = false
            doubanFeedback = ScenaLocalized.settingsRatingsDoubanTokenRemoved
        } catch {
            doubanFeedbackIsError = true
            doubanFeedback = error.localizedDescription
        }
    }

    private func saveKey() {
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        do {
            try store.saveTMDbAPIKey(draft)
            apiKeyDraft = ""
            feedbackIsError = false
            feedbackMessage = ScenaLocalized.settingsTMDbKeySaved
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func removeKey() {
        do {
            try store.deleteTMDbAPIKey()
            apiKeyDraft = ""
            feedbackIsError = false
            feedbackMessage = ScenaLocalized.settingsTMDbKeyRemoved
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }

    private func purgeCache() {
        do {
            try store.purgeTMDbCache()
            cacheBytes = store.tmdbCacheSizeBytes()
            feedbackIsError = false
            feedbackMessage = ScenaLocalized.settingsTMDbCachePurged
        } catch {
            feedbackIsError = true
            feedbackMessage = error.localizedDescription
        }
    }
}
