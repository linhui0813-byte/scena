import Foundation

/// Timestamped highlight marker saved inside `favorites-meta.json`.
public struct MomentBookmark: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let time: Double
    public let label: String
    public let createdAt: Date

    public init(id: UUID = UUID(), time: Double, label: String, createdAt: Date = Date()) {
        self.id = id
        self.time = max(0, time)
        self.label = label
        self.createdAt = createdAt
    }
}

/// Persisted curation record keyed by canonicalized path (with backward-compatible legacy basename support).
public struct FavoriteRecord: Codable, Sendable, Equatable {
    public let filename: String
    public var collections: [String]
    public var isSuperFavorite: Bool
    public var bookmarks: [MomentBookmark]
    public let addedAt: Date
    public var sourcePath: String?
    public var clonedFilename: String?

    public init(
        filename: String,
        collections: [String] = [],
        isSuperFavorite: Bool = false,
        bookmarks: [MomentBookmark] = [],
        addedAt: Date = Date(),
        sourcePath: String? = nil,
        clonedFilename: String? = nil
    ) {
        self.filename = filename
        self.collections = collections
        self.isSuperFavorite = isSuperFavorite
        self.bookmarks = bookmarks
        self.addedAt = addedAt
        self.sourcePath = sourcePath
        self.clonedFilename = clonedFilename
    }
}

/// Undo token captured when a media file is moved to Trash.
public struct TrashUndoRecord: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let originalURL: URL
    public let trashedURL: URL
    public let originalSidecarURL: URL?
    public let trashedSidecarURL: URL?
    public let previousRecord: FavoriteRecord?
    public let previousKey: String?
    public let trashedAt: Date

    public init(
        id: UUID = UUID(),
        originalURL: URL,
        trashedURL: URL,
        originalSidecarURL: URL? = nil,
        trashedSidecarURL: URL? = nil,
        previousRecord: FavoriteRecord? = nil,
        previousKey: String? = nil,
        trashedAt: Date = Date()
    ) {
        self.id = id
        self.originalURL = originalURL
        self.trashedURL = trashedURL
        self.originalSidecarURL = originalSidecarURL
        self.trashedSidecarURL = trashedSidecarURL
        self.previousRecord = previousRecord
        self.previousKey = previousKey
        self.trashedAt = trashedAt
    }
}

enum FavoritesFileHelpers {
    static func filesHaveIdenticalContent(_ lhs: URL, _ rhs: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: lhs.path), fm.fileExists(atPath: rhs.path) else {
            return false
        }
        if let lhsSize = (try? lhs.resourceValues(forKeys: [.fileSizeKey]).fileSize),
           let rhsSize = (try? rhs.resourceValues(forKeys: [.fileSizeKey]).fileSize),
           lhsSize != rhsSize {
            return false
        }
        return fm.contentsEqual(atPath: lhs.path, andPath: rhs.path)
    }

    static func shortStableHash(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%08x", UInt32(truncatingIfNeeded: hash ^ (hash >> 32)))
    }

    static func uniqueRestoredURL(for originalURL: URL, in directory: URL) -> URL {
        let fm = FileManager.default
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let ext = originalURL.pathExtension
        func sidecarURL(for candidate: URL) -> URL {
            directory.appendingPathComponent("\(candidate.deletingPathExtension().lastPathComponent).info.json")
        }
        var suffix = 2
        var candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem)-restored" : "\(stem)-restored.\(ext)")
        while fm.fileExists(atPath: candidate.path) || fm.fileExists(atPath: sidecarURL(for: candidate).path) {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem)-restored-\(suffix)" : "\(stem)-restored-\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    static func videoAndSidecarMatch(sourceURL: URL, destURL: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destURL.path), filesHaveIdenticalContent(sourceURL, destURL) else {
            return false
        }
        let srcSidecar = FavoritesStore.siblingInfoJSONURL(for: sourceURL)
        let dstSidecar = FavoritesStore.siblingInfoJSONURL(for: destURL)
        let srcExists = srcSidecar.map { fm.fileExists(atPath: $0.path) } ?? false
        let dstExists = dstSidecar.map { fm.fileExists(atPath: $0.path) } ?? false
        if !srcExists && !dstExists { return true }
        guard srcExists && dstExists, let srcSidecar, let dstSidecar else { return false }
        return filesHaveIdenticalContent(srcSidecar, dstSidecar)
    }
}

enum TubeWallCorruptFileBackup {
    @discardableResult
    static func preserve(at fileURL: URL, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: now).replacingOccurrences(of: ":", with: "-")
        let parent = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension
        func backupURL(suffix: String?) -> URL {
            let tag = suffix.map { "\(stamp)-\($0)" } ?? stamp
            let filename = ext.isEmpty ? "\(stem).corrupt.\(tag)" : "\(stem).corrupt.\(tag).\(ext)"
            return parent.appendingPathComponent(filename)
        }
        var candidate = backupURL(suffix: nil)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = backupURL(suffix: "\(counter)")
            counter += 1
        }
        do {
            try fm.copyItem(at: fileURL, to: candidate)
            return candidate
        } catch {
            return nil
        }
    }
}
