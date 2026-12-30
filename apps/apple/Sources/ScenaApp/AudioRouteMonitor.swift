import CoreAudio
import Foundation

public enum AudioOutputTransportKind: Equatable, Sendable {
    case builtInSpeaker
    case externalOrBluetooth
    case unknown
}

public protocol AudioOutputRouteReading: Sendable {
    func currentOutputTransport() -> AudioOutputTransportKind
}

/// Pure transition rule: auto-pause strictly when losing external/Bluetooth output to built-in speakers.
/// Never pauses when plugging AirPods/headphones IN.
public enum AudioRouteTransitionPolicy {
    public static func shouldAutoPause(
        previous: AudioOutputTransportKind,
        current: AudioOutputTransportKind
    ) -> Bool {
        previous == .externalOrBluetooth && current == .builtInSpeaker
    }
}

public final class CoreAudioOutputRouteReader: AudioOutputRouteReading, @unchecked Sendable {
    public init() {}

    public func currentOutputTransport() -> AudioOutputTransportKind {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return .unknown
        }

        var transport: UInt32 = 0
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        var transportAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            deviceID,
            &transportAddr,
            0,
            nil,
            &transportSize,
            &transport
        ) == noErr else {
            return .unknown
        }
        return transport == kAudioDeviceTransportTypeBuiltIn ? .builtInSpeaker : .externalOrBluetooth
    }
}

/// Event-driven CoreAudio default-output-device monitor (zero polling timers).
@MainActor
public final class AudioRouteMonitor {
    private let reader: any AudioOutputRouteReading
    private let onShouldAutoPause: @MainActor () -> Void
    private var lastTransport: AudioOutputTransportKind
    private var isListening = false
    private var listenerBlock: AudioObjectPropertyListenerBlock?

    public init(
        reader: any AudioOutputRouteReading = CoreAudioOutputRouteReader(),
        onShouldAutoPause: @escaping @MainActor () -> Void
    ) {
        self.reader = reader
        self.onShouldAutoPause = onShouldAutoPause
        self.lastTransport = reader.currentOutputTransport()
    }

    public func start() {
        guard !isListening else { return }
        isListening = true
        lastTransport = reader.currentOutputTransport()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.evaluateRouteChange()
            }
        }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }

    public func stop() {
        guard isListening, let block = listenerBlock else { return }
        isListening = false
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
        listenerBlock = nil
    }

    public func evaluateRouteChange(nextTransport: AudioOutputTransportKind? = nil) {
        let current = nextTransport ?? reader.currentOutputTransport()
        defer {
            if current != .unknown {
                lastTransport = current
            }
        }
        if AudioRouteTransitionPolicy.shouldAutoPause(previous: lastTransport, current: current) {
            onShouldAutoPause()
        }
    }

    isolated deinit {
        stop()
    }
}
