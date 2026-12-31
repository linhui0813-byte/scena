import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Selectable tray icon playback animation styles. The app/Dock icon always remains static.
public enum TrayAnimationStyle: String, CaseIterable, Sendable, Codable {
    case buildEcho = "build_echo"
    case depthShimmer = "depth_shimmer"
    case off = "off"
}

/// Active icon animation category so bounded decorative pulses never impersonate sustained playback.
public enum IconMotionMode: String, Equatable, Sendable {
    case none
    case decorative
    case sustained
}

/// Pure, headlessly testable policy governing Scena Dock and menu bar icon animation.
public struct IconPresencePolicy: Equatable, Sendable {
    public static let frameCount: Int = 24
    public static let frameIntervalMilliseconds: Int = 80
    public static let stepDegrees: Double = 5.0

    public let isPlaying: Bool
    public let shouldAnimate: Bool
    public let allowsDecorativeMotion: Bool
    public let motionSuppressed: Bool
    public let frameCount: Int
    public let frameIntervalMilliseconds: Int

    public static func resolve(
        isPlaying: Bool,
        reduceMotion: Bool,
        lowPowerMode: Bool
    ) -> IconPresencePolicy {
        let motionSuppressed = reduceMotion || lowPowerMode
        let shouldAnimate = isPlaying && !motionSuppressed && frameCount > 0
        let allowsDecorativeMotion = !isPlaying && !motionSuppressed && frameCount > 0
        return IconPresencePolicy(
            isPlaying: isPlaying,
            shouldAnimate: shouldAnimate,
            allowsDecorativeMotion: allowsDecorativeMotion,
            motionSuppressed: motionSuppressed,
            frameCount: frameCount,
            frameIntervalMilliseconds: frameIntervalMilliseconds
        )
    }

    public static func aggregateIsPlaying(
        cinemaPlaying: Bool,
        tubeWallPlaying: Bool,
        webChannelPlaying: Bool
    ) -> Bool {
        cinemaPlaying || tubeWallPlaying || webChannelPlaying
    }

    public func nextFrameIndex(after current: Int) -> Int {
        guard shouldAnimate else { return 0 }
        return Self.advancingFrameIndex(after: current, frameCount: frameCount)
    }

    public static func advancingFrameIndex(after current: Int, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let next = current + 1
        return (current >= 0 && next < frameCount) ? next : 0
    }
}

/// Pure state machine driving bounded 24-frame decorative pulses and seamless promotion into sustained playback.
public struct IconPresenceMotionState: Equatable, Sendable {
    public private(set) var mode: IconMotionMode = .none
    public private(set) var frameIndex: Int = 0

    public var isAnimating: Bool { mode != .none }

    public init(mode: IconMotionMode = .none, frameIndex: Int = 0) {
        self.mode = mode
        self.frameIndex = frameIndex
    }

    /// Reconciles playback and motion gates without resetting `frameIndex` during `.decorative -> .sustained`.
    /// Returns `true` while the animation loop should run, or `false` to settle onto static frame `0`.
    @discardableResult
    public mutating func reconcile(policy: IconPresencePolicy) -> Bool {
        if policy.shouldAnimate {
            switch mode {
            case .sustained:
                return true
            case .decorative:
                // Seamless promotion: keep rolling from the active frame without jumping back to 0.
                mode = .sustained
                return true
            case .none:
                mode = .sustained
                frameIndex = 0
                return true
            }
        }

        if mode == .decorative && policy.allowsDecorativeMotion {
            return true
        }

        mode = .none
        frameIndex = 0
        return false
    }

    /// Starts one bounded 24-frame decorative roll (`1 -> ... -> 23 -> settle 0`) when idle and motion is allowed.
    @discardableResult
    public mutating func triggerDecorativePulse(policy: IconPresencePolicy) -> Bool {
        guard policy.allowsDecorativeMotion, mode == .none else { return false }
        mode = .decorative
        frameIndex = IconPresencePolicy.advancingFrameIndex(after: 0, frameCount: policy.frameCount)
        return true
    }

    /// Advances one frame tick. Returns `false` once a decorative pulse settles back onto frame `0`.
    @discardableResult
    public mutating func advanceTick(frameCount: Int = IconPresencePolicy.frameCount) -> Bool {
        guard mode != .none else {
            frameIndex = 0
            return false
        }
        let next = IconPresencePolicy.advancingFrameIndex(after: frameIndex, frameCount: frameCount)
        if mode == .decorative && next == 0 {
            mode = .none
            frameIndex = 0
            return false
        }
        frameIndex = next
        return true
    }

    public mutating func stop() {
        mode = .none
        frameIndex = 0
    }
}

/// Diagnostic snapshot emitted by `scena --icon-presence-check --json`.
public struct IconPresenceDiagnostics: Codable, Equatable, Sendable {
    public let spriteStripFound: Bool
    public let spriteStripPath: String?
    public let spriteStripWidth: Int
    public let spriteStripHeight: Int
    public let slicedFrameCount: Int
    public let expectedFrameCount: Int
    public let frameIntervalMilliseconds: Int
    public let dockFrameCount: Int
    public let dockCanvasPt: Double
    public let dockPixelWidth: Int
    public let dockPixelHeight: Int
    public let dockIdleMatchesFrameZero: Bool
    public let trayFrameCount: Int
    public let trayCanvasPt: Double
    public let trayPixelWidth: Int
    public let trayPixelHeight: Int
    public let trayIsTemplate: Bool
    public let trayIdleMatchesFrameZero: Bool
    public let reduceMotionActive: Bool
    public let lowPowerModeActive: Bool
    public let wouldAnimateWhenPlaying: Bool
    public let valid: Bool
}

/// Renders and caches the 24-frame Liquid Glass Ribbon tray animation templates (and legacy Dock tiles for diagnostics).
@MainActor
public final class ScenaIconRenderer {
    public static let spriteFileName = "ScenaReelFrames.png"
    public static let shimmerSpriteFileName = "ScenaTrayShimmerFrames.png"

    private static let dockBackingScale: CGFloat = 2
    // Exact macOS actool continuous-corner plate proportion measured from Scena.icns (100/1024 inset, 824/1024 plate).
    private static let dockPlateInsetRatio: CGFloat = 100.0 / 1024.0
    private static let dockSquircleCornerRatio: CGFloat = 185.0 / 824.0
    private static let dockOuterShadowOffsetY: CGFloat = -1.5
    private static let dockOuterShadowAlpha: CGFloat = 0.22
    private static let reelShadowOffsetY: CGFloat = -1.0
    private static let reelShadowAlpha: CGFloat = 0.12
    private static let trayBackingScale: CGFloat = 2
    // 1:1 draw scale keeps the pixel-snapped 18x18 4-bar S sharp at 36x36 Retina pixels with no cropping.
    private static let trayFrameDrawScale: CGFloat = 1.0

    private static let topIndigo = ScenaTokens.Palette.iconIndigoTopCG
    private static let bottomIndigo = ScenaTokens.Palette.iconIndigoBottomCG
    private static let pureWhite = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    private static let templateBlack = CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)

    public let resourcesURL: URL?
    private var lastStripFound = false
    private var lastStripWidth = 0
    private var lastStripHeight = 0
    private var dockFramesCache: [NSImage]?
    private var dockCGFramesCache: [CGImage]?
    private var trayFramesCache: [TrayAnimationStyle: [NSImage]] = [:]
    private var trayCGFramesCache: [TrayAnimationStyle: [CGImage]] = [:]
    private var staticTrayFallbackCache: NSImage?
    private var staticReelTrayCache: NSImage?

    public var hasLoadedFrames: Bool {
        dockFramesCache != nil || !trayFramesCache.isEmpty || !trayCGFramesCache.isEmpty
    }

    public var hasLoadedTrayFrames: Bool {
        !trayFramesCache.isEmpty || !trayCGFramesCache.isEmpty
    }

    public init(resourcesURL: URL? = ScenaIconRenderer.defaultResourcesURL()) {
        self.resourcesURL = resourcesURL
    }

    public static func defaultResourcesURL(
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        executableURL: URL? = Bundle.main.executableURL ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }
    ) -> URL? {
        let fm = FileManager.default
        if let bundleResourceURL,
           fm.fileExists(atPath: bundleResourceURL.appendingPathComponent(spriteFileName).path) {
            return bundleResourceURL
        }
        if let resolvedExec = executableURL?.resolvingSymlinksInPath() {
            let candidate = resolvedExec
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
            if fm.fileExists(atPath: candidate.appendingPathComponent(spriteFileName).path) {
                return candidate
            }
        }
        return bundleResourceURL
    }

    public var spriteStripURL: URL? {
        spriteStripURL(for: .buildEcho)
    }

    public func spriteStripURL(for style: TrayAnimationStyle) -> URL? {
        switch style {
        case .depthShimmer:
            return resourcesURL?.appendingPathComponent(Self.shimmerSpriteFileName)
        case .buildEcho, .off:
            return resourcesURL?.appendingPathComponent(Self.spriteFileName)
        }
    }

    /// Slices a horizontal sprite strip into `frameCount` equal-width `CGImage` frames.
    /// Returns an empty array if the strip cannot be evenly divided.
    public static func sliceFrames(
        from strip: CGImage,
        frameCount: Int = IconPresencePolicy.frameCount
    ) -> [CGImage] {
        guard frameCount > 0, strip.height > 0, strip.width >= frameCount, strip.width % frameCount == 0 else {
            return []
        }
        let frameWidth = strip.width / frameCount
        let frameHeight = strip.height
        return (0..<frameCount).compactMap { index in
            strip.cropping(to: CGRect(x: index * frameWidth, y: 0, width: frameWidth, height: frameHeight))
        }
    }

    public func releaseCachedFrames() {
        dockFramesCache = nil
        dockCGFramesCache = nil
        trayFramesCache.removeAll()
        trayCGFramesCache.removeAll()
    }

    /// Lightweight monochrome B1 Solid Crisp 4-bar S vector template drawn directly on an 18×18pt canvas
    /// so sprite strips are never eagerly decoded on cold launch. Cached so identity checks stay stable.
    public func staticTrayFallbackImage() -> NSImage {
        if let staticTrayFallbackCache {
            return staticTrayFallbackCache
        }
        let size = NSSize(width: ScenaTokens.Space.iconTrayCanvas, height: ScenaTokens.Space.iconTrayCanvas)
        let image = NSImage(size: size, flipped: true) { rect in
            let scaleX = rect.width / 18.0
            let scaleY = rect.height / 18.0
            let rx = 1.25 * scaleX
            let ry = 1.25 * scaleY
            let bars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (5.0, 1.0, 11.0, 2.5),
                (2.0, 5.5, 11.0, 2.5),
                (5.0, 10.0, 11.0, 2.5),
                (2.0, 14.5, 11.0, 2.5)
            ]
            NSColor.black.setFill()
            for (x, y, w, h) in bars {
                let barRect = NSRect(
                    x: x * scaleX,
                    y: y * scaleY,
                    width: w * scaleX,
                    height: h * scaleY
                )
                NSBezierPath(roundedRect: barRect, xRadius: rx, yRadius: ry).fill()
            }
            return true
        }
        image.size = size
        image.isTemplate = true
        staticTrayFallbackCache = image
        return image
    }

    /// Single-frame monochrome Scena B1 Solid Crisp 4-bar S template icon (frame 0 of `ScenaReelFrames.png`).
    /// Decodes only frame 0 without populating `dockCGFramesCache` or `trayCGFramesCache`, keeping `hasLoadedFrames`
    /// `false` until tray animation starts. Cached so `MenuBarExtra` identity checks stay stable.
    /// Falls back to `staticTrayFallbackImage()` only when `ScenaReelFrames.png` is missing or invalid.
    public func staticReelTrayImage() -> NSImage {
        if let staticReelTrayCache {
            return staticReelTrayCache
        }
        if let frameZero = Self.loadFrameZeroMask(from: spriteStripURL(for: .buildEcho)),
           let cg = Self.renderTrayCG(mask: frameZero) {
            let image = NSImage(
                cgImage: cg,
                size: NSSize(width: ScenaTokens.Space.iconTrayCanvas, height: ScenaTokens.Space.iconTrayCanvas)
            )
            image.isTemplate = true
            staticReelTrayCache = image
            return image
        }
        return staticTrayFallbackImage()
    }

    /// Decodes only frame 0 of the sprite strip without retaining the strip or populating animation frame caches.
    private static func loadFrameZeroMask(from url: URL?) -> CGImage? {
        guard let url,
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let cg = rep.cgImage else {
            return nil
        }
        let frameCount = IconPresencePolicy.frameCount
        guard frameCount > 0, cg.height > 0, cg.width >= frameCount, cg.width % frameCount == 0 else {
            return nil
        }
        let frameWidth = cg.width / frameCount
        return cg.cropping(to: CGRect(x: 0, y: 0, width: frameWidth, height: cg.height))
    }

    /// Decodes the sprite strip ephemerally into `CGImage` slices without retaining the full strip bitmap.
    public func slicedFrames() -> [CGImage] {
        slicedFrames(for: .buildEcho)
    }

    public func slicedFrames(for style: TrayAnimationStyle) -> [CGImage] {
        guard style != .off else { return [] }
        guard let url = spriteStripURL(for: style),
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let cg = rep.cgImage else {
            if style == .buildEcho {
                lastStripFound = false
                lastStripWidth = 0
                lastStripHeight = 0
            }
            return []
        }
        if style == .buildEcho {
            lastStripFound = true
            lastStripWidth = cg.width
            lastStripHeight = cg.height
        }
        return Self.sliceFrames(from: cg, frameCount: IconPresencePolicy.frameCount)
    }

    /// Single-pass lazy decode that slices the strip, builds only the requested Dock and/or Tray frame arrays,
    /// and immediately drops the raw sprite strip & intermediate slice references.
    public func preloadFrames(
        includeDock: Bool,
        includeTray: Bool,
        style: TrayAnimationStyle = .buildEcho
    ) {
        let needsDock = includeDock && dockCGFramesCache == nil
        let needsTray = includeTray && style != .off && trayCGFramesCache[style] == nil
        guard needsDock || needsTray else { return }

        if needsDock && needsTray && style == .buildEcho {
            let slices = slicedFrames(for: .buildEcho)
            guard !slices.isEmpty else {
                dockCGFramesCache = []
                trayCGFramesCache[.buildEcho] = []
                return
            }
            dockCGFramesCache = slices.compactMap { Self.renderDockTileCG(mask: $0) }
            trayCGFramesCache[.buildEcho] = slices.compactMap { Self.renderTrayCG(mask: $0) }
            return
        }

        if needsDock {
            let slices = slicedFrames(for: .buildEcho)
            dockCGFramesCache = slices.isEmpty ? [] : slices.compactMap { Self.renderDockTileCG(mask: $0) }
        }
        if needsTray {
            let slices = slicedFrames(for: style)
            trayCGFramesCache[style] = slices.isEmpty ? [] : slices.compactMap { Self.renderTrayCG(mask: $0) }
        }
    }

    public func dockFrames() -> [NSImage] {
        if let dockFramesCache { return dockFramesCache }
        let cgFrames = dockCGFrames()
        let images = cgFrames.map { cg -> NSImage in
            let image = NSImage(cgImage: cg, size: NSSize(width: ScenaTokens.Space.iconDockCanvas, height: ScenaTokens.Space.iconDockCanvas))
            image.isTemplate = false
            return image
        }
        dockFramesCache = images
        return images
    }

    public func dockIdleImage() -> NSImage? {
        dockFrames().first
    }

    public func dockCGFrames() -> [CGImage] {
        if let dockCGFramesCache { return dockCGFramesCache }
        preloadFrames(includeDock: true, includeTray: false)
        return dockCGFramesCache ?? []
    }

    public func trayFrames() -> [NSImage] {
        trayFrames(for: .buildEcho)
    }

    public func trayFrames(for style: TrayAnimationStyle) -> [NSImage] {
        guard style != .off else { return [] }
        if let cached = trayFramesCache[style] { return cached }
        let cgFrames = trayCGFrames(for: style)
        let images = cgFrames.map { cg -> NSImage in
            let image = NSImage(cgImage: cg, size: NSSize(width: ScenaTokens.Space.iconTrayCanvas, height: ScenaTokens.Space.iconTrayCanvas))
            image.isTemplate = true
            return image
        }
        trayFramesCache[style] = images
        return images
    }

    public func trayIdleImage() -> NSImage {
        if let first = trayFrames().first {
            return first
        }
        return staticTrayFallbackImage()
    }

    public func trayCGFrames() -> [CGImage] {
        trayCGFrames(for: .buildEcho)
    }

    public func trayCGFrames(for style: TrayAnimationStyle) -> [CGImage] {
        guard style != .off else { return [] }
        if let cached = trayCGFramesCache[style] { return cached }
        preloadFrames(includeDock: false, includeTray: true, style: style)
        return trayCGFramesCache[style] ?? []
    }

    public func diagnostics(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> IconPresenceDiagnostics {
        let frames = slicedFrames()
        let dockCGs = dockCGFrames()
        let dockImgs = dockFrames()
        let trayCGs = trayCGFrames()
        let trayImgs = trayFrames()
        let policy = IconPresencePolicy.resolve(
            isPlaying: true,
            reduceMotion: reduceMotion,
            lowPowerMode: lowPowerMode
        )

        let dockIdleMatches = dockImgs.first != nil && dockImgs.first === dockIdleImage()
        let trayIdleMatches = trayImgs.first != nil && trayImgs.first === trayIdleImage()
        let trayAllTemplate = !trayImgs.isEmpty && trayImgs.allSatisfy(\.isTemplate)
        let stripURL = spriteStripURL
        let stripFound = lastStripFound
        let valid = stripFound
            && frames.count == IconPresencePolicy.frameCount
            && dockImgs.count == IconPresencePolicy.frameCount
            && trayImgs.count == IconPresencePolicy.frameCount
            && dockIdleMatches
            && trayIdleMatches
            && trayAllTemplate

        return IconPresenceDiagnostics(
            spriteStripFound: stripFound,
            spriteStripPath: stripURL?.path,
            spriteStripWidth: lastStripWidth,
            spriteStripHeight: lastStripHeight,
            slicedFrameCount: frames.count,
            expectedFrameCount: IconPresencePolicy.frameCount,
            frameIntervalMilliseconds: IconPresencePolicy.frameIntervalMilliseconds,
            dockFrameCount: dockImgs.count,
            dockCanvasPt: Double(ScenaTokens.Space.iconDockCanvas),
            dockPixelWidth: dockCGs.first?.width ?? 0,
            dockPixelHeight: dockCGs.first?.height ?? 0,
            dockIdleMatchesFrameZero: dockIdleMatches,
            trayFrameCount: trayImgs.count,
            trayCanvasPt: Double(ScenaTokens.Space.iconTrayCanvas),
            trayPixelWidth: trayCGs.first?.width ?? 0,
            trayPixelHeight: trayCGs.first?.height ?? 0,
            trayIsTemplate: trayAllTemplate,
            trayIdleMatchesFrameZero: trayIdleMatches,
            reduceMotionActive: reduceMotion,
            lowPowerModeActive: lowPowerMode,
            wouldAnimateWhenPlaying: policy.shouldAnimate,
            valid: valid
        )
    }

    /// Exports Swift-rendered Dock squircle tiles, monochrome tray frames, and a visual contact sheet PNG.
    public func exportPreviewFrames(
        to directoryURL: URL,
        indices: [Int] = [0, 6, 12, 18]
    ) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let dockCGs = dockCGFrames()
        let trayCGs = trayCGFrames()
        guard dockCGs.count == IconPresencePolicy.frameCount,
              trayCGs.count == IconPresencePolicy.frameCount else {
            throw CocoaError(.fileNoSuchFile)
        }

        var written: [URL] = []
        for idx in indices where dockCGs.indices.contains(idx) && trayCGs.indices.contains(idx) {
            let label = String(format: "%02d", idx)
            let dockURL = directoryURL.appendingPathComponent("dock-frame-\(label).png")
            try Self.writePNG(dockCGs[idx], to: dockURL)
            written.append(dockURL)

            let trayURL = directoryURL.appendingPathComponent("tray-frame-\(label).png")
            try Self.writePNG(trayCGs[idx], to: trayURL)
            written.append(trayURL)
        }

        if let sheet = Self.renderContactSheet(dockCGs: dockCGs, trayCGs: trayCGs, indices: indices) {
            let sheetURL = directoryURL.appendingPathComponent("icon-contact-sheet.png")
            try Self.writePNG(sheet, to: sheetURL)
            written.append(sheetURL)
        }
        return written
    }

    public static func renderDockTileCG(mask: CGImage) -> CGImage? {
        let scale = dockBackingScale
        let pixelSize = Int(ScenaTokens.Space.iconDockCanvas * scale)
        guard let ctx = makeRGBAContext(width: pixelSize, height: pixelSize) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize))
        let inset = canvas.width * dockPlateInsetRatio
        let plate = canvas.insetBy(dx: inset, dy: inset)
        let cornerRadius = plate.width * dockSquircleCornerRatio
        let squircle = Path(roundedRect: plate, cornerRadius: cornerRadius, style: .continuous).cgPath

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // Subtle outer Dock shadow around the continuous-corner squircle plate.
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: dockOuterShadowOffsetY * scale),
            blur: ScenaTokens.Shadow.iconDockOuter * scale,
            color: CGColor(gray: 0, alpha: dockOuterShadowAlpha)
        )
        ctx.addPath(squircle)
        ctx.setFillColor(bottomIndigo)
        ctx.fillPath()
        ctx.restoreGState()

        // Clipped Midnight Indigo gradient + pure white 3-spoke + Play mask.
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [topIndigo, bottomIndigo] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: plate.midX, y: plate.maxY),
                end: CGPoint(x: plate.midX, y: plate.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            ctx.setFillColor(bottomIndigo)
            ctx.fill(plate)
        }

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: reelShadowOffsetY * scale),
            blur: ScenaTokens.Shadow.iconReel * scale,
            color: CGColor(gray: 0, alpha: reelShadowAlpha)
        )
        ctx.beginTransparencyLayer(in: plate, auxiliaryInfo: nil)
        ctx.draw(mask, in: plate)
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(pureWhite)
        ctx.fill(plate)
        ctx.endTransparencyLayer()
        ctx.restoreGState()

        ctx.restoreGState()
        return ctx.makeImage()
    }

    public static func renderTrayCG(mask: CGImage) -> CGImage? {
        let pixelSize = Int(ScenaTokens.Space.iconTrayCanvas * trayBackingScale)
        guard let ctx = makeRGBAContext(width: pixelSize, height: pixelSize) else { return nil }
        let side = CGFloat(pixelSize) * trayFrameDrawScale
        let origin = (CGFloat(pixelSize) - side) * 0.5
        let drawRect = CGRect(x: origin, y: origin, width: side, height: side)
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize))

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        ctx.beginTransparencyLayer(in: canvas, auxiliaryInfo: nil)
        ctx.draw(mask, in: drawRect)
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(templateBlack)
        ctx.fill(canvas)
        ctx.endTransparencyLayer()
        return ctx.makeImage()
    }

    private static func renderContactSheet(
        dockCGs: [CGImage],
        trayCGs: [CGImage],
        indices: [Int]
    ) -> CGImage? {
        let validIndices = indices.filter { dockCGs.indices.contains($0) && trayCGs.indices.contains($0) }
        guard !validIndices.isEmpty else { return nil }

        let cellWidth = 280
        let pad = 24
        let dockRowY = 230
        let trayRowHeight = 96
        let sheetWidth = pad + validIndices.count * (cellWidth + pad)
        let sheetHeight = 520

        guard let ctx = makeRGBAContext(width: sheetWidth, height: sheetHeight) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // Neutral light background on top half (Dock + light menu bar strip), dark menu bar strip on bottom row.
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))

        let lightStrip = CGRect(x: 0, y: 120, width: sheetWidth, height: trayRowHeight)
        ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1.0))
        ctx.fill(lightStrip)

        let darkStrip = CGRect(x: 0, y: 16, width: sheetWidth, height: trayRowHeight)
        ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0))
        ctx.fill(darkStrip)

        for (col, idx) in validIndices.enumerated() {
            let x = pad + col * (cellWidth + pad)
            let dockRect = CGRect(x: x + 12, y: dockRowY, width: 256, height: 256)
            ctx.draw(dockCGs[idx], in: dockRect)

            // Magnified 2× light template tray preview (72×72px) and true 36×36px preview.
            let trayLightLarge = CGRect(x: x + 64, y: 132, width: 72, height: 72)
            ctx.draw(trayCGs[idx], in: trayLightLarge)
            let trayLight1x = CGRect(x: x + 168, y: 150, width: 36, height: 36)
            ctx.draw(trayCGs[idx], in: trayLight1x)

            // White-tinted template preview over dark menu bar strip (simulating AppKit template rendering).
            for target in [CGRect(x: x + 64, y: 28, width: 72, height: 72), CGRect(x: x + 168, y: 46, width: 36, height: 36)] {
                ctx.saveGState()
                ctx.beginTransparencyLayer(in: target, auxiliaryInfo: nil)
                ctx.draw(trayCGs[idx], in: target)
                ctx.setBlendMode(.sourceIn)
                ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92))
                ctx.fill(target)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }

    private static func makeRGBAContext(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
    }
}
