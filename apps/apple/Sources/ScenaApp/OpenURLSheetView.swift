import SwiftUI
import ScenaDesignSystem
import ScenaPluginSDK

public struct OpenURLSheetView: View {
    @Bindable var app: AppModel
    @State private var urlText: String = ""
    @FocusState private var isURLFieldFocused: Bool

    public init(app: AppModel) {
        self.app = app
    }

    private var trimmedInput: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedInput.isEmpty && !app.isResolvingURL
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ScenaTokens.Space.base) {
            VStack(alignment: .leading, spacing: ScenaTokens.Space.xs) {
                Text(ScenaLocalized.openURLTitle)
                    .font(.system(size: ScenaTokens.FontSize.title, weight: .semibold))

                if let resolver = app.activeURLResolverPlugin {
                    Label("Resolved via \(resolver.manifest.name)", systemImage: "link.badge.plus")
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, ScenaTokens.Space.badgePadH)
                        .padding(.vertical, ScenaTokens.Space.badgePadV)
                        .background(
                            Color.accentColor.opacity(ScenaTokens.Opacity.badgeFill),
                            in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                        )
                } else {
                    Label(ScenaLocalized.openURLDirectStream, systemImage: "globe")
                        .font(.system(size: ScenaTokens.FontSize.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, ScenaTokens.Space.badgePadH)
                        .padding(.vertical, ScenaTokens.Space.badgePadV)
                        .background(
                            Color.primary.opacity(ScenaTokens.Opacity.subtleFill),
                            in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
                        )
                }
            }

            TextField(ScenaLocalized.openURLPlaceholder, text: $urlText)
                .textFieldStyle(.roundedBorder)
                .focused($isURLFieldFocused)
                .disabled(app.isResolvingURL)
                .onSubmit {
                    if canSubmit {
                        app.submitOpenURL(trimmedInput)
                    }
                }
                .accessibilityLabel(ScenaLocalized.openURLTitle)

            if app.isResolvingURL {
                HStack(spacing: ScenaTokens.Space.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(ScenaLocalized.openURLResolving)
                        .font(.system(size: ScenaTokens.FontSize.footnote))
                        .foregroundStyle(.secondary)
                }
            } else if let error = app.openURLError, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: ScenaTokens.FontSize.footnote))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: ScenaTokens.Space.none)

            HStack(spacing: ScenaTokens.Space.sm) {
                Spacer()
                Button(ScenaLocalized.openURLCancel) {
                    app.cancelOpenURLResolution()
                }
                .keyboardShortcut(.cancelAction)

                Button(ScenaLocalized.openURLOpen) {
                    app.submitOpenURL(trimmedInput)
                }
                .adaptiveGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(ScenaTokens.Space.lg)
        .frame(
            minWidth: ScenaTokens.Space.openURLSheetWidth,
            idealWidth: ScenaTokens.Space.openURLSheetWidth,
            minHeight: ScenaTokens.Space.openURLSheetHeight,
            idealHeight: ScenaTokens.Space.openURLSheetHeight
        )
        .onAppear {
            urlText = app.openURLDraft
            isURLFieldFocused = true
        }
        .onChange(of: urlText) { _, newValue in
            app.openURLDraft = newValue
            if app.openURLError != nil {
                app.openURLError = nil
            }
        }
    }
}
