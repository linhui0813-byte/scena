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

    func loadFallback() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            applyLoadedState(isHistoryPaused: false, hiddenFolderPaths: [], entries: [])
            rebuildCanonicalHiddenFolders()
            didFailToLoadExistingFile = false
            didBackupCorruptFile = false
            setLastLoadError(nil)
            return
        }

        let doc: WatchHistoryDocument
        do {
            let data = try Data(contentsOf: fileURL)
            doc = try JSONDecoder.watchHistoryDecoder.decode(WatchHistoryDocument.self, from: data)
        } catch {
            didFailToLoadExistingFile = true
            let backupResult = preserveCorruptHistoryFile()
            didBackupCorruptFile = backupResult.succeeded
            applyLoadedState(isHistoryPaused: true, hiddenFolderPaths: [], entries: [])
            rebuildCanonicalHiddenFolders()
            if backupResult.succeeded {
                setLastLoadError("Failed to load watch history (paused fail-closed): \(error.localizedDescription)")
            } else {
                setLastLoadError("Failed to load watch history (paused fail-closed; backup failed: \(backupResult.error ?? "unknown")): \(error.localizedDescription)")
            }
            return
        }

        didFailToLoadExistingFile = false
        didBackupCorruptFile = false
        setLastLoadError(nil)
        var canonicalFolders: [String] = []
        for folder in doc.hiddenFolderPaths {
            let c = Self.canonicalizePath(folder)
            if !canonicalFolders.contains(c) {
                canonicalFolders.append(c)
            }
        }
        applyLoadedState(isHistoryPaused: doc.isHistoryPaused, hiddenFolderPaths: canonicalFolders.sorted(), entries: entries)
        rebuildCanonicalHiddenFolders()

        var keptByID: [String: WatchHistoryEntry] = [:]
        var purged: [WatchHistoryEntry] = []
        for var item in doc.entries {
            if item.isLocalFile {
                let canonical = Self.canonicalizePath(item.resumeTarget)
                if isPathHidden(canonical) {
                    purged.append(item)
                    continue
                }
                if canonical != item.resumeTarget {
                    item.resumeTarget = canonical
                }
                if item.id.hasPrefix("file:") {
                    let canonicalID = Self.localEntryID(for: canonical)
                    if canonicalID != item.id {
                        item = WatchHistoryEntry(
                            id: canonicalID,
                            sourcePluginID: item.sourcePluginID,
                            sourceKind: item.sourceKind,
                            title: item.title,
                            subtitle: item.subtitle,
                            resumeTarget: canonical,
                            artworkPathOrURL: item.artworkPathOrURL,
                            coverAspect: item.coverAspect,
                            coverProvenance: item.coverProvenance,
                            positionSeconds: item.positionSeconds,
                            durationSeconds: item.durationSeconds,
                            lastWatchedAt: item.lastWatchedAt,
                            playCount: item.playCount,
                            isCompleted: item.isCompleted
                        )
                    }
                }
            }
            if let existing = keptByID[item.id] {
                if item.lastWatchedAt >= existing.lastWatchedAt {
                    keptByID[item.id] = item
                }
            } else {
                keptByID[item.id] = item
            }
        }
        let hadDuplicateOrNonCanonical = keptByID.count != doc.entries.count - purged.count
        applyLoadedState(isHistoryPaused: isHistoryPaused, hiddenFolderPaths: hiddenFolderPaths, entries: Array(keptByID.values))
        sortAndTrimEntries()
        if !purged.isEmpty || hadDuplicateOrNonCanonical {
            deleteUnreferencedThumbnails(for: purged)
            save()
        }
        // Startup orphan sweep strictly guarded by healthy load (never deletes on corrupt JSON).
        if lastLoadError == nil {
            sweepOrphanedThumbnails()
        }
    }
}

private extension JSONDecoder {
    static var watchHistoryDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
