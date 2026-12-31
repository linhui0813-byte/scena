import Foundation
import RatingsCore

extension WatchHistoryStore {
    func cachedCanonicalPath(for rawPath: String) -> String {
        if let hit = canonicalPathCache[rawPath] {
            return hit
        }
        let resolved = Self.canonicalizePath(rawPath)
        if canonicalPathCache.count >= Self.maxCanonicalPathCacheEntries {
            canonicalPathCache.removeAll(keepingCapacity: true)
        }
        canonicalPathCache[rawPath] = resolved
        return resolved
    }

    func rebuildCanonicalHiddenFolders() {
        canonicalHiddenFolders = hiddenFolderPaths.map { Self.canonicalizePath($0) }
        canonicalPathCache.removeAll(keepingCapacity: true)
    }

    func preserveCorruptHistoryFile() -> (succeeded: Bool, error: String?) {
        let fm = FileManager.default
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let parent = fileURL.deletingLastPathComponent()
        var candidate = parent.appendingPathComponent("watch-history.corrupt.\(stamp).json")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("watch-history.corrupt.\(stamp)-\(suffix).json")
            suffix += 1
        }
        do {
            try fm.copyItem(at: fileURL, to: candidate)
            return (true, nil)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    nonisolated static func writeDocumentOffMain(_ doc: WatchHistoryDocument, to targetURL: URL) -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(doc)
            if let bridge = ScenaCoreBridge.shared,
               let docObj = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
                _ = try bridge.dispatch(
                    op: "watch_history.save_atomic",
                    payload: ["filePath": targetURL.path, "document": docObj]
                )
                return nil
            }
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: targetURL, options: .atomic)
            return nil
        } catch {
            return "Failed to save watch history: \(error.localizedDescription)"
        }
    }
}
