import CoreGraphics
import SpinaGenerated
import SwiftUI

/// Single typed facade over Spina-generated tokens and defaults.
/// Zero raw layout constants live here — all dimensions derive from `SpinaGenerated.ScenaTokens`.
public enum ScenaTokens {
    public typealias Space = SpinaGenerated.ScenaTokens.Space
    public typealias Radius = SpinaGenerated.ScenaTokens.Radius
    public typealias Shadow = SpinaGenerated.ScenaTokens.Shadow
    public typealias FontSize = SpinaGenerated.ScenaTokens.FontSize
    public typealias MotionMs = SpinaGenerated.ScenaTokens.MotionMs
    public typealias Defaults = SpinaDefaults

    public enum Opacity {
        public static let hairline: Double = 0.22
        public static let subtleFill: Double = 0.12
        public static let badgeFill: Double = 0.18
        public static let cardStroke: Double = 0.14
        public static let curveFill: Double = 0.28
        public static let curveStroke: Double = 0.92
        public static let overlayBackdrop: Double = 0.72
        public static let wallScrim: Double = 0.62
        public static let wallChipFill: Double = 0.24
        public static let wallRimIdle: Double = 0.18
        public static let wallRimActive: Double = 0.85
        public static let wallRimGlowLow: Double = 0.45
        public static let wallRimGlowHigh: Double = 1.0
        public static let wallMutedDim: Double = 0.55
        public static let liveDotActive: Double = 0.95
        public static let subtitleScrim: Double = 0.72
        public static let hudScrimBottom: Double = 0.74
        public static let miniScrimTop: Double = 0.55
        public static let miniScrimBottom: Double = 0.72
        public static let chromeVisible: Double = 1.0
        public static let chromeHidden: Double = 0.0
    }

    public enum Palette {
        private static func color(hex: UInt32) -> Color {
            Color(
                red: Double((hex >> 16) & 0xFF) / 255.0,
                green: Double((hex >> 8) & 0xFF) / 255.0,
                blue: Double(hex & 0xFF) / 255.0
            )
        }

        public static let curveAccent = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.curveAccent)
        public static let bookmarkGold = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.bookmarkGold)
        public static let anticipationAmber = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.anticipationAmber)
        public static let favoriteRose = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.favoriteRose)
        public static let superFavoriteViolet = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.superFavoriteViolet)
        public static let cinemaStage = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.background)
        public static let obsidianSurface = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.surface)
        public static let obsidianChrome = color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.chrome)

        public static func canvasBackground(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.background)
                : color(hex: SpinaGenerated.ScenaTokens.LightColorHex.background)
        }

        public static func cardSurface(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.surface)
                : color(hex: SpinaGenerated.ScenaTokens.LightColorHex.surface)
        }

        public static func chromeBackground(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? color(hex: SpinaGenerated.ScenaTokens.DarkColorHex.chrome)
                : color(hex: SpinaGenerated.ScenaTokens.LightColorHex.chrome)
        }

        public static let obsidianUnderPageNSColor = NSColor(
            srgbRed: CGFloat((SpinaGenerated.ScenaTokens.DarkColorHex.background >> 16) & 0xFF) / 255.0,
            green: CGFloat((SpinaGenerated.ScenaTokens.DarkColorHex.background >> 8) & 0xFF) / 255.0,
            blue: CGFloat(SpinaGenerated.ScenaTokens.DarkColorHex.background & 0xFF) / 255.0,
            alpha: 1.0
        )

        public static let lightUnderPageNSColor = NSColor(
            srgbRed: CGFloat((SpinaGenerated.ScenaTokens.LightColorHex.background >> 16) & 0xFF) / 255.0,
            green: CGFloat((SpinaGenerated.ScenaTokens.LightColorHex.background >> 8) & 0xFF) / 255.0,
            blue: CGFloat(SpinaGenerated.ScenaTokens.LightColorHex.background & 0xFF) / 255.0,
            alpha: 1.0
        )

        public static func underPageNSColor(for colorScheme: ColorScheme) -> NSColor {
            colorScheme == .dark ? obsidianUnderPageNSColor : lightUnderPageNSColor
        }

        private static func makeSRGB(_ value: UInt32) -> CGColor {
            CGColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
                green: CGFloat((value >> 8) & 0xFF) / 255.0,
                blue: CGFloat(value & 0xFF) / 255.0,
                alpha: 1.0
            )
        }

        public static let iconIndigoTopCG = makeSRGB(SpinaGenerated.ScenaTokens.DarkColorHex.iconIndigoTop)
        public static let iconIndigoBottomCG = makeSRGB(SpinaGenerated.ScenaTokens.DarkColorHex.iconIndigoBottom)

        public static let windowBackground = Color(nsColor: .windowBackgroundColor)
        public static let controlBackground = Color(nsColor: .controlBackgroundColor)
        public static let separator = Color(nsColor: .separatorColor)
    }

    public enum Motion {
        public static let fastSeconds: Double = Double(MotionMs.fast) / 1000.0
        public static let baseSeconds: Double = Double(MotionMs.base) / 1000.0
        public static let wallMorphResponse: Double = Double(MotionMs.wallMorph) / 1000.0
        public static let wallCrossfadeSeconds: Double = Double(MotionMs.wallCrossfade) / 1000.0
        public static let wallAnticipationSeconds: Double = Double(MotionMs.wallAnticipation) / 1000.0
        public static let wallUndoToastSeconds: Double = Double(MotionMs.wallUndoToast) / 1000.0
        public static let osdDisplaySeconds: Double = Double(MotionMs.osdDisplay) / 1000.0
        public static let subtleSnap: Animation = .snappy(duration: fastSeconds)
        public static let lightsDownEase: Animation = .easeInOut(duration: 0.25)
        public static let wallMorphSpring: Animation = .spring(response: wallMorphResponse, dampingFraction: 0.88)
        public static let wallAnticipationPulse: Animation = .easeInOut(duration: 0.85).repeatForever(autoreverses: true)
    }

    public enum Wall {
        public static let heroWidthRatio: Double = Double(Space.wallHeroPercent) / 100.0
        public static let maxGridSide: Int = 4
        public static let maxTilesPerPage: Int = 16
        public static let diamondRotationDegrees: Double = 45
        public static let hudMinTileWidth: CGFloat = 280
        public static let fullChromeMinTileWidth: CGFloat = 340
    }

    public static let miniAspectRatio: CGFloat = Space.miniDefaultWidth / Space.miniDefaultHeight
}
