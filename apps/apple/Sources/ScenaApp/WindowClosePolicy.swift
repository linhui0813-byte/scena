import AppKit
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

public enum QuitProtectionAction: Equatable, Sendable {
    case hideToTrayAndArm(windowSeconds: TimeInterval)
    case quitNow
}

/// Pure policy guarding `⌘Q` against accidental app termination while preserving explicit menu quits.
public struct QuitProtectionPolicy: Sendable {
    public static let defaultDoublePressWindow: TimeInterval = 1.5
    public let windowSeconds: TimeInterval
    private var armedUntil: TimeInterval?

    public init(windowSeconds: TimeInterval = defaultDoublePressWindow) {
        self.windowSeconds = windowSeconds
    }

    public mutating func handleKeyboardQuit(now: TimeInterval) -> QuitProtectionAction {
        if let armedUntil, now <= armedUntil {
            self.armedUntil = nil
            return .quitNow
        }
        self.armedUntil = now + windowSeconds
        return .hideToTrayAndArm(windowSeconds: windowSeconds)
    }

    public mutating func handleMenuQuit() -> QuitProtectionAction {
        armedUntil = nil
        return .quitNow
    }

    public mutating func reset() {
        armedUntil = nil
    }

    public func isArmed(at now: TimeInterval) -> Bool {
        guard let armedUntil else { return false }
        return now <= armedUntil
    }

    public static func isKeyboardShortcutEvent(
        type: NSEvent.EventType,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String?,
        key: String
    ) -> Bool {
        guard type == .keyDown else { return false }
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        guard relevant == .command else { return false }
        return charactersIgnoringModifiers?.lowercased() == key.lowercased()
    }

    /// Safely checks whether an `NSEvent` is a non-modified `⌘<key>` keyDown event without
    /// touching `charactersIgnoringModifiers` on mouse or system events (which throws in AppKit).
    public static func isKeyboardShortcutEvent(_ event: NSEvent?, key: String) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return isKeyboardShortcutEvent(
            type: event.type,
            modifiers: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            key: key
        )
    }

    /// Safely checks whether an `NSEvent` is an auto-repeated keyDown event.
    public static func isKeyboardRepeatEvent(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        return event.isARepeat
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
