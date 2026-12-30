import Foundation

private struct TasteProfileDocument: Codable {
    var version: Int = 1
    var tagScores: [String: Double] = [:]
    var channelScores: [String: Double] = [:]
}

/// Local-only preference scorer persisted atomically in `taste-profile.json`.
/// Weights: +2 Favorite, +1 Bookmark, -1 Trash.
public final class TasteProfileStore {
    public static let favoriteWeight: Double = 2.0
    public static let bookmarkWeight: Double = 1.0
    public static let trashWeight: Double = -1.0

    public let fileURL: URL
    public private(set) var tagScores: [String: Double] = [:]
    public private(set) var channelScores: [String: Double] = [:]

    public static func defaultFileURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["SCENA_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("taste-profile.json")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Scena", isDirectory: true)
            .appendingPathComponent("taste-profile.json")
    }

    public init(fileURL: URL = TasteProfileStore.defaultFileURL()) {
        self.fileURL = fileURL.standardizedFileURL
        load()
    }

    public func recordFavorite(tags: [String], channel: String?) {
        apply(delta: Self.favoriteWeight, tags: tags, channel: channel)
    }

    public func recordBookmark(tags: [String], channel: String?) {
        apply(delta: Self.bookmarkWeight, tags: tags, channel: channel)
    }

    public func recordTrash(tags: [String], channel: String?) {
        apply(delta: Self.trashWeight, tags: tags, channel: channel)
    }

    public func scoreCandidate(tags: [String], channel: String?) -> Double {
        var score = 0.0
        if let ch = Self.normalize(channel) {
            score += channelScores[ch] ?? 0
        }
        var seenTags = Set<String>()
        for raw in tags {
            if let key = Self.normalize(raw), seenTags.insert(key).inserted {
                score += tagScores[key] ?? 0
            }
        }
        return score
    }

    public func reset() {
        tagScores.removeAll()
        channelScores.removeAll()
        try? save()
    }

    private func apply(delta: Double, tags: [String], channel: String?) {
        if let ch = Self.normalize(channel) {
            channelScores[ch, default: 0] += delta
        }
        var seen = Set<String>()
        for raw in tags {
            if let key = Self.normalize(raw), seen.insert(key).inserted {
                tagScores[key, default: 0] += delta
            }
        }
        try? save()
    }

    private static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let doc = try? JSONDecoder().decode(TasteProfileDocument.self, from: data) else {
            TubeWallCorruptFileBackup.preserve(at: fileURL)
            return
        }
        tagScores = doc.tagScores
        channelScores = doc.channelScores
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(
            TasteProfileDocument(tagScores: tagScores, channelScores: channelScores)
        )
        try data.write(to: fileURL, options: .atomic)
    }
}
