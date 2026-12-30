import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct FrameScreenshotResult: Sendable, Equatable {
    public let url: URL?
    public let pngData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(url: URL?, pngData: Data, pixelWidth: Int, pixelHeight: Int) {
        self.url = url
        self.pngData = pngData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum FrameScreenshotError: LocalizedError, Sendable {
    case noActiveMedia
    case remoteUnsupported
    case frameDecodeFailed(String)
    case pngEncodeFailed
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noActiveMedia:
            return "No video is currently open."
        case .remoteUnsupported:
            return "Frame screenshots require a local video file on AVFoundation."
        case .frameDecodeFailed(let reason):
            return "Could not capture frame: \(reason)"
        case .pngEncodeFailed:
            return "Could not encode frame as PNG."
        case .writeFailed(let reason):
            return "Could not save screenshot: \(reason)"
        }
    }
}

/// One-shot frame screenshot exporter using `AVAssetImageGenerator` (`tolerance: .zero`).
/// Never attaches a continuous `AVPlayerItemVideoOutput` so idle playback stays at baseline CPU.
public enum FrameScreenshotExporter {
    public static func defaultOutputDirectory() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Pictures", isDirectory: true)
        return pictures.appendingPathComponent("Scena", isDirectory: true)
    }

    public static func sanitizedFilename(title: String, timestamp: Double) -> String {
        let cleaned = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[/:\\?*\"<>|]+"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .prefix(80)
        let safeTitle = cleaned.isEmpty ? "Frame" : String(cleaned)
        let total = max(0, Int((timestamp.isFinite ? timestamp : 0).rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        let stamp = String(format: "%02d-%02d-%02d", h, m, s)
        return "Scena-\(safeTitle)-\(stamp).png"
    }

    public static func uniqueOutputURL(directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(filename)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        for idx in 2...999 {
            let next = directory.appendingPathComponent("\(stem)-\(idx).png")
            if !fm.fileExists(atPath: next.path) {
                return next
            }
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).png")
    }

    public static func capture(
        url: URL,
        title: String,
        at seconds: Double,
        saveToDisk: Bool = true,
        outputDirectory: URL? = nil,
        subtitleLines: [String] = [],
        appearance: SubtitleAppearance? = nil
    ) async throws -> FrameScreenshotResult {
        guard url.isFileURL else {
            throw FrameScreenshotError.remoteUnsupported
        }
        let asset = ScenaAVAssetFactory.makeAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let target = CMTime(seconds: max(0, seconds.isFinite ? seconds : 0), preferredTimescale: 600)
        let rawImage: CGImage
        do {
            let (cg, _) = try await generator.image(at: target)
            rawImage = cg
        } catch {
            throw FrameScreenshotError.frameDecodeFailed(error.localizedDescription)
        }

        return try capture(
            image: rawImage,
            title: title,
            at: seconds,
            saveToDisk: saveToDisk,
            outputDirectory: outputDirectory,
            subtitleLines: subtitleLines,
            appearance: appearance
        )
    }

    public static func capture(
        image rawImage: CGImage,
        title: String,
        at seconds: Double,
        saveToDisk: Bool = true,
        outputDirectory: URL? = nil,
        subtitleLines: [String] = [],
        appearance: SubtitleAppearance? = nil
    ) throws -> FrameScreenshotResult {
        let finalImage: CGImage
        if subtitleLines.isEmpty {
            finalImage = rawImage
        } else {
            finalImage = compositeSubtitles(lines: subtitleLines, onto: rawImage, appearance: appearance) ?? rawImage
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw FrameScreenshotError.pngEncodeFailed
        }
        CGImageDestinationAddImage(dest, finalImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw FrameScreenshotError.pngEncodeFailed
        }
        let pngData = data as Data

        guard saveToDisk else {
            return FrameScreenshotResult(
                url: nil,
                pngData: pngData,
                pixelWidth: finalImage.width,
                pixelHeight: finalImage.height
            )
        }

        let dir = outputDirectory ?? defaultOutputDirectory()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = sanitizedFilename(title: title, timestamp: seconds)
            let outURL = uniqueOutputURL(directory: dir, filename: name)
            try pngData.write(to: outURL, options: .atomic)
            return FrameScreenshotResult(
                url: outURL,
                pngData: pngData,
                pixelWidth: finalImage.width,
                pixelHeight: finalImage.height
            )
        } catch {
            throw FrameScreenshotError.writeFailed(error.localizedDescription)
        }
    }

    private static func compositeSubtitles(
        lines: [String],
        onto image: CGImage,
        appearance: SubtitleAppearance? = nil
    ) -> CGImage? {
        let filtered = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !filtered.isEmpty else { return nil }
        let width = image.width
        let height = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(image, in: rect)

        let combined = filtered.joined(separator: "\n")
        let style = appearance ?? .default
        let scaledSize = (style.fontSize / 760.0) * Double(height)
        let fontSize = CGFloat(max(18.0, min(72.0, scaledSize)))
        let fontName: String
        switch style.fontFamily {
        case .pingFangSC: fontName = "PingFangSC-Medium"
        case .hiraginoSans: fontName = "HiraginoSans-W6"
        case .monospaced: fontName = "Menlo-Bold"
        case .serif: fontName = "Georgia-Bold"
        case .rounded, .system: fontName = "HelveticaNeue-Medium"
        }
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let textColor: CGColor
        switch style.textColor {
        case .white:
            textColor = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        case .cinemaYellow:
            textColor = CGColor(srgbRed: 1.0, green: 0.88, blue: 0.35, alpha: 1.0)
        case .cyan:
            textColor = CGColor(srgbRed: 0.48, green: 0.92, blue: 1.0, alpha: 1.0)
        }
        var alignment = CTTextAlignment.center
        var lineSpacing = fontSize * 0.18
        let paragraphStyle = withUnsafePointer(to: &alignment) { alignPtr in
            withUnsafePointer(to: &lineSpacing) { spacePtr in
                var settings = [
                    CTParagraphStyleSetting(
                        spec: .alignment,
                        valueSize: MemoryLayout<CTTextAlignment>.size,
                        value: alignPtr
                    ),
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment,
                        valueSize: MemoryLayout<CGFloat>.size,
                        value: spacePtr
                    )
                ]
                return CTParagraphStyleCreate(&settings, settings.count)
            }
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]
        let attrString = NSAttributedString(string: combined, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        let maxTextWidth = CGFloat(width) * 0.86
        let textSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, attrString.length),
            nil,
            CGSize(width: maxTextWidth, height: CGFloat(height) * 0.35),
            nil
        )
        let marginRatio = CGFloat(style.verticalMarginPercent / 100.0)
        let boxH = ceil(textSize.height) + 12
        let yPos: CGFloat
        switch style.verticalPosition {
        case .top:
            yPos = max(0, CGFloat(height) * (1.0 - marginRatio) - boxH)
        case .lower:
            yPos = CGFloat(height) * 0.03
        case .bottom:
            yPos = CGFloat(height) * max(0.05, marginRatio)
        }
        let textRect = CGRect(
            x: (CGFloat(width) - maxTextWidth) / 2.0,
            y: yPos,
            width: maxTextWidth,
            height: boxH
        )
        ctx.saveGState()
        if style.backdropStyle != .cinemaShadow {
            let pillW = min(maxTextWidth, ceil(textSize.width) + 28)
            let pillRect = CGRect(
                x: (CGFloat(width) - pillW) / 2.0,
                y: yPos - 4,
                width: pillW,
                height: boxH + 6
            )
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            let alpha: CGFloat = (style.backdropStyle == .highContrastBox) ? 0.86 : 0.56
            ctx.setFillColor(CGColor(gray: 0.0, alpha: alpha))
            ctx.addPath(pillPath)
            ctx.fillPath()
        } else {
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.92))
        }
        let path = CGPath(rect: textRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrString.length), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
        return ctx.makeImage()
    }
}
