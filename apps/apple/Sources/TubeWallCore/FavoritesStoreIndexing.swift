import Foundation

extension FavoritesStore {
    func resolveKey(forURL url: URL) -> String? {
        let canonical = cachedCanonicalKey(for: url)
        if recordsByFilename[canonical] != nil {
            return canonical
        }
        if url.deletingLastPathComponent().standardizedFileURL == favoritesDirectory
            || cachedCanonicalURL(for: url.deletingLastPathComponent()) == canonicalFavoritesDirURL {
            if let key = cloneNameToKey[url.lastPathComponent] {
                return key
            }
        }
        let legacy = url.lastPathComponent
        if let rec = recordsByFilename[legacy], rec.sourcePath == nil {
            return legacy
        }
        return nil
    }

    func resolveKey(forFilename filename: String) -> String? {
        if recordsByFilename[filename] != nil {
            return filename
        }
        let matches = recordsByFilename.filter { _, rec in
            rec.clonedFilename == filename ||
                (rec.sourcePath.map { URL(fileURLWithPath: $0).lastPathComponent == filename } ?? (rec.filename == filename))
        }
        return matches.count == 1 ? matches.first?.key : nil
    }

    func cachedCanonicalKey(for url: URL) -> String {
        let raw = url.path
        if let hit = canonicalKeyByRawPath[raw] {
            return hit
        }
        let resolved = Self.canonicalKey(for: url)
        if canonicalKeyByRawPath.count >= Self.maxCanonicalCacheEntries {
            canonicalKeyByRawPath.removeAll(keepingCapacity: true)
        }
        canonicalKeyByRawPath[raw] = resolved
        return resolved
    }

    func cachedCanonicalURL(for url: URL) -> URL {
        URL(fileURLWithPath: cachedCanonicalKey(for: url))
    }

    func rebuildRecordIndexes() {
        var nextCloneMap: [String: String] = [:]
        nextCloneMap.reserveCapacity(recordsByFilename.count)
        for (key, rec) in recordsByFilename {
            if let cloneName = rec.clonedFilename {
                nextCloneMap[cloneName] = key
            }
        }
        cloneNameToKey = nextCloneMap
        canonicalFavoritesDirURL = favoritesDirectory.resolvingSymlinksInPath().standardizedFileURL
    }

    func disambiguatedCloneFilename(for videoURL: URL, canonicalKey: String) -> String {
        let fm = FileManager.default
        let baseName = videoURL.lastPathComponent
        let stem = videoURL.deletingPathExtension().lastPathComponent
        let ext = videoURL.pathExtension
        let hash = FavoritesFileHelpers.shortStableHash(canonicalKey)
        let hashedName = ext.isEmpty ? "\(stem)-\(hash)" : "\(stem)-\(hash).\(ext)"

        if canReuseExistingClone(candidateName: hashedName, sourceURL: videoURL, canonicalKey: canonicalKey) {
            return hashedName
        }

        let claimedBase = recordsByFilename.contains { key, rec in
            key != canonicalKey && rec.clonedFilename == baseName
        }
        let baseDest = favoritesDirectory.appendingPathComponent(baseName)
        if !claimedBase {
            if !fm.fileExists(atPath: baseDest.path)
                || canReuseExistingClone(candidateName: baseName, sourceURL: videoURL, canonicalKey: canonicalKey) {
                return baseName
            }
        }

        var suffix = 0
        while true {
            let tag = suffix == 0 ? hash : "\(hash)-\(suffix + 1)"
            let candidate = ext.isEmpty ? "\(stem)-\(tag)" : "\(stem)-\(tag).\(ext)"
            let candidateDest = favoritesDirectory.appendingPathComponent(candidate)
            let taken = recordsByFilename.contains { key, rec in
                key != canonicalKey && rec.clonedFilename == candidate
            }
            if !taken {
                if !fm.fileExists(atPath: candidateDest.path)
                    || canReuseExistingClone(candidateName: candidate, sourceURL: videoURL, canonicalKey: canonicalKey) {
                    return candidate
                }
            }
            suffix += 1
        }
    }

    func canReuseExistingClone(candidateName: String, sourceURL: URL, canonicalKey: String) -> Bool {
        let taken = recordsByFilename.contains { key, rec in
            key != canonicalKey && rec.clonedFilename == candidateName
        }
        guard !taken else { return false }
        return FavoritesFileHelpers.videoAndSidecarMatch(
            sourceURL: sourceURL,
            destURL: favoritesDirectory.appendingPathComponent(candidateName)
        )
    }
}
