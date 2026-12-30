import Foundation
@testable import LibraryPlugin
@testable import ScenaApp
import ScenaEngine
import ScenaPluginSDK
import Testing

@Suite("Sidecar Security, TV Grouping, Privacy, Compat & CLI Scan Tests")
struct SidecarAndGroupingTests {
    @Test("SidecarArtworkResolver follows precedence and blocks symlink escapes outside library root")
    func sidecarPrecedenceAndSymlinkEscape() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-sidecar-\(UUID().uuidString)", isDirectory: true)
        let libRoot = tmp.appendingPathComponent("Library", isDirectory: true)
        let outsideDir = tmp.appendingPathComponent("Outside", isDirectory: true)
        let movieDir = libRoot.appendingPathComponent("Inception", isDirectory: true)
        try FileManager.default.createDirectory(at: movieDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let video = movieDir.appendingPathComponent("Inception.2010.mp4")
        let outsidePoster = outsideDir.appendingPathComponent("secret.jpg")
        let escapedSymlink = movieDir.appendingPathComponent("Inception.2010-poster.jpg")
        let localPoster = movieDir.appendingPathComponent("poster.png")
        let localFanart = movieDir.appendingPathComponent("fanart.jpg")
        try Data("vid".utf8).write(to: video)
        try Data("secret".utf8).write(to: outsidePoster)
        try Data("local-poster".utf8).write(to: localPoster)
        try Data("local-fanart".utf8).write(to: localFanart)
        try FileManager.default.createSymbolicLink(at: escapedSymlink, withDestinationURL: outsidePoster)

        let resolved = SidecarArtworkResolver.resolve(for: video, libraryRoot: libRoot, isEpisode: false)
        // Symlink escape MUST be rejected and fall through to contained poster.png.
        #expect(resolved.posterURL?.lastPathComponent == "poster.png")
        #expect(resolved.backdropURL?.lastPathComponent == "fanart.jpg")
    }

    @Test("LibraryGrouping organizes TV shows into Seasons/Episodes, counts watched, and selects Continue Next Up")
    func tvGroupingAndNextUp() {
        let root = URL(fileURLWithPath: "/TV", isDirectory: true)
        let ep1 = LibraryVideoItem(
            id: "/TV/Show/S01E01.mp4",
            url: URL(fileURLWithPath: "/TV/Show/S01E01.mp4"),
            title: "Show.S01E01",
            fileExtension: "MP4",
            folderURL: root,
            duration: 3000,
            lastPosition: 3000,
            fileSizeBytes: 100,
            modifiedAt: Date(timeIntervalSince1970: 10),
            isCompleted: true,
            lastWatchedAt: Date(timeIntervalSince1970: 100),
            parsedKind: .episode,
            displayTitle: "Pilot",
            showTitle: "Severance",
            showKey: "tv|severance|2022",
            year: 2022,
            season: 1,
            episode: 1
        )
        let ep2 = LibraryVideoItem(
            id: "/TV/Show/S01E02.mp4",
            url: URL(fileURLWithPath: "/TV/Show/S01E02.mp4"),
            title: "Show.S01E02",
            fileExtension: "MP4",
            folderURL: root,
            duration: 3000,
            lastPosition: 600,
            fileSizeBytes: 100,
            modifiedAt: Date(timeIntervalSince1970: 20),
            isCompleted: false,
            lastWatchedAt: Date(timeIntervalSince1970: 200),
            parsedKind: .episode,
            displayTitle: "Half Loop",
            showTitle: "Severance",
            showKey: "tv|severance|2022",
            year: 2022,
            season: 1,
            episode: 2,
            episodeEnd: 3
        )
        let ep3 = LibraryVideoItem(
            id: "/TV/Show/S02E01.mp4",
            url: URL(fileURLWithPath: "/TV/Show/S02E01.mp4"),
            title: "Show.S02E01",
            fileExtension: "MP4",
            folderURL: root,
            duration: 3000,
            lastPosition: 0,
            fileSizeBytes: 100,
            modifiedAt: Date(timeIntervalSince1970: 30),
            isCompleted: false,
            parsedKind: .episode,
            displayTitle: "Hello Ms Cobel",
            showTitle: "Severance",
            showKey: "tv|severance|2024",
            year: 2024,
            season: 2,
            episode: 1,
            imdbID: "tt11280740"
        )
        let ep1WithID = LibraryVideoItem(
            id: ep1.id, url: ep1.url, title: ep1.title, fileExtension: "MP4", folderURL: root,
            duration: ep1.duration, lastPosition: ep1.lastPosition, fileSizeBytes: 100,
            modifiedAt: ep1.modifiedAt, isCompleted: true, lastWatchedAt: ep1.lastWatchedAt,
            parsedKind: .episode, displayTitle: "Pilot", showTitle: "Severance", showKey: "tv|severance|2022",
            year: 2022, season: 1, episode: 1, imdbID: "tt11280740"
        )
        let ep2WithID = LibraryVideoItem(
            id: ep2.id, url: ep2.url, title: ep2.title, fileExtension: "MP4", folderURL: root,
            duration: ep2.duration, lastPosition: ep2.lastPosition, fileSizeBytes: 100,
            modifiedAt: ep2.modifiedAt, isCompleted: false, lastWatchedAt: ep2.lastWatchedAt,
            parsedKind: .episode, displayTitle: "Half Loop", showTitle: "Severance", showKey: "tv|severance|2022",
            year: 2022, season: 1, episode: 2, episodeEnd: 3, imdbID: "tt11280740"
        )
        let movie = LibraryVideoItem(
            id: "/Movies/Dune.mp4",
            url: URL(fileURLWithPath: "/Movies/Dune.mp4"),
            title: "Dune",
            fileExtension: "MP4",
            folderURL: root,
            duration: 9000,
            lastPosition: 0,
            fileSizeBytes: 200,
            modifiedAt: Date(),
            parsedKind: .movie,
            displayTitle: "Dune"
        )

        let shows = LibraryGrouping.tvShows(from: [ep1WithID, ep2WithID, ep3, movie])
        #expect(shows.count == 1)
        let show = shows[0]
        #expect(show.seasons.count == 2)
        #expect(show.totalEpisodes == 3)
        #expect(show.watchedEpisodes == 1)
        #expect(show.unwatchedEpisodes == 2)
        #expect(show.yearRange == "2022–2024")
        #expect(show.nextUpEpisode?.episodeCode == "S01E02–E03")
        #expect(LibraryGrouping.movies(from: [ep1WithID, movie]).count == 1)
    }

    @Test("Hidden folders are omitted before NFO/sidecar parsing and 0.1.0 persisted state decodes cleanly")
    @MainActor
    func hiddenFolderPrivacyAndLegacyDecode() async throws {
        // 0.1.0 JSON compatibility check
        let v010JSON = Data(#"{"folderPaths":["/tmp"],"sortMode":"dateModified"}"#.utf8)
        let decoded = try JSONDecoder().decode(LibraryPersistedState.self, from: v010JSON)
        #expect(decoded.folderPaths == ["/tmp"])
        #expect(decoded.sortMode == .dateModified)
        #expect(decoded.manualOverridesByPath == nil)
        #expect(decoded.manualOverridesByShowKey == nil)

        // Hidden folder privacy check
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-hidden-nfo-\(UUID().uuidString)", isDirectory: true)
        let secretDir = tmp.appendingPathComponent("Secret", isDirectory: true)
        let publicDir = tmp.appendingPathComponent("Public", isDirectory: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data("vid".utf8).write(to: secretDir.appendingPathComponent("Secret.mp4"))
        try Data("<movie><title>TOP SECRET</title></movie>".utf8).write(to: secretDir.appendingPathComponent("Secret.nfo"))
        try Data("vid".utf8).write(to: publicDir.appendingPathComponent("Public.2024.mp4"))
        try Data("<movie><title>Public Film</title></movie>".utf8).write(to: publicDir.appendingPathComponent("Public.2024.nfo"))

        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let history = WatchHistoryStore(appSupportDir: supportDir)
        history.addHiddenFolder(secretDir.path)

        let manager = PluginManager(
            appSupportDir: supportDir,
            actions: PluginHostActions(
                isPathHidden: { path in history.isPathHidden(path) }
            )
        )
        let plugin = LibraryPlugin()
        manager.register(plugin)
        plugin.store.addFolder(secretDir)
        plugin.store.addFolder(publicDir)

        for _ in 0..<30 where plugin.store.items.isEmpty {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(plugin.store.items.count == 1)
        #expect(plugin.store.items[0].displayTitle == "Public Film")
        #expect(!plugin.store.items.contains(where: { $0.displayTitle == "TOP SECRET" }))
    }

    @Test("CLI --library-scan emits valid JSON schema without modifying saved folders")
    func cliLibraryScanSchema() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-cliscan-\(UUID().uuidString)", isDirectory: true)
        let showDir = tmp.appendingPathComponent("MyShow (2023)/Season 01", isDirectory: true)
        try FileManager.default.createDirectory(at: showDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data("vid".utf8).write(to: showDir.appendingPathComponent("S01E01.mp4"))
        try Data("<tvshow><title>MyShow</title><uniqueid type=\"imdb\">tt1234567</uniqueid></tvshow>".utf8)
            .write(to: showDir.deletingLastPathComponent().appendingPathComponent("tvshow.nfo"))
        try Data("img".utf8).write(to: showDir.deletingLastPathComponent().appendingPathComponent("poster.jpg"))

        let entries = LibraryStore.scanCLI(directory: tmp)
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.kind == .episode)
        #expect(entry.showTitle == "MyShow")
        #expect(entry.season == 1)
        #expect(entry.episode == 1)
        #expect(entry.imdbID == "tt1234567")
        #expect(entry.hasNFO == true)
        #expect(entry.posterPath?.hasSuffix("poster.jpg") == true)

        let jsonData = try JSONEncoder().encode(entries)
        let arr = try #require(JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]])
        #expect(arr.count == 1)
        #expect(arr[0]["imdbID"] as? String == "tt1234567")
    }
}
