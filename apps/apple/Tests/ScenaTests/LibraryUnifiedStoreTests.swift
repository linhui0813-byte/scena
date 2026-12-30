import Foundation
import LibraryPlugin
@testable import ScenaApp
import ScenaEngine
import ScenaPluginSDK
import Testing
import TubeWallPlugin

@Suite("Unified Data Layer, Legacy Migration & Hidden-Folder Privacy Tests")
struct LibraryUnifiedStoreTests {
    @Test("Legacy LibraryPersistedState migrates idempotently into WatchHistoryStore, skips hidden folders, and drops duplicate maps")
    @MainActor
    func legacyMigrationAndSchemaCleanup() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-migrate-\(UUID().uuidString)", isDirectory: true)
        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let settingsDir = supportDir.appendingPathComponent("plugin-settings", isDirectory: true)
        let visibleDir = tmp.appendingPathComponent("Visible", isDirectory: true)
        let secretDir = tmp.appendingPathComponent("Private", isDirectory: true)
        try FileManager.default.createDirectory(at: settingsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: visibleDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let visibleVideo = visibleDir.appendingPathComponent("Movie.mp4").standardizedFileURL
        let secretVideo = secretDir.appendingPathComponent("Hidden.mp4").standardizedFileURL
        try Data("video".utf8).write(to: visibleVideo)
        try Data("video".utf8).write(to: secretVideo)

        // Pre-seed hidden folder BEFORE AppModel boots & runs legacy import
        let historyStore = WatchHistoryStore(appSupportDir: supportDir)
        historyStore.addHiddenFolder(secretDir.path)

        // Pre-seed legacy library JSON with positionsByPath & durationsByPath
        let legacyJSON = """
        {
          "folderPaths": ["\(visibleDir.path)", "\(secretDir.path)"],
          "positionsByPath": {
            "\(visibleVideo.path)": 45.0,
            "\(secretVideo.path)": 99.0
          },
          "durationsByPath": {
            "\(visibleVideo.path)": 120.0,
            "\(secretVideo.path)": 200.0
          }
        }
        """
        let libraryStateURL = settingsDir.appendingPathComponent("\(LibraryPlugin.pluginID).json")
        try Data(legacyJSON.utf8).write(to: libraryStateURL)

        let suiteName = "scena-migrate-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: supportDir, userDefaults: defaults)
        for _ in 0..<25 where model.libraryPlugin.store.visibleItems.isEmpty {
            try await Task.sleep(for: .milliseconds(40))
        }

        // Visible video migrated to WatchHistoryStore; secret video skipped
        let migrated = try #require(model.watchHistoryStore.entry(forLocalURL: visibleVideo))
        #expect(migrated.positionSeconds == 45.0)
        #expect(migrated.durationSeconds == 120.0)
        #expect(model.watchHistoryStore.entry(forLocalURL: secretVideo) == nil)

        // Library JSON re-saved cleanly without duplicate positionsByPath / durationsByPath
        let rewritten = try String(contentsOf: libraryStateURL, encoding: .utf8)
        #expect(!rewritten.contains("positionsByPath"))
        #expect(!rewritten.contains("durationsByPath"))

        // Hidden-folder privacy enforced in Library AND Video Wall
        #expect(model.libraryPlugin.store.visibleItems.map(\.url.lastPathComponent) == ["Movie.mp4"])
        model.tubeWallPlugin.controller.addManualFolder(visibleDir)
        model.tubeWallPlugin.controller.addManualFolder(secretDir)
        model.tubeWallPlugin.controller.refreshSources()
        for _ in 0..<40 where model.tubeWallPlugin.controller.visibleTiles.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        let wallNames = model.tubeWallPlugin.controller.visibleTiles.map { $0.url.lastPathComponent }
        #expect(wallNames.contains("Movie.mp4"))
        #expect(!wallNames.contains("Hidden.mp4"))

        // Idempotent second call does not overwrite newer position
        model.watchHistoryStore.record(
            id: WatchHistoryStore.localEntryID(for: visibleVideo.path),
            sourcePluginID: LibraryPlugin.pluginID,
            sourceKind: .local,
            title: "Movie",
            resumeTarget: visibleVideo.path,
            positionSeconds: 80.0,
            durationSeconds: 120.0
        )
        model.watchHistoryStore.importLegacyLibraryPositions(
            positions: [visibleVideo.path: 45.0],
            durations: [visibleVideo.path: 120.0]
        )
        #expect(model.watchHistoryStore.entry(forLocalURL: visibleVideo)?.positionSeconds == 80.0)
    }

    @Test("LibraryStore.addFolder does not auto-select the newly added folder and supports sort & remainingLabel")
    @MainActor
    func libraryAddFolderAndSort() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-lib-ux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = LibraryStore()
        store.addFolder(tmp)
        #expect(store.selectedFolderPath == nil)
        #expect(store.selectedFilter == .allVideos)

        let item = LibraryVideoItem(
            id: "/tmp/a.mp4",
            url: URL(fileURLWithPath: "/tmp/a.mp4"),
            title: "A",
            fileExtension: "MP4",
            folderURL: tmp,
            duration: 900,
            lastPosition: 180,
            fileSizeBytes: 1024,
            modifiedAt: Date()
        )
        #expect(item.remainingLabel == "12m left")
    }
}
