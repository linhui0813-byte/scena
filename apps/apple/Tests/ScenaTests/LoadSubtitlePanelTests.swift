import AppKit
import Foundation
@testable import ScenaApp
import ScenaDesignSystem
import ScenaEngine
import Testing
import UniformTypeIdentifiers

@Suite("Load Subtitle & NSOpenPanel Hardening (#3642)")
struct LoadSubtitlePanelTests {
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suite = "com.scenaplayer.tests.subpanel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test("supportedSubtitleContentTypes resolves deduplicated UTIs covering srt, vtt, ass, and ssa")
    @MainActor
    func supportedSubtitleContentTypesCoversAllExtensions() {
        let types = AppModel.supportedSubtitleContentTypes()
        #expect(!types.isEmpty)

        // Must be deduplicated by identifier.
        let identifiers = types.map(\.identifier)
        #expect(identifiers.count == Set(identifiers).count)

        for ext in ["srt", "vtt", "ass", "ssa"] {
            let expected = Set(
                UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil).map(\.identifier)
            )
            let fallback = UTType(filenameExtension: ext)?.identifier
            let expectedAll = fallback.map { expected.union([$0]) } ?? expected
            #expect(!expectedAll.isEmpty, "Expected at least one UTI for .\(ext)")
            #expect(
                expectedAll.isSubset(of: Set(identifiers)),
                "supportedSubtitleContentTypes() must include all UTIs for .\(ext)"
            )
        }
    }

    @Test("loadSubtitle loads a temporary .srt file, selects external track, updates cue text, and emits OSD/status")
    @MainActor
    func loadSubtitleLoadsSRTAndRendersCue() throws {
        let dir = try Self.makeTempDir("scena-load-srt")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let srtURL = dir.appendingPathComponent("sample.srt")
        let srtBody = """
        1
        00:00:01,000 --> 00:00:05,000
        Hello from Scena subtitle test!
        """
        try Data(srtBody.utf8).write(to: srtURL)

        let app = AppModel(arguments: ["scena"], appSupportDir: dir, userDefaults: defaults)
        defer { app.shutdown() }

        app.loadSubtitle(url: srtURL)

        guard case .external(let trackID) = app.session.subtitleSelection else {
            Issue.record("Expected external subtitle selection, got \(app.session.subtitleSelection)")
            return
        }
        let loadedTrack = try #require(app.session.externalSubtitles.first(where: { $0.id == trackID }))
        #expect(loadedTrack.displayName.contains("sample"))

        app.session.engineDidUpdateTime(2.0)
        #expect(app.session.activeSubtitleText == "Hello from Scena subtitle test!")

        #expect(app.statusMessage?.contains(ScenaLocalized.subtitleLoaded) == true)
        #expect(app.statusMessage?.contains(loadedTrack.displayName) == true)
        #expect(app.osdMessage?.text == app.statusMessage)
    }

    @Test("promptLoadSubtitle locks HUD synchronously, defers presentation, configures directory/UTIs, and unlocks on cancel and OK")
    @MainActor
    func promptLoadSubtitleDeferAndHUDLockLifecycle() async throws {
        let dir = try Self.makeTempDir("scena-prompt-sub")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let mediaURL = dir.appendingPathComponent("movie.mp4")
        let srtURL = dir.appendingPathComponent("movie.srt")
        try Data("video".utf8).write(to: mediaURL)
        try Data("""
        1
        00:00:00,500 --> 00:00:03,000
        Deferred panel subtitle
        """.utf8).write(to: srtURL)

        let app = AppModel(arguments: ["scena"], appSupportDir: dir, userDefaults: defaults)
        defer { app.shutdown() }
        app.session.open(url: mediaURL, autoPlay: false)

        var presenterCalls = 0
        var capturedPanel: NSOpenPanel?
        var capturedCompletion: (@MainActor (NSApplication.ModalResponse, [URL]) -> Void)?
        app.openPanelPresenter = { panel, completion in
            presenterCalls += 1
            capturedPanel = panel
            capturedCompletion = completion
        }

        // 1. Synchronous call locks HUD immediately and defers presentation onto the next main-queue turn.
        app.promptLoadSubtitle()
        #expect(app.hudInteractionLocks.contains("open-panel-subtitle"))
        #expect(presenterCalls == 0)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(presenterCalls == 1)
        let panel = try #require(capturedPanel)
        #expect(panel.directoryURL?.standardizedFileURL == dir.standardizedFileURL)
        #expect(Set(panel.allowedContentTypes.map(\.identifier)) == Set(AppModel.supportedSubtitleContentTypes().map(\.identifier)))

        // 2. Cancel unlocks HUD cleanly without mutating subtitle selection.
        let cancelCompletion = try #require(capturedCompletion)
        cancelCompletion(.cancel, [])
        #expect(!app.hudInteractionLocks.contains("open-panel-subtitle"))
        #expect(app.session.subtitleSelection == .off)

        // 3. OK unlocks HUD cleanly and loads the chosen .srt file.
        capturedCompletion = nil
        app.promptLoadSubtitle()
        #expect(app.hudInteractionLocks.contains("open-panel-subtitle"))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(presenterCalls == 2)
        let okCompletion = try #require(capturedCompletion)
        okCompletion(.OK, [srtURL])
        #expect(!app.hudInteractionLocks.contains("open-panel-subtitle"))
        guard case .external(let loadedID) = app.session.subtitleSelection else {
            Issue.record("Expected external subtitle selection after OK, got \(app.session.subtitleSelection)")
            return
        }
        #expect(app.session.externalSubtitles.contains(where: { $0.id == loadedID }))
    }
}
