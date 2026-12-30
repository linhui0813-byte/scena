import AppKit
import AVFoundation
import AVKit
@testable import ScenaApp
@testable import ScenaDesignSystem
@testable import ScenaEngine
import Testing

@Suite("Native Apple AirPlay Support")
struct AirPlayTests {
    @MainActor
    private final class MinimalDelegateStub: MediaEngineDelegate {
        func engineDidUpdateTime(_ time: Double) {}
        func engineDidUpdateDuration(_ duration: Double) {}
        func engineDidUpdatePlaying(_ isPlaying: Bool) {}
        func engineDidUpdateMetadata(info: MediaInfo, tracks: [MediaTrack]) {}
        func engineDidReachEnd() {}
        func engineDidEncounterError(_ message: String) {}
    }

    @Test("AVFoundationBackend enables allowsExternalPlayback by default")
    @MainActor
    func backendEnablesExternalPlayback() {
        let backend = AVFoundationBackend()
        #expect(backend.player.allowsExternalPlayback)
    }

    @Test("PlaybackSession tracks external playback state and resets on close")
    @MainActor
    func sessionExternalPlaybackLifecycle() {
        let session = PlaybackSession()
        #expect(!session.isExternalPlaybackActive)

        session.setExternalPlaybackActiveForTesting(true)
        #expect(session.isExternalPlaybackActive)

        session.engineDidUpdateExternalPlayback(false)
        #expect(!session.isExternalPlaybackActive)

        session.setExternalPlaybackActiveForTesting(true)
        #expect(session.isExternalPlaybackActive)

        session.close()
        #expect(!session.isExternalPlaybackActive)
    }

    @Test("AVFoundationBackend stop notifies delegate that external playback ended")
    @MainActor
    func backendStopResetsExternalPlayback() {
        final class CaptureDelegate: MediaEngineDelegate {
            var lastExternalPlayback: Bool?
            func engineDidUpdateTime(_ time: Double) {}
            func engineDidUpdateDuration(_ duration: Double) {}
            func engineDidUpdatePlaying(_ isPlaying: Bool) {}
            func engineDidUpdateMetadata(info: MediaInfo, tracks: [MediaTrack]) {}
            func engineDidUpdateExternalPlayback(_ isActive: Bool) { lastExternalPlayback = isActive }
            func engineDidReachEnd() {}
            func engineDidEncounterError(_ message: String) {}
        }

        let backend = AVFoundationBackend()
        let delegate = CaptureDelegate()
        backend.delegate = delegate
        backend.stop()
        #expect(delegate.lastExternalPlayback == false)
    }

    @Test("MediaEngineDelegate default extension supports minimal stubs")
    @MainActor
    func delegateDefaultNoOpCompiles() {
        let stub = MinimalDelegateStub()
        stub.engineDidUpdateExternalPlayback(true)
        stub.engineDidUpdateExternalPlayback(false)
    }

    @Test("AirPlayRoutePickerButton configures AVRoutePickerView for video and audio-only")
    @MainActor
    func routePickerConfiguresPlayerAndStyle() {
        let player = AVPlayer()
        let videoPicker = AVRoutePickerView()
        let videoButton = AirPlayRoutePickerButton(player: player, isAudioOnly: false)
        AirPlayRoutePickerButton.configure(videoPicker, player: player, isAudioOnly: videoButton.isAudioOnly)

        #expect(videoPicker.player === player)
        #expect(!videoButton.isAudioOnly)
        #expect(!videoPicker.isRoutePickerButtonBordered)
        #expect(videoPicker.routePickerButtonColor(for: .active) == .controlAccentColor)
        #expect(videoPicker.routePickerButtonColor(for: .normal) == .labelColor)
        #expect(videoPicker.toolTip == ScenaLocalized.actionAirPlay)
        #expect(!(videoPicker.accessibilityLabel() ?? "").isEmpty)

        let audioPicker = AVRoutePickerView()
        let audioButton = AirPlayRoutePickerButton(
            player: player,
            isAudioOnly: true,
            controlSize: ScenaTokens.Space.miniControlSize,
            normalColor: .secondaryLabelColor
        )
        AirPlayRoutePickerButton.configure(
            audioPicker,
            player: player,
            isAudioOnly: audioButton.isAudioOnly,
            normalColor: audioButton.normalColor,
            activeColor: audioButton.activeColor
        )

        #expect(audioPicker.player === player)
        #expect(audioButton.isAudioOnly)
        #expect(!audioPicker.isRoutePickerButtonBordered)
        #expect(audioPicker.routePickerButtonColor(for: .normal) == .secondaryLabelColor)
        #expect(audioPicker.routePickerButtonColor(for: .active) == .controlAccentColor)
    }

    @Test("AirPlay localized strings are present and non-empty")
    func airPlayLocalizedStringsPresent() {
        #expect(!ScenaLocalized.actionAirPlay.isEmpty)
        #expect(!ScenaLocalized.airplayActiveTitle.isEmpty)
        #expect(!ScenaLocalized.airplayExternalSubtitleNote.isEmpty)
    }
}
