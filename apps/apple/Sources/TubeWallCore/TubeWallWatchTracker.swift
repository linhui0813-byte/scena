import Foundation

/// Pure-Swift gate ensuring TubeWall only logs a tile to Recently Watched after it has
/// held Hero focus while playing for at least `minimumWatchSeconds` (default 10s).
/// Passive wall tiles and brief glimpses are never recorded.
public struct TubeWallWatchTracker: Sendable {
    public let minimumWatchSeconds: Double
    public let sampleIntervalSeconds: Double

    public private(set) var activeHeroID: String?
    public private(set) var accumulatedSeconds: Double = 0
    private var lastReportedAtSeconds: Double?

    public init(minimumWatchSeconds: Double = 10.0, sampleIntervalSeconds: Double = 5.0) {
        self.minimumWatchSeconds = max(1.0, minimumWatchSeconds)
        self.sampleIntervalSeconds = max(1.0, sampleIntervalSeconds)
    }

    public mutating func setHero(_ heroID: String?) {
        guard heroID != activeHeroID else { return }
        activeHeroID = heroID
        accumulatedSeconds = 0
        lastReportedAtSeconds = nil
    }

    /// Advances active hero watch time by `deltaSeconds` and returns `true` when the caller
    /// should emit a Recently Watched update for `activeHeroID`.
    public mutating func tick(
        heroID: String?,
        isStageActive: Bool,
        isHeroPlaying: Bool,
        deltaSeconds: Double
    ) -> Bool {
        setHero(heroID)
        guard isStageActive, isHeroPlaying, heroID != nil, deltaSeconds.isFinite, deltaSeconds > 0 else {
            return false
        }
        accumulatedSeconds += deltaSeconds
        guard accumulatedSeconds >= minimumWatchSeconds else {
            return false
        }
        if let last = lastReportedAtSeconds, (accumulatedSeconds - last) < sampleIntervalSeconds {
            return false
        }
        lastReportedAtSeconds = accumulatedSeconds
        return true
    }
}
