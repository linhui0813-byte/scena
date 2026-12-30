import AppKit
import Foundation
import ImageIO

public enum ArtworkRole: String, Codable, Sendable, Equatable {
    case poster
    case backdrop
    case frame

    public var maxPixelSize: Int {
        switch self {
        case .poster: return 600
        case .backdrop: return 1280
        case .frame: return 480
        }
    }
}

public struct SidecarArtworkURLs: Sendable, Equatable {
    public let posterURL: URL?
    public let backdropURL: URL?

    public init(posterURL: URL? = nil, backdropURL: URL? = nil) {
        self.posterURL = posterURL
        self.backdropURL = backdropURL
    }
}

/// Resolves local Kodi/Emby poster & backdrop artwork with strict symlink containment
/// inside the owning library root directory.
public enum SidecarArtworkResolver {
    public static let extendedImageExtensions = ["jpg", "jpeg", "png", "webp"]
    public static let stemImageExtensions = ["jpg", "jpeg", "png"]

    public static func cacheKey(for id: String, role: ArtworkRole) -> String {
        "\(role.rawValue):\(id)"
    }

    public static func resolve(
        for mediaURL: URL,
        libraryRoot: URL,
        isEpisode: Bool = false
    ) -> SidecarArtworkURLs {
        let dir = mediaURL.deletingLastPathComponent()
        let stem = mediaURL.deletingPathExtension().lastPathComponent
        let parentDir = dir.deletingLastPathComponent()
        let canCheckParent = isEpisode && isContained(directory: parentDir, inside: libraryRoot)

        var posterCandidates: [URL] = []
        posterCandidates.append(contentsOf: candidates(in: dir, baseNames: ["\(stem)-poster"], extensions: extendedImageExtensions))
        posterCandidates.append(contentsOf: candidates(in: dir, baseNames: [stem], extensions: stemImageExtensions))
        posterCandidates.append(contentsOf: candidates(in: dir, baseNames: ["poster", "folder", "cover", "show"], extensions: extendedImageExtensions))
        if canCheckParent {
            posterCandidates.append(contentsOf: candidates(in: parentDir, baseNames: ["poster", "folder", "cover", "show"], extensions: extendedImageExtensions))
        }

        var backdropCandidates: [URL] = []
        backdropCandidates.append(contentsOf: candidates(in: dir, baseNames: ["\(stem)-fanart", "\(stem)-backdrop"], extensions: extendedImageExtensions))
        backdropCandidates.append(contentsOf: candidates(in: dir, baseNames: ["fanart", "backdrop"], extensions: extendedImageExtensions))
        if canCheckParent {
            backdropCandidates.append(contentsOf: candidates(in: parentDir, baseNames: ["fanart", "backdrop"], extensions: extendedImageExtensions))
        }

        let posterURL = firstContainedFile(from: posterCandidates, inside: libraryRoot)
        let backdropURL = firstContainedFile(from: backdropCandidates, inside: libraryRoot)
        return SidecarArtworkURLs(posterURL: posterURL, backdropURL: backdropURL)
    }

    /// Canonicalizes both paths with `resolvingSymlinksInPath()` and verifies containment inside `libraryRoot`.
    /// Returns `nil` if missing, a directory, or escaping outside the owning library root.
    public static func canonicalContainedFile(_ candidate: URL, inside libraryRoot: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: candidate.path) else { return nil }
        let resolvedRoot = libraryRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        let candidatePath = resolvedCandidate.path
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        guard candidatePath.hasPrefix(prefix) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: candidatePath, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return resolvedCandidate
    }

    public static func isContained(directory: URL, inside libraryRoot: URL) -> Bool {
        let resolvedRoot = libraryRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedDir == resolvedRoot { return true }
        let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        return resolvedDir.hasPrefix(prefix)
    }

    public static func decodeImage(at url: URL, role: ArtworkRole) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: role.maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func candidates(in directory: URL, baseNames: [String], extensions: [String]) -> [URL] {
        var result: [URL] = []
        result.reserveCapacity(baseNames.count * extensions.count)
        for base in baseNames {
            for ext in extensions {
                result.append(directory.appendingPathComponent("\(base).\(ext)"))
            }
        }
        return result
    }

    private static func firstContainedFile(from candidates: [URL], inside libraryRoot: URL) -> URL? {
        for candidate in candidates {
            if let safe = canonicalContainedFile(candidate, inside: libraryRoot) {
                return safe
            }
        }
        return nil
    }
}
