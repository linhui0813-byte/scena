import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
public final class PlaybackSession {
    public private(set) var currentURL: URL?
    public private(set) var title: String = "No Media"
    private var explicitDisplayTitle: String?
    public private(set) var isPlaying: Bool = false
    public private(set) var isExternalPlaybackActive: Bool = false
    public private(set) var isSwitchingMedia: Bool = false
    public private(set) var isBuffering: Bool = false
    public private(set) var bufferingProgress: Double?
    public private(set) var shouldShowBufferingIndicator: Bool = false
    public private(set) var hasRenderedFirstVideoFrame: Bool = false
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var rate: Double
    public private(set) var volume: Double
    public private(set) var fadeGain: Double = 1.0
    public private(set) var isMuted: Bool = false
    public var repeatMode: PlaybackRepeatMode {
        didSet {
            if queue.repeatMode != repeatMode {
                queue.repeatMode = repeatMode
            }
        }
    }
    /// Back-compatible wrapper mapping `true` <-> `.one` and `false` <-> `.off`.
    public var loopEnabled: Bool {
        get { repeatMode == .one }
        set { repeatMode = newValue ? .one : .off }
    }
    public private(set) var selectedAudioOutputDeviceUID: String?
    public private(set) var backendKind: BackendKind = .avFoundation
    /// Alias matching unified cross-platform API; backed by `@Observable` `backendKind`.
    public var activeBackendKind: BackendKind { backendKind }
    public private(set) var mediaInfo: MediaInfo?
    public private(set) var artworkData: Data?
    public private(set) var tracks: [MediaTrack] = []
    public private(set) var audioTracks: [AudioTrackOption] = []
    public private(set) var embeddedSubtitles: [EmbeddedSubtitleOption] = []
    public private(set) var externalSubtitles: [ExternalSubtitleTrack] = []
    public private(set) var subtitleSelection: SubtitleSelection = .off
    public private(set) var secondarySubtitleSelection: SubtitleSelection = .off
    public private(set) var subtitleOffset: Double = 0
    public private(set) var secondarySubtitleOffset: Double = 0
    public private(set) var activeSubtitleText: String?
    public private(set) var activeSecondaryCueText: String?
    public private(set) var secondarySubtitleWarning: String?
    public private(set) var chapters: [MediaChapter] = []
    public var videoTransform: VideoTransform = .identity
    public var abLoop: ABLoopRange = ABLoopRange()
    public private(set) var audioDSPSettings: AudioDSPSettings
    public private(set) var audioDSPAvailable: Bool = false
    public private(set) var audioDSPUnavailableReason: String?
    public private(set) var statusError: String?

    public let queue: PlaybackQueue
    public let scrubThumbnails: ScrubThumbnailProvider
    public let bandwidthMemory: BandwidthMemoryStore
    public let avBackend: AVFoundationBackend
    public let mpvBackend: LibMPVBackend
    private var activeBackend: any MediaEngine
    private var mediaGeneration: Int = 0
    private var mpvFallbackGeneration: Int?
    private var lastRequestedAutoPlay: Bool = false
    private var lastRequestedHTTPHeaders: [String: String]?
    private var subtitleLoadGeneration: Int = 0
    private var secondarySubtitleLoadGeneration: Int = 0
    private var sidecarDiscoveryTask: Task<Void, Never>?
    private var bufferingDelayTask: Task<Void, Never>?
    private var lastPreconnectedKey: String?
    private var discoveredSidecars: [DiscoveredSubtitle] = []
    private var didFinishTrackInspection: Bool = false
    private var didFinishSidecarDiscovery: Bool = false
    private var initialActiveEmbeddedSubtitleID: String?
    private var userDidSelectSubtitle: Bool = false
    private var lastActiveSubtitleSelection: SubtitleSelection?
    private var preciseCurrentTime: Double = 0
    private var visibleTimeConsumers: Set<String> = []
    private var hasTimeConsumerTracking: Bool = false

    public var isTimeDisplayVisible: Bool {
        !hasTimeConsumerTracking || !visibleTimeConsumers.isEmpty
    }

    public func setTimeDisplayVisible(_ visible: Bool, for consumerID: String) {
        hasTimeConsumerTracking = true
        let wasVisible = !visibleTimeConsumers.isEmpty
        if visible {
            visibleTimeConsumers.insert(consumerID)
        } else {
            visibleTimeConsumers.remove(consumerID)
        }
        if visible && !wasVisible && currentTime != preciseCurrentTime {
            currentTime = preciseCurrentTime
        }
    }

    public var onMediaChanged: ((URL?) -> Void)?
    public var onPositionSample: ((URL, Double, Double) -> Void)?
    public var onWillPlay: (() -> Void)?
    public var onPlayingChanged: ((Bool) -> Void)?
    public var onBeforeMediaSwitch: ((URL, Double, Double) -> Void)?
    public var onQueueJump: ((PlaybackQueueItem) -> Void)?
    public var onPreconnectNextRemoteURL: ((URL) -> Void)?
    public var onNowPlayingStateChanged: (() -> Void)?
    public var onAudioDSPSettingsChanged: ((AudioDSPSettings) -> Void)?
    public var onUserVolumeChanged: (() -> Void)?
    public var onShouldStopAtEnd: (() -> Bool)?
    public var hiddenFolderPathsProvider: () -> [String] = { [] }

    public var avPlayer: AVPlayer {
        avBackend.player
    }

    public var backendName: String {
        backendKind.rawValue
    }

    public var mediaSummaryLabel: String {
        TrackLanguageFormatter.mediaSummaryLabel(
            info: mediaInfo,
            tracks: tracks,
            fallbackBackendLabel: backendName
        )
    }

    public var hasAnySubtitles: Bool {
        !embeddedSubtitles.isEmpty || !externalSubtitles.isEmpty
    }

    public var activeSubtitleDisplayName: String? {
        switch subtitleSelection {
        case .off:
            return nil
        case .embedded(let id):
            return embeddedSubtitles.first(where: { $0.id == id })?.displayName
        case .external(let id):
            return externalSubtitles.first(where: { $0.id == id })?.displayName
        }
    }

    public var formattedSubtitleOffset: String {
        if abs(subtitleOffset) < 0.005 {
            return "0.0s"
        }
        return String(format: "%+.1fs", subtitleOffset)
    }

    public var formattedSecondarySubtitleOffset: String {
        if abs(secondarySubtitleOffset) < 0.005 {
            return "0.0s"
        }
        return String(format: "%+.1fs", secondarySubtitleOffset)
    }

    public var activeChapter: MediaChapter? {
        chapters.last(where: { preciseCurrentTime >= $0.startTime })
    }

    public func chapter(at time: Double) -> MediaChapter? {
        chapters.first(where: { $0.contains(time: time) }) ?? chapters.last(where: { time >= $0.startTime })
    }

    public var naturalVideoAspectRatio: Double? {
        (backendKind == .libmpv) ? mpvBackend.naturalVideoAspectRatio : avBackend.naturalVideoAspectRatio
    }

    public var isAudioOnly: Bool {
        guard let url = currentURL else { return false }
        if tracks.contains(where: { $0.kind == .video }) {
            return false
        }
        return tracks.contains(where: { $0.kind == .audio })
            || PlaybackFormatSupport.isAudioOnlyExtension(url.pathExtension)
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return max(0, min(1, currentTime / duration))
    }

    public init(
        defaultRate: Double = 1.0,
        defaultVolume: Double = 0.85,
        defaultLoop: Bool = false,
        defaultAutoNext: Bool = true,
        initialAudioDSP: AudioDSPSettings? = nil,
        mpvSearchPaths: [String] = LibMPVLoader.defaultSearchPaths(),
        bandwidthMemory: BandwidthMemoryStore = BandwidthMemoryStore()
    ) {
        let clampedRate = PlaybackRatePreset.clamp(defaultRate)
        let dsp = initialAudioDSP ?? AudioDSPSettings(volume: defaultVolume)
        self.rate = clampedRate
        self.volume = dsp.volume
        self.audioDSPSettings = dsp
        let initialRepeat: PlaybackRepeatMode = defaultLoop ? .one : .off
        self.repeatMode = initialRepeat
        self.queue = PlaybackQueue(autoNextEnabled: defaultAutoNext, repeatMode: initialRepeat)
        self.scrubThumbnails = ScrubThumbnailProvider()
        self.bandwidthMemory = bandwidthMemory
        self.avBackend = AVFoundationBackend()
        self.mpvBackend = LibMPVBackend(searchPaths: mpvSearchPaths)
        self.activeBackend = avBackend

        self.avBackend.estimatedBitrateProvider = { [weak self] url in
            self?.bandwidthMemory.estimatedBitrateBps(for: url.host)
        }
        self.mpvBackend.estimatedBitrateProvider = { [weak self] url in
            self?.bandwidthMemory.estimatedBitrateBps(for: url.host)
        }
        self.avBackend.applyAudioDSPSettings(dsp)
        self.avBackend.delegate = self
        self.mpvBackend.delegate = self
    }

    public func open(
        url: URL,
        autoPlay: Bool = true,
        startAt: Double? = nil,
        displayTitle: String? = nil,
        httpHeaders: [String: String]? = nil,
        preserveExplicitQueue: Bool = false
    ) {
        statusError = nil
        if let previousURL = currentURL {
            onBeforeMediaSwitch?(previousURL, preciseCurrentTime, duration)
        }
        let targetBackend = PlaybackFormatSupport.preferredBackend(for: url)
        if activeBackend.backendKind != targetBackend {
            activeBackend.stop()
        }
        backendKind = targetBackend
        activeBackend = (targetBackend == .libmpv) ? mpvBackend : avBackend

        let cleanedTitle = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String
        if let cleanedTitle, !cleanedTitle.isEmpty {
            resolvedTitle = cleanedTitle
            explicitDisplayTitle = cleanedTitle
        } else {
            let stem = url.deletingPathExtension().lastPathComponent
            resolvedTitle = (!stem.isEmpty && stem != "/") ? stem : (url.host ?? url.absoluteString)
            explicitDisplayTitle = nil
        }

        let effectiveStartAt: Double?
        if let startAt, startAt.isFinite, startAt > 1 {
            effectiveStartAt = startAt
        } else {
            effectiveStartAt = nil
        }
        resetSubtitleAndTrackState()
        clearBufferingState()
        hasRenderedFirstVideoFrame = PlaybackFormatSupport.isAudioOnlyExtension(url.pathExtension)
        lastPreconnectedKey = nil
        chapters = []
        abLoop.clear()
        audioDSPAvailable = false
        audioDSPUnavailableReason = nil
        mediaGeneration += 1
        let generation = mediaGeneration
        mpvFallbackGeneration = nil
        lastRequestedAutoPlay = autoPlay
        lastRequestedHTTPHeaders = httpHeaders

        currentURL = url
        title = resolvedTitle
        artworkData = nil
        preciseCurrentTime = effectiveStartAt ?? 0
        currentTime = preciseCurrentTime
        duration = 0
        tracks = []
        let containerLabel = url.pathExtension.isEmpty && !url.isFileURL ? "STREAM" : url.pathExtension.uppercased()
        let fileSize: Int64? = url.isFileURL
            ? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            : nil
        mediaInfo = MediaInfo(
            url: url,
            title: resolvedTitle,
            container: containerLabel,
            duration: 0,
            fileSizeBytes: fileSize
        )

        if autoPlay {
            onWillPlay?()
        }
        isSwitchingMedia = true
        defer { isSwitchingMedia = false }
        if targetBackend == .libmpv {
            mpvBackend.applyAudioDSPSettings(audioDSPSettings)
            mpvBackend.setAudioOutputDevice(uid: selectedAudioOutputDeviceUID)
            mpvBackend.setFadeGain(fadeGain)
        }
        activeBackend.load(
            url: url,
            autoPlay: autoPlay,
            rate: rate,
            volume: volume,
            isMuted: isMuted,
            httpHeaders: httpHeaders,
            startAt: effectiveStartAt
        )
        if targetBackend == .libmpv {
            didFinishTrackInspection = true
        }
        if url.isFileURL {
            startSidecarDiscovery(for: url, generation: generation)
            if !preserveExplicitQueue {
                queue.rebuild(for: url, hiddenFolderPaths: hiddenFolderPathsProvider())
            }
            Task { await scrubThumbnails.prepare(url: url, duration: 0) }
        } else {
            didFinishSidecarDiscovery = true
            if !preserveExplicitQueue {
                queue.clear()
            }
            Task { await scrubThumbnails.reset() }
        }
        onMediaChanged?(url)
        onNowPlayingStateChanged?()
    }

    public func close() {
        if let previousURL = currentURL {
            onBeforeMediaSwitch?(previousURL, preciseCurrentTime, duration)
        }
        mediaGeneration += 1
        mpvFallbackGeneration = nil
        lastRequestedAutoPlay = false
        lastRequestedHTTPHeaders = nil
        resetSubtitleAndTrackState()
        clearBufferingState()
        hasRenderedFirstVideoFrame = false
        lastPreconnectedKey = nil
        chapters = []
        abLoop.clear()
        videoTransform.reset()
        audioDSPAvailable = false
        audioDSPUnavailableReason = nil
        queue.clear()
        Task { await scrubThumbnails.reset() }
        bandwidthMemory.flush()
        activeBackend.stop()
        currentURL = nil
        explicitDisplayTitle = nil
        title = "No Media"
        mediaInfo = nil
        artworkData = nil
        tracks = []
        preciseCurrentTime = 0
        currentTime = 0
        duration = 0
        isPlaying = false
        isExternalPlaybackActive = false
        statusError = nil
        onPlayingChanged?(false)
        onMediaChanged?(nil)
        onNowPlayingStateChanged?()
    }

    public func play() {
        guard currentURL != nil else { return }
        lastRequestedAutoPlay = true
        onWillPlay?()
        activeBackend.play(rate: rate)
    }

    public func pause() {
        lastRequestedAutoPlay = false
        activeBackend.pause()
    }

    public func togglePlayPause() {
        guard currentURL != nil else { return }
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let upper = duration > 0 ? duration : max(seconds, 0)
        let clamped = max(0, min(upper, seconds))
        preciseCurrentTime = clamped
        currentTime = clamped
        activeBackend.seek(to: clamped)
        refreshActiveSubtitleText()
        onNowPlayingStateChanged?()
    }

    public func skip(by delta: Double) {
        guard delta.isFinite else { return }
        seek(to: preciseCurrentTime + delta)
    }

    public func stepFrame(by count: Int) {
        guard currentURL != nil else { return }
        if backendKind == .libmpv {
            mpvBackend.stepFrame(by: count)
        } else {
            avBackend.stepFrame(by: count)
        }
        refreshActiveSubtitleText()
    }

    public func dismissError() {
        statusError = nil
    }

    public func markFirstVideoFrameRendered() {
        guard !hasRenderedFirstVideoFrame else { return }
        hasRenderedFirstVideoFrame = true
    }

    private func clearBufferingState() {
        bufferingDelayTask?.cancel()
        bufferingDelayTask = nil
        if isBuffering {
            isBuffering = false
        }
        if bufferingProgress != nil {
            bufferingProgress = nil
        }
        if shouldShowBufferingIndicator {
            shouldShowBufferingIndicator = false
        }
    }

    @discardableResult
    public func loadExternalSubtitle(url: URL, asSecondary: Bool = false) throws -> ExternalSubtitleTrack {
        let track = try SubtitleParser.loadFile(at: url)
        if let idx = externalSubtitles.firstIndex(where: { $0.id == track.id }) {
            externalSubtitles[idx] = track
        } else {
            externalSubtitles.append(track)
        }
        if asSecondary {
            selectSecondarySubtitle(.external(track.id))
        } else {
            userDidSelectSubtitle = true
            selectSubtitle(.external(track.id), markUserChoice: true)
        }
        return track
    }

    public func selectSubtitle(_ selection: SubtitleSelection, markUserChoice: Bool = true) {
        if markUserChoice {
            userDidSelectSubtitle = true
        }
        secondarySubtitleWarning = nil
        switch selection {
        case .off:
            subtitleLoadGeneration += 1
            if backendKind == .libmpv {
                mpvBackend.selectEmbeddedSubtitle(id: nil)
            } else {
                avBackend.selectEmbeddedSubtitle(id: nil)
            }
            subtitleSelection = .off
            setActiveSubtitleTextIfChanged(nil)
        case .embedded(let id):
            subtitleLoadGeneration += 1
            guard embeddedSubtitles.contains(where: { $0.id == id }) else {
                if backendKind == .libmpv {
                    mpvBackend.selectEmbeddedSubtitle(id: nil)
                } else {
                    avBackend.selectEmbeddedSubtitle(id: nil)
                }
                subtitleSelection = .off
                setActiveSubtitleTextIfChanged(nil)
                return
            }
            // Mutual exclusion & AVFoundation single-embedded honesty guard.
            if case .embedded(let secID) = secondarySubtitleSelection {
                secondarySubtitleSelection = .off
                setActiveSecondaryCueTextIfChanged(nil)
                if secID != id {
                    secondarySubtitleWarning = "Two embedded tracks require libmpv (M3)"
                }
            }
            if backendKind == .libmpv {
                mpvBackend.selectEmbeddedSubtitle(id: id)
            } else {
                avBackend.selectEmbeddedSubtitle(id: id)
            }
            subtitleSelection = .embedded(id)
            lastActiveSubtitleSelection = .embedded(id)
            setActiveSubtitleTextIfChanged(nil)
        case .external(let id):
            subtitleLoadGeneration += 1
            let loadGen = subtitleLoadGeneration
            guard let track = externalSubtitles.first(where: { $0.id == id }) else { return }
            if track.isLoaded {
                applyLoadedPrimaryExternalSubtitle(id: id)
                return
            }
            loadExternalSubtitleAsync(id: id, url: track.url, generation: loadGen, isSecondary: false)
            return
        }
        syncSubtitleTrackingFlag()
    }

    public func selectSecondarySubtitle(_ selection: SubtitleSelection) {
        secondarySubtitleWarning = nil
        switch selection {
        case .off:
            secondarySubtitleLoadGeneration += 1
            if case .embedded = secondarySubtitleSelection {
                avBackend.selectEmbeddedSubtitle(id: nil)
            }
            secondarySubtitleSelection = .off
            setActiveSecondaryCueTextIfChanged(nil)
        case .embedded(let id):
            secondarySubtitleLoadGeneration += 1
            guard embeddedSubtitles.contains(where: { $0.id == id }) else {
                secondarySubtitleSelection = .off
                setActiveSecondaryCueTextIfChanged(nil)
                return
            }
            if subtitleSelection == .embedded(id) {
                secondarySubtitleWarning = "Already selected as primary subtitle"
                return
            }
            if case .embedded = subtitleSelection {
                secondarySubtitleSelection = .off
                setActiveSecondaryCueTextIfChanged(nil)
                secondarySubtitleWarning = "Two embedded tracks require libmpv (M3)"
                syncSubtitleTrackingFlag()
                return
            }
            avBackend.selectEmbeddedSubtitle(id: id)
            secondarySubtitleSelection = .embedded(id)
            setActiveSecondaryCueTextIfChanged(nil)
        case .external(let id):
            secondarySubtitleLoadGeneration += 1
            let loadGen = secondarySubtitleLoadGeneration
            guard let track = externalSubtitles.first(where: { $0.id == id }) else { return }
            if track.isLoaded {
                applyLoadedSecondaryExternalSubtitle(id: id)
                return
            }
            loadExternalSubtitleAsync(id: id, url: track.url, generation: loadGen, isSecondary: true)
            return
        }
        syncSubtitleTrackingFlag()
    }

    private func applyLoadedPrimaryExternalSubtitle(id: String) {
        if secondarySubtitleSelection == .external(id) {
            secondarySubtitleSelection = .off
            setActiveSecondaryCueTextIfChanged(nil)
        }
        if case .embedded = secondarySubtitleSelection {
            // Preserve active embedded secondary track when external primary finishes loading asynchronously.
        } else {
            if backendKind == .libmpv {
                mpvBackend.selectEmbeddedSubtitle(id: nil)
            } else {
                avBackend.selectEmbeddedSubtitle(id: nil)
            }
        }
        subtitleSelection = .external(id)
        lastActiveSubtitleSelection = .external(id)
        refreshActiveSubtitleText()
        syncSubtitleTrackingFlag()
    }

    private func applyLoadedSecondaryExternalSubtitle(id: String) {
        if subtitleSelection == .external(id) {
            secondarySubtitleWarning = "Already selected as primary subtitle"
            return
        }
        if case .embedded = secondarySubtitleSelection {
            avBackend.selectEmbeddedSubtitle(id: nil)
        }
        secondarySubtitleSelection = .external(id)
        refreshActiveSubtitleText()
        syncSubtitleTrackingFlag()
    }

    private func loadExternalSubtitleAsync(id: String, url: URL, generation: Int, isSecondary: Bool) {
        let mediaGen = mediaGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<ExternalSubtitleTrack, Error>
            do {
                result = .success(try SubtitleParser.loadFile(at: url))
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self, self.mediaGeneration == mediaGen else { return }
                let expectedGen = isSecondary ? self.secondarySubtitleLoadGeneration : self.subtitleLoadGeneration
                guard expectedGen == generation else { return }
                switch result {
                case .success(let loaded):
                    guard let idx = self.externalSubtitles.firstIndex(where: { $0.id == id }) else { return }
                    self.externalSubtitles[idx] = loaded
                    if isSecondary {
                        self.applyLoadedSecondaryExternalSubtitle(id: id)
                    } else {
                        self.applyLoadedPrimaryExternalSubtitle(id: id)
                    }
                case .failure(let error):
                    self.statusError = error.localizedDescription
                }
            }
        }
    }

    private func syncSubtitleTrackingFlag() {
        var needsTick = false
        if case .external = subtitleSelection { needsTick = true }
        if case .external = secondarySubtitleSelection { needsTick = true }
        avBackend.setSubtitleTrackingActive(needsTick)
    }

    @discardableResult
    public func toggleSubtitles() -> SubtitleSelection {
        if subtitleSelection.isActive {
            lastActiveSubtitleSelection = subtitleSelection
            selectSubtitle(.off)
            return .off
        }
        if let last = lastActiveSubtitleSelection {
            switch last {
            case .external(let id) where externalSubtitles.contains(where: { $0.id == id }):
                selectSubtitle(.external(id))
                return .external(id)
            case .embedded(let id) where embeddedSubtitles.contains(where: { $0.id == id }):
                selectSubtitle(.embedded(id))
                return .embedded(id)
            default:
                break
            }
        }
        if let firstExt = externalSubtitles.first {
            selectSubtitle(.external(firstExt.id))
            return .external(firstExt.id)
        }
        if let firstEmb = embeddedSubtitles.first {
            selectSubtitle(.embedded(firstEmb.id))
            return .embedded(firstEmb.id)
        }
        return .off
    }

    public func selectAudioTrack(_ id: String) {
        if backendKind == .libmpv {
            mpvBackend.selectAudioTrack(id: id)
        } else {
            avBackend.selectAudioTrack(id: id)
        }
    }

    public func setAudioOutputDevice(uid: String?) {
        let normalized = (uid?.isEmpty == false) ? uid : nil
        selectedAudioOutputDeviceUID = normalized
        if backendKind == .libmpv {
            mpvBackend.setAudioOutputDevice(uid: normalized)
        } else {
            avBackend.setAudioOutputDevice(uid: normalized)
        }
    }

    public func adjustSubtitleOffset(by delta: Double) {
        let clamped = max(-30.0, min(30.0, subtitleOffset + delta))
        subtitleOffset = (clamped * 100).rounded() / 100
        refreshActiveSubtitleText()
    }

    public func resetSubtitleOffset() {
        subtitleOffset = 0
        refreshActiveSubtitleText()
    }

    public func adjustSecondarySubtitleOffset(by delta: Double) {
        let clamped = max(-30.0, min(30.0, secondarySubtitleOffset + delta))
        secondarySubtitleOffset = (clamped * 100).rounded() / 100
        refreshActiveSubtitleText()
    }

    public func resetSecondarySubtitleOffset() {
        secondarySubtitleOffset = 0
        refreshActiveSubtitleText()
    }

    public func seekToChapter(_ chapter: MediaChapter) {
        seek(to: chapter.startTime)
    }

    @discardableResult
    public func previousChapter() -> MediaChapter? {
        guard !chapters.isEmpty else { return nil }
        let now = preciseCurrentTime
        if let idx = chapters.lastIndex(where: { now >= $0.startTime }) {
            let current = chapters[idx]
            if now - current.startTime > 3.0 || idx == 0 {
                seek(to: current.startTime)
                return current
            }
            let prev = chapters[idx - 1]
            seek(to: prev.startTime)
            return prev
        }
        seek(to: chapters[0].startTime)
        return chapters[0]
    }

    @discardableResult
    public func nextChapter() -> MediaChapter? {
        guard !chapters.isEmpty else { return nil }
        let now = preciseCurrentTime
        if let next = chapters.first(where: { $0.startTime > now + 0.1 }) {
            seek(to: next.startTime)
            return next
        }
        return nil
    }

    @discardableResult
    public func setLoopPointA() -> Bool {
        abLoop.setA(preciseCurrentTime)
    }

    @discardableResult
    public func setLoopPointB() -> Bool {
        abLoop.setB(preciseCurrentTime)
    }

    public func setABLoop(a: Double, b: Double) {
        abLoop = ABLoopRange(pointA: a, pointB: b)
    }

    public func clearABLoop() {
        abLoop.clear()
    }

    public func resetVideoTransform() {
        videoTransform.reset()
    }

    public func rotateVideoClockwise() {
        videoTransform.rotateClockwise()
    }

    private func applyAudioDSPToActiveBackend() {
        avBackend.applyAudioDSPSettings(audioDSPSettings)
        if backendKind == .libmpv {
            mpvBackend.applyAudioDSPSettings(audioDSPSettings)
        }
    }

    public func setAudioDelayMs(_ ms: Int) {
        audioDSPSettings.delayMs = AudioDSPSettings.clampDelayMs(ms)
        applyAudioDSPToActiveBackend()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    public func adjustAudioDelay(by deltaMs: Int) {
        setAudioDelayMs(audioDSPSettings.delayMs + deltaMs)
    }

    public func setEQEnabled(_ enabled: Bool) {
        audioDSPSettings.eqEnabled = enabled
        applyAudioDSPToActiveBackend()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    public func selectEQPreset(_ preset: AudioEQPreset) {
        audioDSPSettings.eqPreset = preset
        if preset != .custom {
            audioDSPSettings.eqBandsDB = preset.gainsDB
        }
        applyAudioDSPToActiveBackend()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    public func setEQBand(index: Int, gainDB: Double) {
        guard audioDSPSettings.eqBandsDB.indices.contains(index) else { return }
        audioDSPSettings.eqBandsDB[index] = AudioDSPSettings.clampGainDB(gainDB)
        audioDSPSettings.eqPreset = .custom
        if !audioDSPSettings.eqEnabled {
            audioDSPSettings.eqEnabled = true
        }
        applyAudioDSPToActiveBackend()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    public func resetAudioDSP() {
        audioDSPSettings.delayMs = 0
        audioDSPSettings.eqEnabled = false
        audioDSPSettings.eqPreset = .flat
        audioDSPSettings.eqBandsDB = AudioEQPreset.flat.gainsDB
        if audioDSPSettings.volume > 1.0 {
            audioDSPSettings.volume = 1.0
            volume = 1.0
        }
        applyAudioDSPToActiveBackend()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    public func setSecondaryEmbeddedSubtitleForTesting(
        embedded: [EmbeddedSubtitleOption],
        primary: SubtitleSelection,
        secondary: SubtitleSelection
    ) {
        self.embeddedSubtitles = embedded
        self.subtitleSelection = primary
        self.selectSecondarySubtitle(secondary)
    }

    public func seedExternalSubtitlesForTesting(_ tracks: [ExternalSubtitleTrack]) {
        self.externalSubtitles = tracks
    }

    public func seedChaptersForTesting(_ next: [MediaChapter]) {
        self.chapters = next
    }

    public func seedMediaInfoForTesting(duration: Double, time: Double) {
        self.duration = duration
        self.preciseCurrentTime = time
        self.currentTime = time
    }

    public func setExternalPlaybackActiveForTesting(_ active: Bool) {
        engineDidUpdateExternalPlayback(active)
    }

    private func resetSubtitleAndTrackState() {
        sidecarDiscoveryTask?.cancel()
        sidecarDiscoveryTask = nil
        subtitleLoadGeneration += 1
        secondarySubtitleLoadGeneration += 1
        audioTracks = []
        embeddedSubtitles = []
        externalSubtitles = []
        discoveredSidecars = []
        didFinishTrackInspection = false
        didFinishSidecarDiscovery = false
        initialActiveEmbeddedSubtitleID = nil
        userDidSelectSubtitle = false
        lastActiveSubtitleSelection = nil
        subtitleSelection = .off
        secondarySubtitleSelection = .off
        subtitleOffset = 0
        secondarySubtitleOffset = 0
        secondarySubtitleWarning = nil
        avBackend.setSubtitleTrackingActive(false)
        setActiveSubtitleTextIfChanged(nil)
        setActiveSecondaryCueTextIfChanged(nil)
    }

    private func startSidecarDiscovery(for videoURL: URL, generation: Int) {
        sidecarDiscoveryTask?.cancel()
        sidecarDiscoveryTask = Task { @MainActor [weak self] in
            let results = await Task.detached(priority: .utility) { () -> ([DiscoveredSubtitle], ExternalSubtitleTrack?) in
                let found = SubtitleDiscovery.discover(for: videoURL)
                guard let candidate = SubtitleDiscovery.autoLoadCandidate(from: found) else {
                    return (found, nil)
                }
                let parsed = try? SubtitleParser.loadFile(at: candidate.url)
                return (found, parsed)
            }.value

            guard let self, !Task.isCancelled, self.mediaGeneration == generation else { return }
            self.discoveredSidecars = results.0
            let parsedCandidate = results.1
            for item in results.0 {
                if self.externalSubtitles.contains(where: { $0.id == item.id }) {
                    continue
                }
                if let parsedCandidate, parsedCandidate.id == item.id {
                    self.externalSubtitles.append(parsedCandidate)
                } else {
                    self.externalSubtitles.append(
                        ExternalSubtitleTrack(
                            id: item.id,
                            url: item.url,
                            displayName: item.displayName,
                            languageCode: item.languageCode,
                            format: item.format,
                            cues: [],
                            isLoaded: false
                        )
                    )
                }
            }
            self.didFinishSidecarDiscovery = true
            self.applyAutoLoadSubtitleIfNeeded()
        }
    }

    private func applyAutoLoadSubtitleIfNeeded() {
        guard didFinishTrackInspection,
              didFinishSidecarDiscovery,
              !userDidSelectSubtitle,
              subtitleSelection == .off else {
            return
        }
        if let embeddedID = initialActiveEmbeddedSubtitleID,
           embeddedSubtitles.contains(where: { $0.id == embeddedID }) {
            // Respect active embedded legible track; do not auto-load sidecar (zero double subtitles).
            subtitleSelection = .embedded(embeddedID)
            lastActiveSubtitleSelection = .embedded(embeddedID)
            setActiveSubtitleTextIfChanged(nil)
            return
        }
        guard let candidate = SubtitleDiscovery.autoLoadCandidate(from: discoveredSidecars),
              externalSubtitles.contains(where: { $0.id == candidate.id }) else {
            return
        }
        selectSubtitle(.external(candidate.id), markUserChoice: false)
    }

    private func refreshActiveSubtitleText() {
        if case .external(let id) = subtitleSelection,
           let track = externalSubtitles.first(where: { $0.id == id }) {
            setActiveSubtitleTextIfChanged(track.cueText(at: preciseCurrentTime, offset: subtitleOffset))
        } else {
            setActiveSubtitleTextIfChanged(nil)
        }
        if case .external(let secID) = secondarySubtitleSelection,
           let secTrack = externalSubtitles.first(where: { $0.id == secID }) {
            setActiveSecondaryCueTextIfChanged(secTrack.cueText(at: preciseCurrentTime, offset: secondarySubtitleOffset))
        } else {
            setActiveSecondaryCueTextIfChanged(nil)
        }
    }

    private func setActiveSubtitleTextIfChanged(_ next: String?) {
        if activeSubtitleText != next {
            activeSubtitleText = next
        }
    }

    private func setActiveSecondaryCueTextIfChanged(_ next: String?) {
        if activeSecondaryCueText != next {
            activeSecondaryCueText = next
        }
    }

    public func setRate(_ newRate: Double) {
        guard newRate.isFinite else { return }
        let clamped = PlaybackRatePreset.clamp(newRate)
        rate = clamped
        activeBackend.setRate(clamped)
        onNowPlayingStateChanged?()
    }

    public func setVolume(_ newVolume: Double) {
        guard newVolume.isFinite else { return }
        let clamped = AudioDSPSettings.clampVolume(newVolume)
        volume = clamped
        audioDSPSettings.volume = clamped
        if fadeGain < 1.0 {
            fadeGain = 1.0
            avBackend.setFadeGain(1.0)
            mpvBackend.setFadeGain(1.0)
        }
        if clamped > 0 && isMuted {
            isMuted = false
            activeBackend.setMuted(false)
        }
        avBackend.applyAudioDSPSettings(audioDSPSettings)
        if backendKind != .avFoundation {
            mpvBackend.setVolume(clamped)
        }
        onUserVolumeChanged?()
        onAudioDSPSettingsChanged?(audioDSPSettings)
    }

    /// Applies a transient, non-persisted volume multiplier (e.g. sleep timer fade-out)
    /// without mutating `volume` or writing `AudioDSPSettings` to disk.
    public func setFadeGain(_ gain: Double) {
        guard gain.isFinite else { return }
        let clamped = max(0.0, min(1.0, gain))
        fadeGain = clamped
        avBackend.setFadeGain(clamped)
        if backendKind != .avFoundation {
            mpvBackend.setFadeGain(clamped)
        }
    }

    public func toggleMute() {
        isMuted.toggle()
        activeBackend.setMuted(isMuted)
    }

    public func toggleLoop() {
        loopEnabled.toggle()
    }

    @discardableResult
    public func cycleRepeatMode() -> PlaybackRepeatMode {
        repeatMode = repeatMode.next
        return repeatMode
    }
}

extension PlaybackSession: MediaEngineDelegate {
    public func engineDidUpdateTime(_ time: Double) {
        guard time.isFinite else { return }
        let clamped = max(0, time)
        preciseCurrentTime = clamped
        if abLoop.shouldLoop(at: clamped), let pointA = abLoop.pointA {
            seek(to: pointA)
            return
        }
        if isTimeDisplayVisible {
            currentTime = clamped
        }
        if !hasRenderedFirstVideoFrame && isPlaying && !isBuffering && clamped > 0.15 {
            markFirstVideoFrameRendered()
        }
        maybePreconnectNextQueueRemoteItem(currentPosition: clamped)
        refreshActiveSubtitleText()
        if let url = currentURL, duration > 0 {
            onPositionSample?(url, clamped, duration)
        }
    }

    private func maybePreconnectNextQueueRemoteItem(currentPosition: Double) {
        guard duration > 0,
              (duration - currentPosition) <= StreamStartupPolicy.nextQueuePreconnectLeadSeconds,
              !queue.isCurrentSessionPrivate,
              queue.hasNext,
              let nextURL = queue.nextItem?.url,
              let scheme = nextURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        let key = "\(mediaGeneration)|\(nextURL.absoluteString)"
        guard lastPreconnectedKey != key else { return }
        lastPreconnectedKey = key
        onPreconnectNextRemoteURL?(nextURL)
    }

    public func engineDidUpdateDuration(_ duration: Double) {
        guard duration.isFinite else { return }
        let safe = max(0, duration)
        self.duration = safe
        if let url = currentURL, safe > 0 {
            queue.updateDuration(safe, for: url)
            Task { await scrubThumbnails.updateDuration(safe) }
        }
        onNowPlayingStateChanged?()
    }

    public func engineDidUpdatePlaying(_ isPlaying: Bool) {
        let changed = self.isPlaying != isPlaying
        self.isPlaying = isPlaying
        if !isPlaying && currentTime != preciseCurrentTime {
            currentTime = preciseCurrentTime
        }
        if changed {
            onPlayingChanged?(isPlaying)
            onNowPlayingStateChanged?()
        }
    }

    public func engineDidUpdateMetadata(info: MediaInfo, tracks: [MediaTrack]) {
        if let explicitDisplayTitle {
            self.mediaInfo = MediaInfo(
                url: info.url,
                title: explicitDisplayTitle,
                container: info.container,
                duration: info.duration > 0 ? info.duration : self.duration,
                resolutionWidth: info.resolutionWidth,
                resolutionHeight: info.resolutionHeight,
                fileSizeBytes: info.fileSizeBytes,
                artist: info.artist,
                album: info.album,
                sampleRateHz: info.sampleRateHz,
                bitRateBps: info.bitRateBps,
                channelCount: info.channelCount,
                audioCodec: info.audioCodec
            )
            self.title = explicitDisplayTitle
        } else {
            self.mediaInfo = info
            if !info.title.isEmpty {
                self.title = info.title
            }
        }
        self.artworkData = (backendKind == .libmpv) ? mpvBackend.artworkData : avBackend.artworkData
        self.tracks = tracks
        if info.duration > 0 {
            self.duration = info.duration
        }
        onNowPlayingStateChanged?()
    }

    public func engineDidUpdateTrackOptions(
        audio: [AudioTrackOption],
        embeddedSubtitles: [EmbeddedSubtitleOption],
        activeEmbeddedSubtitleID: String?
    ) {
        self.audioTracks = audio
        self.embeddedSubtitles = embeddedSubtitles
        if !didFinishTrackInspection {
            didFinishTrackInspection = true
            initialActiveEmbeddedSubtitleID = activeEmbeddedSubtitleID
            applyAutoLoadSubtitleIfNeeded()
        }
    }

    public func engineDidUpdateChapters(_ chapters: [MediaChapter]) {
        self.chapters = chapters
    }

    public func engineDidUpdateAudioDSPAvailability(available: Bool, reason: String?) {
        self.audioDSPAvailable = available
        self.audioDSPUnavailableReason = reason
    }

    public func engineDidUpdateExternalPlayback(_ isActive: Bool) {
        guard self.isExternalPlaybackActive != isActive else { return }
        self.isExternalPlaybackActive = isActive
    }

    public func engineDidUpdateBuffering(isBuffering: Bool, progress: Double?) {
        let clampedProgress = progress.flatMap { $0.isFinite ? max(0.0, min(1.0, $0)) : nil }
        if isBuffering {
            self.bufferingProgress = clampedProgress
            guard !self.isBuffering else { return }
            self.isBuffering = true
            bufferingDelayTask?.cancel()
            let delayMs = StreamStartupPolicy.spinnerDelayMilliseconds
            let expectedGen = mediaGeneration
            bufferingDelayTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(delayMs))
                } catch {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.mediaGeneration == expectedGen,
                      self.isBuffering else {
                    return
                }
                self.shouldShowBufferingIndicator = true
            }
        } else {
            clearBufferingState()
        }
    }

    public func engineDidRenderFirstFrame() {
        markFirstVideoFrameRendered()
    }

    public func engineDidObserveThroughput(bitsPerSecond: Double, host: String?) {
        bandwidthMemory.recordSample(
            host: host,
            bitsPerSecond: bitsPerSecond,
            isPrivate: queue.isCurrentSessionPrivate
        )
    }

    public func engineDidReachEnd() {
        bandwidthMemory.flush()
        if onShouldStopAtEnd?() == true {
            pause()
            isPlaying = false
            if currentTime != preciseCurrentTime {
                currentTime = preciseCurrentTime
            }
            onPlayingChanged?(false)
            onNowPlayingStateChanged?()
        } else if repeatMode == .one {
            seek(to: 0)
            play()
        } else if abLoop.isActive, let pointA = abLoop.pointA {
            seek(to: pointA)
            play()
        } else if queue.autoNextEnabled, let next = queue.stepNext(wrap: repeatMode == .all) {
            onQueueJump?(next)
        } else {
            isPlaying = false
            if currentTime != preciseCurrentTime {
                currentTime = preciseCurrentTime
            }
            onPlayingChanged?(false)
            onNowPlayingStateChanged?()
        }
    }

    public func engineDidDetectUndecodableVideo(codec: String) {
        guard backendKind == .avFoundation,
              let url = currentURL,
              url.isFileURL,
              mpvFallbackGeneration != mediaGeneration else {
            return
        }
        let avail = mpvBackend.availability
        guard avail.available else {
            statusError = "Video track cannot be decoded by AVFoundation (\(codec)). Install libmpv via 'brew install mpv' to play it in-app, or use Open in Default App."
            return
        }

        mpvFallbackGeneration = mediaGeneration
        let resumeTime = preciseCurrentTime
        let shouldAutoPlay = isPlaying || lastRequestedAutoPlay
        let savedHeaders = lastRequestedHTTPHeaders

        avBackend.stop()
        clearBufferingState()
        hasRenderedFirstVideoFrame = false
        statusError = nil
        backendKind = .libmpv
        activeBackend = mpvBackend
        didFinishTrackInspection = true
        mpvBackend.applyAudioDSPSettings(audioDSPSettings)
        mpvBackend.setAudioOutputDevice(uid: selectedAudioOutputDeviceUID)
        mpvBackend.setFadeGain(fadeGain)
        mpvBackend.load(
            url: url,
            autoPlay: shouldAutoPlay,
            rate: rate,
            volume: volume,
            isMuted: isMuted,
            httpHeaders: savedHeaders,
            startAt: resumeTime > 1 ? resumeTime : nil
        )
        onNowPlayingStateChanged?()
    }

    public func engineDidEncounterError(_ message: String) {
        clearBufferingState()
        statusError = message
    }
}
