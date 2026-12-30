import SpinaGenerated
import SwiftUI

/// Adaptive Liquid Glass wrapper honoring macOS 26+ availability and Reduce Transparency.
public struct AdaptiveGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let interactive: Bool

    public init(shape: S, interactive: Bool = false) {
        self.shape = shape
        self.interactive = interactive
    }

    public func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(ScenaTokens.Palette.controlBackground, in: shape)
                .overlay(shape.strokeBorder(ScenaTokens.Palette.separator, lineWidth: ScenaTokens.Space.strokeThin))
        } else if #available(macOS 26, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(
                        ScenaTokens.Palette.separator.opacity(ScenaTokens.Opacity.hairline),
                        lineWidth: ScenaTokens.Space.strokeHairline
                    )
                )
        }
    }
}

public extension View {
    /// Applies native Liquid Glass on macOS 26+ with `.ultraThinMaterial` and Reduce Transparency fallbacks.
    func adaptiveGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(AdaptiveGlassModifier(shape: shape, interactive: interactive))
    }

    /// Applies an adaptive glass button style on macOS 26+ with bordered fallback on macOS 15.
    @ViewBuilder
    func adaptiveGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }

    /// Applies soft top scroll-edge effect on macOS 26+ so content dissolves smoothly under glass toolbars.
    @ViewBuilder
    func softTopScrollEdge() -> some View {
        if #available(macOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}

/// Container that groups adjacent glass controls in a shared rendering pass on macOS 26+.
public struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    public init(spacing: CGFloat = ScenaTokens.Space.sm, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}
