import AppKit
import AVFoundation
import AVKit
import ScenaDesignSystem
import SwiftUI

/// Native macOS AirPlay video and AirPlay 2 audio route picker wrapping `AVKit.AVRoutePickerView`.
public struct AirPlayRoutePickerButton: View {
    public let player: AVPlayer
    public let isAudioOnly: Bool
    public let controlSize: CGFloat
    public let normalColor: NSColor
    public let activeColor: NSColor

    public init(
        player: AVPlayer,
        isAudioOnly: Bool = false,
        controlSize: CGFloat? = nil,
        normalColor: NSColor = .labelColor,
        activeColor: NSColor = .controlAccentColor
    ) {
        self.player = player
        self.isAudioOnly = isAudioOnly
        self.controlSize = controlSize ?? ScenaTokens.Space.controlSm
        self.normalColor = normalColor
        self.activeColor = activeColor
    }

    public var body: some View {
        AirPlayRoutePickerRepresentable(
            player: player,
            isAudioOnly: isAudioOnly,
            controlSize: controlSize,
            normalColor: normalColor,
            activeColor: activeColor
        )
        .frame(width: controlSize, height: controlSize)
        .help(ScenaLocalized.actionAirPlay)
        .accessibilityLabel(ScenaLocalized.actionAirPlay)
    }

    @MainActor
    public static func configure(
        _ picker: AVRoutePickerView,
        player: AVPlayer,
        isAudioOnly: Bool,
        normalColor: NSColor = .labelColor,
        activeColor: NSColor = .controlAccentColor
    ) {
        // AVRoutePickerView.prioritizesVideoDevices is API_UNAVAILABLE(macos) in the macOS SDK;
        // binding `player` lets AppKit route both AirPlay video and AirPlay 2 audio natively.
        _ = isAudioOnly
        if picker.player !== player {
            picker.player = player
        }
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(normalColor, for: .normal)
        picker.setRoutePickerButtonColor(.labelColor, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(activeColor, for: .active)
        picker.setRoutePickerButtonColor(activeColor, for: .activeHighlighted)
        picker.toolTip = ScenaLocalized.actionAirPlay
    }
}

private struct AirPlayRoutePickerRepresentable: NSViewRepresentable {
    let player: AVPlayer
    let isAudioOnly: Bool
    let controlSize: CGFloat
    let normalColor: NSColor
    let activeColor: NSColor

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        AirPlayRoutePickerButton.configure(
            picker,
            player: player,
            isAudioOnly: isAudioOnly,
            normalColor: normalColor,
            activeColor: activeColor
        )
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {
        AirPlayRoutePickerButton.configure(
            nsView,
            player: player,
            isAudioOnly: isAudioOnly,
            normalColor: normalColor,
            activeColor: activeColor
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVRoutePickerView, context: Context) -> CGSize? {
        CGSize(width: controlSize, height: controlSize)
    }
}
