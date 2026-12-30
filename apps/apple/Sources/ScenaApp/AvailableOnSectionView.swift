import RatingsCore
import ScenaDesignSystem
import SwiftUI

struct AvailableOnSectionView: View {
    @Bindable var app: AppModel

    var body: some View {
        if let result = app.activeWebChannelAvailability {
            Section(ScenaLocalized.availabilitySectionTitle) {
                if result.providers.isEmpty {
                    Text(
                        app.isTMDbConfigured
                            ? ScenaLocalized.availabilityEmptyNoneFound
                            : ScenaLocalized.availabilityEmptyNoTMDbKey
                    )
                    .font(.system(size: ScenaTokens.FontSize.caption))
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(result.providers) { provider in
                        providerRow(provider)
                    }
                    if let attribution = result.attribution, !attribution.isEmpty {
                        HStack(spacing: ScenaTokens.Space.xs) {
                            Text(ScenaLocalized.availabilityAttributionTMDB)
                            Spacer()
                            Text(ScenaLocalized.availabilityRegion(result.regionCode))
                        }
                        .font(.system(size: ScenaTokens.FontSize.caption))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func providerRow(_ provider: WatchAvailabilityProvider) -> some View {
        let opensInScena = provider.offerKind == .local
            || (provider.scenaChannelPluginID.map { app.pluginManager.isEnabled($0) && app.isChannelVisible($0) } ?? false)
        return Button {
            app.openAvailabilityProvider(provider)
        } label: {
            HStack(spacing: ScenaTokens.Space.sm) {
                providerIcon(provider)
                    .frame(width: ScenaTokens.Space.faviconSize, height: ScenaTokens.Space.faviconSize)
                VStack(alignment: .leading, spacing: ScenaTokens.Space.none) {
                    Text(provider.name)
                        .font(.system(size: ScenaTokens.FontSize.footnote, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if opensInScena {
                        Text(provider.offerKind == .local ? ScenaLocalized.availabilityOfferLocal : ScenaLocalized.availabilityOpenInScena)
                            .font(.system(size: ScenaTokens.FontSize.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: ScenaTokens.Space.xs)
                Text(offerLabel(provider.offerKind))
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, ScenaTokens.Space.badgePadH)
                    .padding(.vertical, ScenaTokens.Space.badgePadV)
                    .background(Color.primary.opacity(ScenaTokens.Opacity.subtleFill), in: Capsule())
                Image(systemName: opensInScena ? "chevron.right" : "arrow.up.right")
                    .font(.system(size: ScenaTokens.FontSize.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .help(opensInScena ? ScenaLocalized.availabilityOpenInScena : ScenaLocalized.availabilityOpenInBrowser)
        .accessibilityLabel("\(provider.name), \(offerLabel(provider.offerKind))")
    }

    @ViewBuilder
    private func providerIcon(_ provider: WatchAvailabilityProvider) -> some View {
        if provider.offerKind == .local {
            Image(systemName: "internaldrive")
                .font(.system(size: ScenaTokens.FontSize.footnote, weight: .semibold))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        } else if let key = provider.symbolKey,
                  let image = ChannelSymbolLoader.shared.templateImage(named: key, side: ScenaTokens.Space.faviconSize) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "play.tv")
                .font(.system(size: ScenaTokens.FontSize.footnote))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private func offerLabel(_ kind: WatchOfferKind) -> String {
        switch kind {
        case .local: return ScenaLocalized.availabilityOfferLocal
        case .subscription: return ScenaLocalized.availabilityOfferSubscription
        case .free: return ScenaLocalized.availabilityOfferFree
        case .rent: return ScenaLocalized.availabilityOfferRent
        case .buy: return ScenaLocalized.availabilityOfferBuy
        }
    }
}
