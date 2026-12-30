import AppKit
import Foundation
import ScenaDesignSystem
import ScenaEngine

/// AppKit-native context menu builder for `PlayerLayerContainerView` so right-click works cleanly over `AVPlayerLayer`.
@MainActor
final class CinemaContextMenuBuilder {
    private let app: AppModel
    private var actions: [ClosureMenuAction] = []

    init(app: AppModel) {
        self.app = app
    }

    func buildMenu() -> NSMenu? {
        guard app.session.currentURL != nil else { return nil }
        actions.removeAll(keepingCapacity: true)
        let menu = NSMenu()
        let session = app.session

        menu.addItem(makeItem(session.isPlaying ? ScenaLocalized.actionPause : ScenaLocalized.actionPlay) { [weak app] in
            app?.togglePlayPauseWithOSD()
        })
        menu.addItem(makeItem(ScenaLocalized.actionSkipBack) { [weak app] in
            app?.skipWithOSD(by: -10)
        })
        menu.addItem(makeItem(ScenaLocalized.actionSkipForward) { [weak app] in
            app?.skipWithOSD(by: 10)
        })
        menu.addItem(makeItem(session.isMuted ? ScenaLocalized.actionUnmute : ScenaLocalized.actionMute) { [weak app] in
            app?.toggleMuteWithOSD()
        })
        menu.addItem(.separator())

        // Speed submenu
        let speedSub = NSMenu()
        for preset in PlaybackRatePreset.all {
            let item = makeItem(PlaybackRatePreset.label(for: preset)) { [weak app] in
                app?.session.setRate(preset)
                app?.showOSD(systemImage: "speedometer", text: PlaybackRatePreset.label(for: preset))
            }
            item.state = abs(session.rate - preset) < 0.01 ? .on : .off
            speedSub.addItem(item)
        }
        menu.addItem(makeSubmenu(ScenaLocalized.playbackSpeed, submenu: speedSub))

        // Audio Track submenu
        let audioSub = NSMenu()
        if session.audioTracks.isEmpty {
            let empty = NSMenuItem(title: ScenaLocalized.audioNone, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            audioSub.addItem(empty)
        } else {
            for track in session.audioTracks {
                let item = makeItem(track.displayName) { [weak app] in
                    app?.session.selectAudioTrack(track.id)
                }
                item.state = track.isSelected ? .on : .off
                audioSub.addItem(item)
            }
        }
        menu.addItem(makeSubmenu(ScenaLocalized.audioMenuTitle, submenu: audioSub))

        // Audio Output submenu
        let outSub = NSMenu()
        let defaultOut = makeItem(ScenaLocalized.audioOutputSystemDefault) { [weak app] in
            app?.selectAudioOutputDevice(uid: nil)
        }
        defaultOut.state = app.audioOutputDeviceManager.selectedDeviceUID == nil ? .on : .off
        outSub.addItem(defaultOut)
        if !app.audioOutputDeviceManager.devices.isEmpty {
            outSub.addItem(.separator())
            for dev in app.audioOutputDeviceManager.devices {
                let item = makeItem(dev.name) { [weak app] in
                    app?.selectAudioOutputDevice(uid: dev.uid)
                }
                item.state = app.audioOutputDeviceManager.selectedDeviceUID == dev.uid ? .on : .off
                outSub.addItem(item)
            }
        }
        menu.addItem(makeSubmenu(ScenaLocalized.audioOutputDevice, submenu: outSub))

        // Subtitles submenu
        let subSub = NSMenu()
        let offItem = makeItem(ScenaLocalized.subtitleOff) { [weak app] in
            app?.session.selectSubtitle(.off)
        }
        offItem.state = session.subtitleSelection == .off ? .on : .off
        subSub.addItem(offItem)
        for track in session.embeddedSubtitles {
            let item = makeItem(track.displayName) { [weak app] in
                app?.session.selectSubtitle(.embedded(track.id))
            }
            item.state = session.subtitleSelection == .embedded(track.id) ? .on : .off
            subSub.addItem(item)
        }
        for track in session.externalSubtitles {
            let item = makeItem(track.displayName) { [weak app] in
                app?.session.selectSubtitle(.external(track.id))
            }
            item.state = session.subtitleSelection == .external(track.id) ? .on : .off
            subSub.addItem(item)
        }
        subSub.addItem(.separator())
        subSub.addItem(makeItem(ScenaLocalized.subtitleLoadFile) { [weak app] in
            app?.promptLoadSubtitle()
        })
        menu.addItem(makeSubmenu(ScenaLocalized.subtitleMenuTitle, submenu: subSub))

        menu.addItem(.separator())

        // Video Aspect/Rotate submenu
        let videoSub = NSMenu()
        for mode in AspectMode.allCases {
            let item = makeItem(mode.localizedDisplayName) { [weak app] in
                app?.session.videoTransform.aspect = mode
            }
            item.state = session.videoTransform.aspect == mode ? .on : .off
            videoSub.addItem(item)
        }
        videoSub.addItem(.separator())
        videoSub.addItem(makeItem(ScenaLocalized.transformRotate) { [weak app] in
            app?.session.rotateVideoClockwise()
        })
        menu.addItem(makeSubmenu(ScenaLocalized.transformSectionTitle, submenu: videoSub))

        if session.currentURL?.isFileURL == true {
            if !session.isAudioOnly {
                menu.addItem(makeItem(ScenaLocalized.screenshotSave) { [weak app] in
                    app?.captureFrameScreenshot(copyToClipboard: false)
                })
                menu.addItem(makeItem(ScenaLocalized.screenshotCopy) { [weak app] in
                    app?.captureFrameScreenshot(copyToClipboard: true)
                })
                menu.addItem(.separator())
            }
            menu.addItem(makeItem(ScenaLocalized.historyRevealInFinder) { [weak app] in
                guard let url = app?.session.currentURL else { return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        }

        menu.addItem(makeItem(ScenaLocalized.actionOpenInDefaultApp) { [weak app] in
            app?.openCurrentMediaInDefaultApp()
        })
        return menu
    }

    private func makeItem(_ title: String, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let target = ClosureMenuAction(handler: handler)
        actions.append(target)
        let item = NSMenuItem(title: title, action: #selector(ClosureMenuAction.invoke), keyEquivalent: "")
        item.target = target
        return item
    }

    private func makeSubmenu(_ title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }
}

@MainActor
private final class ClosureMenuAction: NSObject {
    private let handler: @MainActor () -> Void

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init()
    }

    @objc func invoke() {
        handler()
    }
}
