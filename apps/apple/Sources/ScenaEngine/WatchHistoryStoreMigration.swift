import Foundation

public extension WatchHistoryStore {
    func entry(forLocalURL url: URL) -> WatchHistoryEntry? {
        let canonical = Self.canonicalizePath(url.path)
        return entry(id: Self.localEntryID(for: canonical))
    }

    func setWatched(_ watched: Bool, for localURL: URL, duration: Double) {
        let canonical = Self.canonicalizePath(localURL.path)
        guard !isPathHidden(canonical) else { return }
        let entryID = Self.localEntryID(for: canonical)
        let effectiveDuration = (duration.isFinite && duration > 0) ? duration : max(entry(id: entryID)?.durationSeconds ?? 1, 1)
        if watched {
            let title = localURL.deletingPathExtension().lastPathComponent
            let folderName = localURL.deletingLastPathComponent().lastPathComponent
            record(
                id: entryID,
                sourcePluginID: "com.scenaplayer.plugin.library",
                sourceKind: .local,
                title: title.isEmpty ? localURL.lastPathComponent : title,
                subtitle: folderName.isEmpty ? nil : folderName,
                resumeTarget: canonical,
                positionSeconds: effectiveDuration,
                durationSeconds: effectiveDuration,
                watchedAt: Date(),
                incrementPlayCount: false
            )
        } else {
            markUnwatched(entryID: entryID)
        }
    }

    /// One-time idempotent migration from legacy `LibraryPersistedState` position/duration maps.
    /// Skips hidden folders and never overwrites newer entries already tracked in WatchHistoryStore.
    func importLegacyLibraryPositions(positions: [String: Double], durations: [String: Double]) {
        guard !isHistoryPaused else { return }
        let allPaths = Set(positions.keys).union(durations.keys).sorted()
        guard !allPaths.isEmpty else { return }
        var didChange = false
        for rawPath in allPaths {
            let canonical = Self.canonicalizePath(rawPath)
            guard !isPathHidden(canonical) else { continue }
            let pos = positions[rawPath].flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let dur = durations[rawPath].flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            guard (pos ?? 0) > 0 || (dur ?? 0) > 0 else { continue }

            let entryID = Self.localEntryID(for: canonical)
            if let existing = entry(id: entryID) {
                let nextPos = ((existing.positionSeconds ?? 0) <= 0 && (pos ?? 0) > 0) ? pos : existing.positionSeconds
                let nextDur = ((existing.durationSeconds ?? 0) <= 0 && (dur ?? 0) > 0) ? dur : existing.durationSeconds
                if nextPos != existing.positionSeconds || nextDur != existing.durationSeconds {
                    record(
                        id: entryID,
                        sourcePluginID: existing.sourcePluginID,
                        sourceKind: existing.sourceKind,
                        title: existing.title,
                        subtitle: existing.subtitle,
                        resumeTarget: canonical,
                        positionSeconds: nextPos,
                        durationSeconds: nextDur,
                        watchedAt: existing.lastWatchedAt,
                        incrementPlayCount: false,
                        persist: false
                    )
                    didChange = true
                }
            } else {
                let fileURL = URL(fileURLWithPath: canonical)
                let title = fileURL.deletingPathExtension().lastPathComponent
                let folderName = fileURL.deletingLastPathComponent().lastPathComponent
                record(
                    id: entryID,
                    sourcePluginID: "com.scenaplayer.plugin.library",
                    sourceKind: .local,
                    title: title.isEmpty ? fileURL.lastPathComponent : title,
                    subtitle: folderName.isEmpty ? nil : folderName,
                    resumeTarget: canonical,
                    positionSeconds: pos,
                    durationSeconds: dur,
                    watchedAt: Date(timeIntervalSince1970: 0),
                    incrementPlayCount: false,
                    persist: false
                )
                didChange = true
            }
        }
        if didChange {
            flush()
        }
    }
}
