import ScenaDesignSystem
import ScenaPluginSDK
import SwiftUI
import WebChannelCore

private struct ChannelIconOption: Identifiable {
    let symbol: String
    let label: String
    var id: String { symbol }
}

private let channelIconOptions: [ChannelIconOption] = [
    ChannelIconOption(symbol: "play.tv", label: "TV Play"),
    ChannelIconOption(symbol: "film", label: "Film"),
    ChannelIconOption(symbol: "tv", label: "Television"),
    ChannelIconOption(symbol: "play.rectangle.fill", label: "Video Frame"),
    ChannelIconOption(symbol: "music.note.list", label: "Music Video"),
    ChannelIconOption(symbol: "headphones", label: "Audio"),
    ChannelIconOption(symbol: "waveform", label: "Waveform"),
    ChannelIconOption(symbol: "mic", label: "Podcast"),
    ChannelIconOption(symbol: "radio", label: "Radio"),
    ChannelIconOption(symbol: "sparkles.tv", label: "Featured TV"),
    ChannelIconOption(symbol: "4k.tv", label: "4K TV"),
    ChannelIconOption(symbol: "globe", label: "Web Globe"),
    ChannelIconOption(symbol: "dot.radiowaves.left.and.right", label: "Live Broadcast"),
    ChannelIconOption(symbol: "flame.fill", label: "Trending"),
    ChannelIconOption(symbol: "sportscourt.fill", label: "Sports"),
    ChannelIconOption(symbol: "play.square.stack", label: "Playlist")
]

public struct AddWebChannelSheet: View {
    @Bindable var app: AppModel
    let onAdded: (DiscoveredWebChannel) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var serviceName = ""
    @State private var homeURL = ""
    @State private var selectedIcon = WebChannelDescriptor.defaultSystemImage
    @State private var showAdvanced = false
    @State private var allowedHostsCSV = ""
    @State private var authHostsCSV = ""
    @State private var historyPatternsCSV = ""
    @State private var summary = ""
    @State private var isSecret = false
    @State private var submitError: String?
    @FocusState private var isNameFocused: Bool

    public init(app: AppModel, onAdded: @escaping (DiscoveredWebChannel) -> Void) {
        self.app = app
        self.onAdded = onAdded
    }

    private var trimmedName: String {
        serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedURL: String {
        homeURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isURLValid: Bool {
        WebChannelNavigationPolicy.validatedHTTPSURL(trimmedURL) != nil
    }

    private var inlineValidationError: String? {
        if let submitError, !submitError.isEmpty {
            return submitError
        }
        if !trimmedURL.isEmpty && !isURLValid {
            return ScenaLocalized.pluginsAddChannelURLError
        }
        return nil
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && isURLValid
    }

    private var hasDraft: Bool {
        !trimmedName.isEmpty
            || !trimmedURL.isEmpty
            || selectedIcon != WebChannelDescriptor.defaultSystemImage
            || !allowedHostsCSV.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !authHostsCSV.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !historyPatternsCSV.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || isSecret
    }

    public var body: some View {
        VStack(spacing: ScenaTokens.Space.none) {
            HStack {
                Text(ScenaLocalized.pluginsAddChannelTitle)
                    .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, ScenaTokens.Space.lg)
            .padding(.vertical, ScenaTokens.Space.md)

            Form {
                Section {
                    TextField(
                        ScenaLocalized.pluginsAddChannelName,
                        text: $serviceName,
                        prompt: Text(ScenaLocalized.pluginsAddChannelNamePlaceholder)
                    )
                    .focused($isNameFocused)

                    TextField(
                        ScenaLocalized.pluginsAddChannelURL,
                        text: $homeURL,
                        prompt: Text(ScenaLocalized.pluginsAddChannelURLPlaceholder)
                    )
                    .font(.system(size: ScenaTokens.FontSize.body))

                    HStack(spacing: ScenaTokens.Space.sm) {
                        ChannelIconBadge.settings(
                            systemImage: selectedIcon
                        )
                        .foregroundStyle(.secondary)

                        Text(ScenaLocalized.pluginsAddChannelURLHint)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Toggle(ScenaLocalized.pluginsAddChannelSecret, isOn: $isSecret)
                        .toggleStyle(.checkbox)
                }

                Section(ScenaLocalized.pluginsAddChannelIcon) {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: ScenaTokens.Space.sm),
                            count: 6
                        ),
                        spacing: ScenaTokens.Space.sm
                    ) {
                        ForEach(channelIconOptions) { option in
                            let isSelected = selectedIcon == option.symbol
                            Button {
                                selectedIcon = option.symbol
                            } label: {
                                Image(systemName: option.symbol)
                                    .font(.system(size: ScenaTokens.FontSize.headline))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity, minHeight: ScenaTokens.Space.controlMd)
                                    .background(
                                        isSelected
                                            ? Color.accentColor.opacity(ScenaTokens.Opacity.badgeFill)
                                            : Color.primary.opacity(ScenaTokens.Opacity.subtleFill),
                                        in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm)
                                            .strokeBorder(
                                                isSelected
                                                    ? Color.accentColor
                                                    : Color.primary.opacity(ScenaTokens.Opacity.cardStroke),
                                                lineWidth: ScenaTokens.Space.strokeThin
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: ScenaTokens.Radius.sm))
                            }
                            .buttonStyle(.plain)
                            .help(option.label)
                            .accessibilityLabel(option.label)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, ScenaTokens.Space.xs)
                }

                Section {
                    DisclosureGroup(ScenaLocalized.pluginsAddChannelAdvanced, isExpanded: $showAdvanced) {
                        TextField(
                            ScenaLocalized.pluginsAddChannelAllowedHosts,
                            text: $allowedHostsCSV,
                            prompt: Text(ScenaLocalized.pluginsAddChannelAllowedHostsPlaceholder)
                        )
                        TextField(
                            ScenaLocalized.pluginsAddChannelAuthHosts,
                            text: $authHostsCSV,
                            prompt: Text(ScenaLocalized.pluginsAddChannelAuthHostsPlaceholder)
                        )
                        TextField(
                            ScenaLocalized.pluginsAddChannelHistoryPatterns,
                            text: $historyPatternsCSV,
                            prompt: Text(ScenaLocalized.pluginsAddChannelHistoryPatternsPlaceholder)
                        )
                        TextField(
                            ScenaLocalized.pluginsAddChannelSummary,
                            text: $summary,
                            prompt: Text(ScenaLocalized.pluginsAddChannelSummaryPlaceholder)
                        )
                    }
                }

                if let errorMessage = inlineValidationError {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: ScenaTokens.FontSize.footnote))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: ScenaTokens.Space.sm) {
                Spacer()
                Button(ScenaLocalized.openURLCancel) {
                    app.addWebChannelSheetHasDraft = false
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(ScenaLocalized.pluginsAddChannelSubmit) {
                    submit()
                }
                .adaptiveGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, ScenaTokens.Space.lg)
            .padding(.vertical, ScenaTokens.Space.md)
        }
        .frame(
            minWidth: ScenaTokens.Space.addChannelSheetWidth,
            idealWidth: ScenaTokens.Space.addChannelSheetWidth,
            minHeight: ScenaTokens.Space.addChannelSheetHeight,
            idealHeight: ScenaTokens.Space.addChannelSheetHeight
        )
        .onAppear {
            isNameFocused = true
            app.addWebChannelSheetHasDraft = hasDraft
        }
        .onDisappear {
            app.addWebChannelSheetHasDraft = false
        }
        .onChange(of: hasDraft) { _, isDirty in
            app.addWebChannelSheetHasDraft = isDirty
        }
        .onChange(of: serviceName) { _, _ in
            submitError = nil
        }
        .onChange(of: homeURL) { _, _ in
            submitError = nil
        }
    }

    private func submit() {
        submitError = nil
        guard !trimmedName.isEmpty else {
            submitError = ScenaLocalized.pluginsAddChannelNameError
            return
        }
        guard isURLValid else {
            submitError = ScenaLocalized.pluginsAddChannelURLError
            return
        }
        do {
            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let channel = try app.addExternalWebChannel(
                name: trimmedName,
                homeURL: trimmedURL,
                systemImage: selectedIcon,
                allowedHosts: Self.splitCSV(allowedHostsCSV),
                authHosts: Self.splitCSV(authHostsCSV),
                historyPatterns: Self.splitCSV(historyPatternsCSV),
                summary: trimmedSummary.isEmpty ? nil : trimmedSummary,
                isSecret: isSecret
            )
            onAdded(channel)
            app.addWebChannelSheetHasDraft = false
            dismiss()
        } catch {
            submitError = error.localizedDescription
        }
    }

    private static func splitCSV(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
