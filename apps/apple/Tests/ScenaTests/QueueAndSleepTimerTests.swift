import Foundation
import Testing
@testable import PodcastsPlugin
@testable import ScenaEngine

@Suite("Editable Queue, Repeat/Shuffle, Sleep Timer & Per-Show Podcast Speed Tests")
struct QueueAndSleepTimerTests {
    private func makeQueueURLs(_ names: [String], dir: String = "/tmp/scena-q") -> [URL] {
        names.map { URL(fileURLWithPath: "\(dir)/\($0)") }
    }

    @Test("Move, remove, and append preserve current item pointer cleanly")
    @MainActor
    func moveRemoveAndAppend() {
        let queue = PlaybackQueue(autoNextEnabled: true)
        let urls = makeQueueURLs(["ep1.mp4", "ep2.mp4", "ep3.mp4", "ep4.mp4"])
        queue.setExplicitItems(urls, startAt: 1) // ep2 is current
        #expect(queue.currentItem?.title == "ep2")

        // Move ep4 (index 3) to index 0 -> current item ep2 shifts to index 2
        queue.move(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        #expect(queue.items.map(\.title) == ["ep4", "ep1", "ep2", "ep3"])
        #expect(queue.currentItem?.title == "ep2")
        #expect(queue.currentIndex == 2)

        // Remove ep1 (index 1, before current) -> ep2 stays current at index 1
        let ep1ID = queue.items[1].id
        queue.remove(id: ep1ID)
        #expect(queue.items.map(\.title) == ["ep4", "ep2", "ep3"])
        #expect(queue.currentItem?.title == "ep2")
        #expect(queue.currentIndex == 1)

        // Append ep5
        queue.append(PlaybackQueueItem(url: URL(fileURLWithPath: "/tmp/scena-q/ep5.mp4")))
        #expect(queue.items.count == 4)
        #expect(queue.items.last?.title == "ep5")
    }

    @Test("Shuffle visits every item once deterministically and restores original order when toggled off")
    @MainActor
    func shuffleAndRestore() {
        let queue = PlaybackQueue(autoNextEnabled: true)
        let names = (1...8).map { "track-\($0).mp3" }
        queue.setExplicitItems(makeQueueURLs(names), startAt: 2)
        let originalTitles = queue.items.map(\.title)
        let currentBefore = queue.currentItem?.id

        queue.setShuffleEnabled(true, seed: 42)
        #expect(queue.shuffleEnabled == true)
        #expect(queue.items.first?.id == currentBefore)
        #expect(Set(queue.items.map(\.title)) == Set(originalTitles))
        #expect(queue.items.count == originalTitles.count)
        #expect(queue.items.map(\.title) != originalTitles)

        queue.setShuffleEnabled(false)
        #expect(queue.shuffleEnabled == false)
        #expect(queue.items.map(\.title) == originalTitles)
        #expect(queue.currentItem?.id == currentBefore)
    }

    @Test("Repeat modes (.off / .all / .one) and Sleep Timer end-of-item work cleanly")
    @MainActor
    func repeatModesAndEndOfItemSleep() {
        let urls = makeQueueURLs(["a.mp4", "b.mp4"])
        let session = PlaybackSession(defaultAutoNext: true)
        session.queue.setExplicitItems(urls, startAt: 1)

        var jumped: [String] = []
        session.onQueueJump = { jumped.append($0.title) }

        // .off at end stops
        session.repeatMode = .off
        session.engineDidReachEnd()
        #expect(jumped.isEmpty)

        // .all wraps from last to first
        session.repeatMode = .all
        session.engineDidReachEnd()
        #expect(jumped == ["a"])

        // .one restarts current item (does not jump)
        session.repeatMode = .one
        #expect(session.loopEnabled == true)
        session.engineDidReachEnd()
        #expect(jumped == ["a"])

        // End-of-current-item Sleep Timer overrides repeat .one
        var expiredCount = 0
        let sleepTimer = SleepTimerController()
        sleepTimer.onExpire = { expiredCount += 1 }
        sleepTimer.setPreset(.endOfCurrentItem)
        session.onShouldStopAtEnd = { sleepTimer.handleItemDidReachEnd() }

        session.engineDidReachEnd()
        #expect(expiredCount == 1)
        #expect(sleepTimer.activePreset == .off)
        #expect(jumped == ["a"])
    }

    @Test("Private hidden-folder queue never leaks persistableSnapshot after append/move")
    @MainActor
    func privateQueueIsolation() {
        let queue = PlaybackQueue()
        let hiddenDir = "/tmp/scena-secret-folder"
        queue.setExplicitItems(
            makeQueueURLs(["s1.mp4", "s2.mp4"], dir: hiddenDir),
            startAt: 0,
            hiddenFolderPaths: [hiddenDir]
        )
        #expect(queue.isCurrentSessionPrivate == true)
        queue.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(queue.persistableSnapshot().isEmpty)
    }

    @Test("SleepTimerController fires one-shot fade, pauses, and restores original volume")
    @MainActor
    func sleepTimerFadeAndRestore() async {
        final class DurationLog: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Duration] = []
            func append(_ d: Duration) {
                lock.lock()
                values.append(d)
                lock.unlock()
            }
            func snapshot() -> [Duration] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }
        let clock = Date(timeIntervalSince1970: 1_000)
        let recordedDurations = DurationLog()
        var appliedVolumes: [Double] = []
        var restoredVolume: Double?
        var expireCount = 0

        let timer = SleepTimerController(
            fadeDurationSeconds: 5.0,
            fadeSteps: 4,
            now: { clock },
            sleep: { duration in
                recordedDurations.append(duration)
            }
        )
        timer.onReadVolume = { 0.8 }
        timer.onApplyFadeVolume = { appliedVolumes.append($0) }
        timer.onRestoreVolume = { restoredVolume = $0 }
        timer.onExpire = { expireCount += 1 }

        timer.setPreset(.minutes(15), durationOverrideSeconds: 20.0)
        #expect(timer.isActive == true)
        #expect(timer.remainingSeconds(at: clock) == 20.0)

        for _ in 0..<20 where timer.isActive {
            await Task.yield()
        }

        // First sleep is single one-shot 15s wait (20 - 5), followed by 4 fade steps of 1.25s
        let durations = recordedDurations.snapshot()
        #expect(durations.count == 5)
        #expect(durations.first == .nanoseconds(15_000_000_000))
        #expect(appliedVolumes.count == 4)
        #expect((appliedVolumes.last ?? 1.0) == 0.0)
        #expect(expireCount == 1)
        #expect(restoredVolume == 0.8)
        #expect(timer.isActive == false)
    }

    @Test("PodcastShow backward-compatible decoding defaults preferredPlaybackRate to nil and persists updates")
    @MainActor
    func podcastPerShowSpeedPersistence() throws {
        // Legacy Cycle 1 JSON without preferredPlaybackRate or isLocalFixture
        let legacyJSON = """
        {
          "id": "pod-legacy",
          "feedURL": "https://example.com/rss.xml",
          "title": "Legacy Show",
          "author": "Host",
          "summary": "Summary",
          "episodes": []
        }
        """
        let decoded = try JSONDecoder().decode(PodcastShow.self, from: Data(legacyJSON.utf8))
        #expect(decoded.preferredPlaybackRate == nil)
        #expect(decoded.isLocalFixture == false)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-pod-speed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = PodcastStore(storageDirectory: tmp)
        _ = try store.addAndRefreshParsedShow(decoded)
        store.setPreferredPlaybackRate(1.5, forShowID: decoded.id)

        let reloaded = PodcastStore(storageDirectory: tmp)
        #expect(reloaded.shows.first?.preferredPlaybackRate == 1.5)
    }
}
