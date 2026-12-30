import AppKit
import SwiftUI

public struct RatingPillItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let badgeText: String
    public let votesText: String?
    public let url: URL?
    public let isFallback: Bool
    public let accessibilityText: String
    public let symbolKey: String?

    public init(
        id: String,
        badgeText: String,
        votesText: String? = nil,
        url: URL? = nil,
        isFallback: Bool = false,
        accessibilityText: String? = nil,
        symbolKey: String? = nil
    ) {
        self.id = id
        self.badgeText = badgeText
        self.votesText = votesText
        self.url = RatingPillView.validatedRatingURL(url)
        self.isFallback = isFallback
        self.accessibilityText = accessibilityText ?? badgeText
        self.symbolKey = symbolKey
    }

    public var resolvedSymbolKey: String? {
        if let symbolKey, !symbolKey.isEmpty {
            return symbolKey
        }
        let lower = id.lowercased()
        if lower == "imdb" || lower.hasPrefix("imdb-") {
            return "imdb"
        }
        if lower == "douban" || lower.hasPrefix("douban-") {
            return "douban"
        }
        return nil
    }

    public static func formattedVotes(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return count.formatted()
    }
}

public enum RatingPillDisplayMode: Sendable, Equatable {
    case compact
    case full
}

/// Native macOS 26/27 Liquid Glass rating pill using plain value props and strict HTTPS link validation.
public struct RatingPillView: View {
    public let items: [RatingPillItem]
    public let mode: RatingPillDisplayMode
    public let onOpenURL: ((URL) -> Void)?

    public init(
        items: [RatingPillItem],
        mode: RatingPillDisplayMode = .full,
        onOpenURL: ((URL) -> Void)? = nil
    ) {
        self.items = items
        self.mode = mode
        self.onOpenURL = onOpenURL
    }

    public var body: some View {
        switch mode {
        case .compact:
            if let first = items.first(where: { !$0.isFallback }) ?? items.first {
                compactBadge(first)
            }
        case .full:
            fullPillRow
        }
    }

    private func compactBadge(_ item: RatingPillItem) -> some View {
        Text(item.badgeText)
            .font(.system(size: ScenaTokens.FontSize.wallMicro, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, ScenaTokens.Space.badgePadH)
            .padding(.vertical, ScenaTokens.Space.badgePadV)
            .background(
                Color.black.opacity(ScenaTokens.Opacity.overlayBackdrop),
                in: RoundedRectangle(cornerRadius: ScenaTokens.Radius.xs)
            )
            .accessibilityLabel(item.accessibilityText)
    }

    private var fullPillRow: some View {
        HStack(spacing: ScenaTokens.Space.sm) {
            ForEach(items) { item in
                ratingButton(item: item, showVotes: true)
                    .padding(.horizontal, ScenaTokens.Space.md)
                    .padding(.vertical, ScenaTokens.Space.xs)
                    .adaptiveGlass(in: Capsule(), interactive: item.url != nil)
            }
        }
    }

    @ViewBuilder
    private func ratingButton(item: RatingPillItem, showVotes: Bool) -> some View {
        if let safeURL = Self.validatedRatingURL(item.url) {
            Button {
                if let onOpenURL {
                    onOpenURL(safeURL)
                } else {
                    NSWorkspace.shared.open(safeURL)
                }
            } label: {
                ratingContent(item: item, showVotes: showVotes)
            }
            .buttonStyle(.plain)
            .help(safeURL.absoluteString)
            .accessibilityLabel(item.accessibilityText)
        } else {
            ratingContent(item: item, showVotes: showVotes)
                .accessibilityLabel(item.accessibilityText)
        }
    }

    private func ratingContent(item: RatingPillItem, showVotes: Bool) -> some View {
        HStack(spacing: ScenaTokens.Space.xs) {
            if mode == .full,
               let key = item.resolvedSymbolKey,
               let image = ChannelSymbolLoader.shared.templateImage(named: key, side: ScenaTokens.Space.faviconSize) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: ScenaTokens.Space.faviconSize, height: ScenaTokens.Space.faviconSize)
                    .foregroundStyle(item.isFallback ? Color.secondary : Color.primary)
                    .accessibilityHidden(true)
            }
            Text(item.badgeText)
                .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold).monospacedDigit())
                .foregroundStyle(item.isFallback ? Color.secondary : Color.primary)
                .lineLimit(1)
            if showVotes, let votes = item.votesText, !votes.isEmpty {
                Text("(\(votes))")
                    .font(.system(size: ScenaTokens.FontSize.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Double defense-in-depth HTTPS allowlist for IMDb and Douban click links.
    nonisolated public static func validatedRatingURL(_ raw: URL?) -> URL? {
        guard let raw,
              let components = URLComponents(url: raw, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              components.user == nil,
              components.password == nil else {
            return nil
        }
        let pathParts = components.path.split(separator: "/").map(String.init)
        switch host {
        case "www.imdb.com":
            guard pathParts.count >= 2, pathParts[0] == "title", isIMDbID(pathParts[1]) else { return nil }
            return raw
        case "movie.douban.com":
            guard pathParts.count >= 2, pathParts[0] == "subject", isDoubanID(pathParts[1]) else { return nil }
            return raw
        case "search.douban.com":
            guard components.path == "/movie/subject_search",
                  let q = components.queryItems?.first(where: { $0.name == "search_text" })?.value,
                  !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return raw
        default:
            return nil
        }
    }

    nonisolated private static func isIMDbID(_ token: String) -> Bool {
        let lower = token.lowercased()
        guard lower.hasPrefix("tt") else { return false }
        let digits = lower.dropFirst(2)
        return (5...12).contains(digits.count) && digits.allSatisfy({ $0 >= "0" && $0 <= "9" })
    }

    nonisolated private static func isDoubanID(_ token: String) -> Bool {
        (5...12).contains(token.count) && token.allSatisfy({ $0 >= "0" && $0 <= "9" })
    }
}
