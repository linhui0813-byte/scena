import Foundation
import ScenaDesignSystem

public struct WindowCloseDecision: Equatable, Sendable {
    public let pauseCinema: Bool
    public let pauseTubeWall: Bool
    public let pauseVideoWebChannels: Bool
}

/// Pure policy executed when the `"main"` window closes (`⌘W` / red button).
/// Kills ghost video playback while allowing audio-only listening and active Mini-Player handoffs to continue.
public enum WindowClosePolicy {
    public static func resolve(
        isAudioOnly: Bool,
        isPrivateSession: Bool,
        hasMiniPlayer: Bool
    ) -> WindowCloseDecision {
        if hasMiniPlayer {
            return WindowCloseDecision(
                pauseCinema: false,
                pauseTubeWall: true,
                pauseVideoWebChannels: true
            )
        }
        let keepCinemaAudio = isAudioOnly && !isPrivateSession
        return WindowCloseDecision(
            pauseCinema: !keepCinemaAudio,
            pauseTubeWall: true,
            pauseVideoWebChannels: true
        )
    }
}

/// Pure helper computing active-source Playback menu labels and enablement consistently.
public struct PlaybackMenuState: Equatable, Sendable {
    public let isPlaying: Bool
    public let canTogglePlayPause: Bool
    public let isMuted: Bool
    public let hasCinemaMedia: Bool
    public let canAdjustSubtitleDelay: Bool

    public var playPauseTitle: String {
        isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay
    }

    public var muteTitle: String {
        isMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute
    }

    public init(
        isAnyPlaying: Bool,
        canTogglePlayPause: Bool,
        isActiveMuted: Bool,
        hasCinemaMedia: Bool,
        primarySubtitleActive: Bool,
        secondarySubtitleActive: Bool
    ) {
        self.isPlaying = isAnyPlaying
        self.canTogglePlayPause = canTogglePlayPause
        self.isMuted = isActiveMuted
        self.hasCinemaMedia = hasCinemaMedia
        self.canAdjustSubtitleDelay = primarySubtitleActive || secondarySubtitleActive
    }
}
