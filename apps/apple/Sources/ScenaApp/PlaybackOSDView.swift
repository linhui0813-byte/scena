import Foundation
import ScenaDesignSystem
import SwiftUI

public struct PlaybackOSDMessage: Equatable, Sendable {
    public let id: UUID
    public let systemImage: String
    public let text: String

    public init(id: UUID = UUID(), systemImage: String, text: String) {
        self.id = id
        self.systemImage = systemImage
        self.text = text
    }
}

/// Centered transient feedback pill for playback keyboard shortcuts and subtitle changes.
public struct PlaybackOSDView: View {
    let message: PlaybackOSDMessage?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(message: PlaybackOSDMessage?) {
        self.message = message
    }

    public var body: some View {
        Group {
            if let message {
                HStack(spacing: ScenaTokens.Space.sm) {
                    Image(systemName: message.systemImage)
                        .font(.system(size: ScenaTokens.FontSize.headline, weight: .semibold))
                        .frame(width: ScenaTokens.Space.osdIconSize, height: ScenaTokens.Space.osdIconSize)
                        .accessibilityHidden(true)

                    Text(message.text)
                        .font(.system(size: ScenaTokens.FontSize.osd, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, ScenaTokens.Space.osdPadH)
                .padding(.vertical, ScenaTokens.Space.osdPadV)
                .adaptiveGlass(in: Capsule())
                .shadow(radius: ScenaTokens.Shadow.md)
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                .accessibilityLabel(message.text)
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : ScenaTokens.Motion.subtleSnap, value: message?.id)
    }
}
