import AppKit
import Foundation
import ScenaDesignSystem

/// Minimal local pointer monitor driving Lights-Down idle fade and top-edge peek
/// on `.cinema` and `.tubeWall` routes while playback is active.
@MainActor
final class TheaterPointerMonitor {
    private var monitorToken: Any?
    private var idleTickTask: Task<Void, Never>?
    private var lastInteractionAt: Date = Date()
    private var lastMouseMoveHandledUptime: TimeInterval = 0
    private var lastTopEdgeState: Bool = false
    private var lastReportedIdle: Double = 0
    private var isMonitoringLightsDown: Bool = false
    private static let mouseMoveThrottleSeconds: TimeInterval = 0.1

    private let onUpdate: @MainActor (_ pointerAtTopEdge: Bool, _ idleSeconds: Double) -> Void

    init(onUpdate: @escaping @MainActor (_ pointerAtTopEdge: Bool, _ idleSeconds: Double) -> Void) {
        self.onUpdate = onUpdate
    }

    func configure(isLightsDown: Bool) {
        guard self.isMonitoringLightsDown != isLightsDown else { return }
        self.isMonitoringLightsDown = isLightsDown

        if isLightsDown {
            startMonitorIfNeeded()
            lastInteractionAt = Date()
            lastTopEdgeState = false
            lastReportedIdle = 0
            onUpdate(false, 0)
            startIdleTicker()
        } else {
            stop()
            lastTopEdgeState = false
            lastReportedIdle = 0
            onUpdate(false, 0)
        }
    }

    func noteUserActivity() {
        guard isMonitoringLightsDown else { return }
        let now = Date()
        let wasIdle = lastReportedIdle >= TheaterChromePolicy.idleFadeThresholdSeconds
        lastInteractionAt = now
        if wasIdle || lastReportedIdle != 0 {
            lastReportedIdle = 0
            onUpdate(lastTopEdgeState, 0)
        }
        startIdleTimerIfNeeded()
    }

    func stop() {
        stopIdleTicker()
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        isMonitoringLightsDown = false
    }

    private func startMonitorIfNeeded() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel, .mouseExited]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEvent(event)
            }
            return event
        }
    }

    private func handlePointerEvent(_ event: NSEvent) {
        guard isMonitoringLightsDown else { return }
        let mainWindow = NSApp.keyWindow ?? NSApp.mainWindow
        if let eventWindow = event.window, let mainWindow, eventWindow !== mainWindow {
            return
        }
        let target = event.window ?? mainWindow
        let atTopEdge: Bool
        if let window = target, event.type != .mouseExited {
            let loc = window.mouseLocationOutsideOfEventStream
            atTopEdge = TheaterChromePolicy.isPointerInTopEdgePeekZone(
                locationYInWindow: loc.y,
                windowHeight: window.frame.height
            )
        } else {
            atTopEdge = false
        }
        lastInteractionAt = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        if event.type == .mouseMoved,
           atTopEdge == lastTopEdgeState,
           lastReportedIdle == 0,
           (uptime - lastMouseMoveHandledUptime) < Self.mouseMoveThrottleSeconds {
            return
        }
        lastMouseMoveHandledUptime = uptime
        let stateChanged = (atTopEdge != lastTopEdgeState) || (lastReportedIdle != 0)
        lastTopEdgeState = atTopEdge
        lastReportedIdle = 0
        if stateChanged {
            onUpdate(atTopEdge, 0)
        }
        startIdleTimerIfNeeded()
    }

    private func startIdleTicker() {
        startIdleTimerIfNeeded()
    }

    private func startIdleTimerIfNeeded() {
        guard idleTickTask == nil else { return }
        idleTickTask = Task { @MainActor [weak self] in
            defer {
                self?.idleTickTask = nil
            }
            while !Task.isCancelled {
                guard let self, self.isMonitoringLightsDown else { return }
                let elapsed = Date().timeIntervalSince(self.lastInteractionAt)
                let remaining = TheaterChromePolicy.idleFadeThresholdSeconds - elapsed
                if remaining <= 0 {
                    self.lastReportedIdle = elapsed
                    self.onUpdate(self.lastTopEdgeState, elapsed)
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(remaining), tolerance: .milliseconds(100))
                } catch {
                    return
                }
            }
        }
    }

    private func stopIdleTicker() {
        idleTickTask?.cancel()
        idleTickTask = nil
    }
}
