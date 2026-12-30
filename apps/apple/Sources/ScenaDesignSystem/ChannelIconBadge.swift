import AppKit
import SwiftUI

/// Renders streaming channel icons as native SF Symbol–style monochrome vector glyphs
/// (naked in Sidebar & Settings; centered inside a refined neutral plate on History cards).
public struct ChannelIconBadge: View {
    public let symbol: ChannelSVGDocument?
    public let image: NSImage?
    public let isFullBleed: Bool
    public let aspectRatio: CGFloat
    public let systemImage: String
    public let size: CGFloat
    public let symbolCanvasSize: CGFloat
    public let cornerRadius: CGFloat
    public let symbolPointSize: CGFloat
    public let isNakedMonochrome: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(
        symbol: ChannelSVGDocument? = nil,
        image: NSImage? = nil,
        isFullBleed: Bool = false,
        aspectRatio: CGFloat = 1.0,
        systemImage: String,
        size: CGFloat,
        symbolCanvasSize: CGFloat? = nil,
        cornerRadius: CGFloat,
        symbolPointSize: CGFloat? = nil,
        isNakedMonochrome: Bool = false
    ) {
        self.symbol = symbol
        self.image = image
        self.isFullBleed = isFullBleed
        self.aspectRatio = aspectRatio > 0 ? aspectRatio : 1.0
        self.systemImage = systemImage
        self.size = size
        self.cornerRadius = cornerRadius
        self.isNakedMonochrome = isNakedMonochrome
        if let symbolCanvasSize {
            self.symbolCanvasSize = symbolCanvasSize
        } else if size <= ScenaTokens.Space.channelBadgeSidebar + 1 {
            self.symbolCanvasSize = ScenaTokens.Space.channelSymbolSidebar
        } else if size <= ScenaTokens.Space.channelBadgeSettings + 1 {
            self.symbolCanvasSize = ScenaTokens.Space.channelSymbolSettings
        } else {
            self.symbolCanvasSize = ScenaTokens.Space.channelSymbolHistory
        }
        if let symbolPointSize {
            self.symbolPointSize = symbolPointSize
        } else if size <= ScenaTokens.Space.channelBadgeSidebar + 1 {
            self.symbolPointSize = ScenaTokens.FontSize.body
        } else if size <= ScenaTokens.Space.channelBadgeSettings + 1 {
            self.symbolPointSize = ScenaTokens.FontSize.headline
        } else {
            self.symbolPointSize = ScenaTokens.FontSize.title
        }
    }

    public static func sidebar(
        symbol: ChannelSVGDocument? = nil,
        image: NSImage? = nil,
        isFullBleed: Bool = false,
        aspectRatio: CGFloat = 1.0,
        systemImage: String
    ) -> ChannelIconBadge {
        ChannelIconBadge(
            symbol: symbol,
            image: image,
            isFullBleed: isFullBleed,
            aspectRatio: aspectRatio,
            systemImage: systemImage.isEmpty ? "globe" : systemImage,
            size: ScenaTokens.Space.channelBadgeSidebar,
            symbolCanvasSize: ScenaTokens.Space.channelSymbolSidebar,
            cornerRadius: ScenaTokens.Radius.channelBadgeSidebar,
            symbolPointSize: ScenaTokens.FontSize.body,
            isNakedMonochrome: true
        )
    }

    public static func settings(
        symbol: ChannelSVGDocument? = nil,
        image: NSImage? = nil,
        isFullBleed: Bool = false,
        aspectRatio: CGFloat = 1.0,
        systemImage: String
    ) -> ChannelIconBadge {
        ChannelIconBadge(
            symbol: symbol,
            image: image,
            isFullBleed: isFullBleed,
            aspectRatio: aspectRatio,
            systemImage: systemImage.isEmpty ? "globe" : systemImage,
            size: ScenaTokens.Space.channelBadgeSettings,
            symbolCanvasSize: ScenaTokens.Space.channelSymbolSettings,
            cornerRadius: ScenaTokens.Radius.channelBadgeSettings,
            symbolPointSize: ScenaTokens.FontSize.headline,
            isNakedMonochrome: true
        )
    }

    public static func history(
        symbol: ChannelSVGDocument? = nil,
        image: NSImage? = nil,
        isFullBleed: Bool = false,
        aspectRatio: CGFloat = 1.0,
        systemImage: String
    ) -> ChannelIconBadge {
        ChannelIconBadge(
            symbol: symbol,
            image: image,
            isFullBleed: isFullBleed,
            aspectRatio: aspectRatio,
            systemImage: systemImage.isEmpty ? "globe" : systemImage,
            size: ScenaTokens.Space.channelBadgeHistory,
            symbolCanvasSize: ScenaTokens.Space.channelSymbolHistory,
            cornerRadius: ScenaTokens.Radius.channelBadgeHistory,
            symbolPointSize: ScenaTokens.FontSize.title,
            isNakedMonochrome: false
        )
    }

    private var squircle: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var hairlineColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.primary.opacity(0.08)
    }

    private var plateColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.07)
            : Color.primary.opacity(0.06)
    }

    private var transparentPlateColor: Color {
        colorScheme == .dark
            ? Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
            : Color.white
    }

    private var safeZoneDimensions: CGSize {
        if aspectRatio > 1.25 {
            let maxW = size * 0.78
            return CGSize(width: maxW, height: min(size * 0.70, maxW / aspectRatio))
        } else if aspectRatio < 0.75 {
            let maxH = size * 0.72
            return CGSize(width: min(size * 0.70, maxH * aspectRatio), height: maxH)
        } else {
            let box = size * 0.70
            return CGSize(width: box, height: box)
        }
    }

    public var body: some View {
        if isNakedMonochrome {
            nakedBody
        } else {
            platedBody
        }
    }

    private var nakedBody: some View {
        Group {
            if let symbol {
                ChannelSymbolView(document: symbol)
                    .frame(width: symbolCanvasSize, height: symbolCanvasSize)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: symbolPointSize, weight: .medium))
                    .frame(width: symbolCanvasSize, height: symbolCanvasSize)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var platedBody: some View {
        ZStack {
            if let symbol {
                squircle
                    .fill(plateColor)
                ChannelSymbolView(document: symbol)
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.90) : Color.primary.opacity(0.84))
                    .frame(width: symbolCanvasSize, height: symbolCanvasSize)
            } else if let image {
                if isFullBleed {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(squircle)
                } else {
                    let target = safeZoneDimensions
                    squircle
                        .fill(transparentPlateColor)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: target.width, height: target.height)
                }
            } else {
                squircle
                    .fill(plateColor)
                Image(systemName: systemImage)
                    .font(.system(size: symbolPointSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(squircle)
        .overlay(
            squircle
                .strokeBorder(hairlineColor, lineWidth: ScenaTokens.Space.strokeHairline)
        )
        .accessibilityHidden(true)
    }
}
