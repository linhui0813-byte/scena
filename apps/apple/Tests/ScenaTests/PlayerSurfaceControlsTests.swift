import AppKit
import Foundation
@testable import ScenaApp
import Testing

@Suite("PlayerSurface Controls & Fullscreen Tests")
struct PlayerSurfaceControlsTests {
    @Test("PlayerLayerContainerView routes double-click to onDoubleClick and ignores single-click")
    @MainActor
    func doubleClickTriggersFullscreenOnlyOnDoubleClick() throws {
        let view = PlayerLayerContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        var doubleClickCount = 0
        view.onDoubleClick = { _ in
            doubleClickCount += 1
        }

        let singleClick = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 100, y: 100),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )
        view.mouseDown(with: singleClick)
        #expect(doubleClickCount == 0)

        let doubleClick = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 100, y: 100),
                modifierFlags: [],
                timestamp: 0.1,
                windowNumber: 0,
                context: nil,
                eventNumber: 2,
                clickCount: 2,
                pressure: 1
            )
        )
        view.mouseDown(with: doubleClick)
        #expect(doubleClickCount == 1)
        #expect(view.acceptsFirstResponder)
        #expect(view.acceptsFirstMouse(for: singleClick))
    }

    @Test("PlayerLayerContainerView routes unmodified Spacebar to onPlayPause and passes modified Spacebar through")
    @MainActor
    func spacebarTriggersPlayPause() throws {
        let view = PlayerLayerContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        var playPauseCount = 0
        view.onPlayPause = {
            playPauseCount += 1
        }

        let spaceEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )
        view.keyDown(with: spaceEvent)
        #expect(playPauseCount == 1)

        let cmdSpaceEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0.1,
                windowNumber: 0,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )
        view.keyDown(with: cmdSpaceEvent)
        #expect(playPauseCount == 1)
    }

    @Test("AppModel.toggleFullScreen routes to fullScreenToggleHandler")
    @MainActor
    func appModelToggleFullScreenUsesHandler() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-fs-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-fs-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)
        var calls = 0
        model.fullScreenToggleHandler = { _ in
            calls += 1
        }
        model.toggleFullScreen(in: nil)
        #expect(calls == 1)
    }
}
