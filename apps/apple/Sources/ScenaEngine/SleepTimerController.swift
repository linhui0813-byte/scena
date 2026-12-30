import Foundation
import Observation

public enum SleepTimerPreset: Equatable, Hashable, Sendable, Identifiable {
    case off
    case minutes(Int)
    case endOfCurrentItem

    public static let menuPresets: [SleepTimerPreset] = [
        .off,
        .minutes(15),
        .minutes(30),
        .minutes(45),
        .minutes(60),
        .endOfCurrentItem
    ]

    public var id: String {
        switch self {
        case .off: return "off"
        case .minutes(let m): return "minutes-\(m)"
        case .endOfCurrentItem: return "end-of-item"
        }
    }

    public var durationSeconds: TimeInterval? {
        switch self {
        case .off, .endOfCurrentItem:
            return nil
        case .minutes(let m):
            return TimeInterval(max(1, m) * 60)
        }
    }
}

/// One-shot sleep timer using a single `Task.sleep` until the final 5-second volume fade.
/// Zero background polling timers; restores user volume after fading out or cancelling.
@MainActor
@Observable
public final class SleepTimerController {
    public static let defaultFadeDurationSeconds: TimeInterval = 5.0
    public static let defaultFadeSteps: Int = 20

    public typealias SleepFn = @Sendable (Duration) async throws -> Void
    public typealias NowFn = @Sendable () -> Date

    public private(set) var activePreset: SleepTimerPreset = .off
    public private(set) var fireDate: Date?
    public private(set) var isFading: Bool = false

    public var isActive: Bool { activePreset != .off }

    public var onReadVolume: () -> Double = { 1.0 }
    public var onApplyFadeVolume: (Double) -> Void = { _ in }
    public var onRestoreVolume: (Double) -> Void = { _ in }
    public var shouldFade: () -> Bool = { true }
    public var onExpire: () -> Void = {}

    @ObservationIgnored
    private let fadeDurationSeconds: TimeInterval
    @ObservationIgnored
    private let fadeSteps: Int
    @ObservationIgnored
    private let sleepFn: SleepFn
    @ObservationIgnored
    private let nowFn: NowFn
    @ObservationIgnored
    private var timerTask: Task<Void, Never>?
    @ObservationIgnored
    private var generation: Int = 0
    @ObservationIgnored
    private var savedVolumeBeforeFade: Double?
    @ObservationIgnored
    private var userModifiedVolumeDuringFade: Bool = false

    public init(
        fadeDurationSeconds: TimeInterval = SleepTimerController.defaultFadeDurationSeconds,
        fadeSteps: Int = SleepTimerController.defaultFadeSteps,
        now: @escaping NowFn = { Date() },
        sleep: @escaping SleepFn = { try await Task.sleep(for: $0) }
    ) {
        self.fadeDurationSeconds = max(0, fadeDurationSeconds)
        self.fadeSteps = max(1, fadeSteps)
        self.nowFn = now
        self.sleepFn = sleep
    }

    isolated deinit {
        timerTask?.cancel()
    }

    public func remainingSeconds(at now: Date? = nil) -> TimeInterval? {
        guard let fireDate else { return nil }
        return max(0, fireDate.timeIntervalSince(now ?? nowFn()))
    }

    public func setPreset(_ preset: SleepTimerPreset, durationOverrideSeconds: TimeInterval? = nil) {
        cancel(restoreVolumeIfFading: true)
        guard preset != .off else { return }

        activePreset = preset
        if preset == .endOfCurrentItem {
            fireDate = nil
            return
        }

        let totalSeconds = max(0, durationOverrideSeconds ?? preset.durationSeconds ?? 0)
        guard totalSeconds > 0 else {
            activePreset = .off
            return
        }
        fireDate = nowFn().addingTimeInterval(totalSeconds)
        generation += 1
        let expectedGen = generation
        let effectiveFade = totalSeconds >= fadeDurationSeconds * 2
            ? fadeDurationSeconds
            : min(fadeDurationSeconds, totalSeconds * 0.5)
        let waitBeforeFade = max(0, totalSeconds - effectiveFade)
        let steps = max(1, fadeSteps)
        let stepSeconds = effectiveFade > 0 ? effectiveFade / Double(steps) : 0

        timerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if waitBeforeFade > 0 {
                    try await self.sleepFn(.nanoseconds(Int64(waitBeforeFade * 1_000_000_000)))
                }
                guard !Task.isCancelled, self.generation == expectedGen else { return }

                if effectiveFade > 0 && self.shouldFade() {
                    let initialVolume = self.onReadVolume()
                    self.savedVolumeBeforeFade = initialVolume
                    self.userModifiedVolumeDuringFade = false
                    self.isFading = true
                    for step in 1...steps {
                        try await self.sleepFn(.nanoseconds(Int64(stepSeconds * 1_000_000_000)))
                        guard !Task.isCancelled, self.generation == expectedGen else { return }
                        if self.userModifiedVolumeDuringFade {
                            break
                        }
                        let fraction = 1.0 - (Double(step) / Double(steps))
                        self.onApplyFadeVolume(max(0, initialVolume * fraction))
                    }
                }

                guard !Task.isCancelled, self.generation == expectedGen else { return }
                let restoreTarget = self.userModifiedVolumeDuringFade ? nil : self.savedVolumeBeforeFade
                self.savedVolumeBeforeFade = nil
                self.userModifiedVolumeDuringFade = false
                self.isFading = false
                self.activePreset = .off
                self.fireDate = nil
                self.timerTask = nil
                self.onExpire()
                if let restoreTarget {
                    self.onRestoreVolume(restoreTarget)
                }
            } catch {
                // Cancelled cleanly — volume restoration is handled by cancel().
            }
        }
    }

    /// Aborts fade attenuation and prevents restoring a stale pre-fade volume when the user adjusts volume manually.
    public func noteUserAdjustedVolume() {
        guard isFading else { return }
        userModifiedVolumeDuringFade = true
        savedVolumeBeforeFade = nil
    }

    public func cancel(restoreVolumeIfFading: Bool = true) {
        timerTask?.cancel()
        timerTask = nil
        generation += 1
        let restoreTarget = userModifiedVolumeDuringFade ? nil : savedVolumeBeforeFade
        savedVolumeBeforeFade = nil
        userModifiedVolumeDuringFade = false
        let wasFading = isFading
        isFading = false
        activePreset = .off
        fireDate = nil
        if restoreVolumeIfFading && wasFading, let restoreTarget {
            onRestoreVolume(restoreTarget)
        }
    }

    /// Invoked when the current media item finishes naturally.
    /// Returns `true` if the sleep timer stopped playback (preventing auto-next or repeat).
    public func handleItemDidReachEnd() -> Bool {
        guard activePreset == .endOfCurrentItem else { return false }
        cancel(restoreVolumeIfFading: false)
        onExpire()
        return true
    }
}
