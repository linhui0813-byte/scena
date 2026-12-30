import Foundation

extension WatchHistoryStore {
    public func cachedThumbnailURL(for entry: WatchHistoryEntry) -> URL? {
        guard let filename = entry.localThumbnailFilename else { return nil }
        let base = thumbsDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let candidate = base.appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard candidate.path.hasPrefix(prefix),
              FileManager.default.fileExists(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    @discardableResult
    public func saveThumbnailPNG(
        _ data: Data,
        forEntryID entryID: String,
        localPath: String? = nil,
        coverAspect: String? = nil,
        coverProvenance: String? = nil
    ) -> String? {
        guard !data.isEmpty, shouldRecord(localPath: localPath) else { return nil }
        let targetID: String
        if let localPath {
            let canonical = Self.canonicalizePath(localPath)
            targetID = entryID.hasPrefix("file:") ? "file:\(canonical)" : entryID
        } else {
            targetID = entryID
        }
        guard let idx = entries.firstIndex(where: { $0.id == targetID }) else { return nil }
        if entries[idx].isLocalFile {
            guard !isPathHidden(entries[idx].resumeTarget) else { return nil }
        }
        let cleanProvenance = coverProvenance?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedProvenance = (cleanProvenance?.isEmpty == true) ? nil : cleanProvenance
        let cleanAspect = coverAspect?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedAspect = (cleanAspect?.isEmpty == true) ? nil : cleanAspect
        let hasCachedThumb = cachedThumbnailURL(for: entries[idx]) != nil
        if hasCachedThumb {
            let existingRank = Self.effectiveCoverProvenanceRank(for: entries[idx])
            let incomingRank = Self.incomingCoverProvenanceRank(normalizedProvenance)
            if existingRank > 0 && incomingRank < existingRank {
                return nil
            }
        }

        let filename = Self.thumbnailFilename(for: targetID)
        let dest = thumbsDirectoryURL.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: thumbsDirectoryURL, withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
            updateEntry(at: idx) { entry in
                entry.artworkPathOrURL = filename
                if let normalizedAspect {
                    entry.coverAspect = normalizedAspect
                }
                if let normalizedProvenance {
                    entry.coverProvenance = normalizedProvenance
                }
            }
            bumpThumbnailRevision()
            save()
            return filename
        } catch {
            return nil
        }
    }

    @discardableResult
    public func attachOfficialPosterPNG(
        _ pngData: Data,
        forEntryID id: String,
        coverAspect: String? = "poster"
    ) -> Bool {
        guard !pngData.isEmpty, !isHistoryPaused,
              let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        if entries[idx].isLocalFile && isPathHidden(entries[idx].resumeTarget) { return false }
        let previousFile = entries[idx].localThumbnailFilename
        let filename = Self.officialPosterFilename(for: id)
        let dest = thumbsDirectoryURL.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: thumbsDirectoryURL, withIntermediateDirectories: true)
            try pngData.write(to: dest, options: .atomic)
            updateEntry(at: idx) { entry in
                entry.artworkPathOrURL = filename
                if let coverAspect = coverAspect?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !coverAspect.isEmpty {
                    entry.coverAspect = coverAspect
                }
                entry.coverProvenance = "official_poster"
            }
            if let previousFile, previousFile != filename {
                let activeFiles = Set(entries.compactMap(\.localThumbnailFilename))
                if !activeFiles.contains(previousFile) {
                    try? FileManager.default.removeItem(at: thumbsDirectoryURL.appendingPathComponent(previousFile))
                }
            }
            bumpThumbnailRevision()
            save()
            return true
        } catch {
            return false
        }
    }

    func sanitizeArtwork(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if let c = URLComponents(string: trimmed), c.scheme?.lowercased() == "https", let h = c.host, !h.isEmpty {
            return c.url?.absoluteString
        }
        let lower = trimmed.lowercased()
        let unsafe = ["http://", "file:", "javascript:", "data:"].contains { lower.hasPrefix($0) }
        if !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains(".."), !unsafe { return trimmed }
        return nil
    }

    func deleteUnreferencedThumbnails(for removedEntries: [WatchHistoryEntry]) {
        let activeFiles = Set(entries.compactMap(\.localThumbnailFilename))
        let fm = FileManager.default
        for entry in removedEntries {
            guard let filename = entry.localThumbnailFilename, !activeFiles.contains(filename) else { continue }
            try? fm.removeItem(at: thumbsDirectoryURL.appendingPathComponent(filename))
        }
    }

    func sweepOrphanedThumbnails() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: thumbsDirectoryURL.path) else { return }
        let activeFiles = Set(entries.compactMap(\.localThumbnailFilename))
        guard let contents = try? fm.contentsOfDirectory(
            at: thumbsDirectoryURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return }
        for fileURL in contents where (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            if !activeFiles.contains(fileURL.lastPathComponent) { try? fm.removeItem(at: fileURL) }
        }
    }

    func wipeThumbsDirectory() {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: thumbsDirectoryURL, includingPropertiesForKeys: nil) else { return }
        for item in contents { try? fm.removeItem(at: item) }
    }
}
