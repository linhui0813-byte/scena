import Foundation
import LibraryPlugin
import PodcastsPlugin
import Testing
import TubeWallPlugin
@testable import ScenaApp

@Suite("Deep Link Routing Tests")
struct DeepLinkTests {
    @Test("AppModel routes all scena://route/<id> surfaces truthfully and fails closed when disabled or unpopulated")
    @MainActor
    func routesScenaDeepLinks() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-deeplink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suiteName = "scena-deeplink-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel(arguments: ["scena"], appSupportDir: tmp, userDefaults: defaults)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/main-shell"))))
        #expect(model.workspaceMode == .library)

        // Empty library fails closed for item-dependent sheets
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/library-detail-sheet"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/fix-match-sheet"))))
        #expect(model.libraryPlugin.store.pendingDeepLinkSheet == nil)

        // Empty scanned folder finishes scanning and still fails closed without arming pendingDeepLinkSheet
        let emptyDir = tmp.appendingPathComponent("empty-media", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        model.libraryPlugin.store.addFolder(emptyDir)
        for _ in 0..<80 {
            if !model.libraryPlugin.store.isScanning { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!model.libraryPlugin.store.isScanning)
        #expect(model.libraryPlugin.store.visibleItems.isEmpty)
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/library-detail-sheet"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/fix-match-sheet"))))
        #expect(model.libraryPlugin.store.pendingDeepLinkSheet == nil)

        // Populate library via real folder scan and verify immediate cold-start deep link queues & resolves
        let mediaDir = tmp.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let videoURL = mediaDir.appendingPathComponent("Sample.Movie.2026.mp4")
        FileManager.default.createFile(atPath: videoURL.path, contents: Data())
        model.libraryPlugin.store.addFolder(mediaDir)
        #expect(model.libraryPlugin.store.isScanning)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/library-detail-sheet"))))
        for _ in 0..<80 {
            if model.libraryPlugin.store.activeDetailItemID != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let scannedID = try #require(model.libraryPlugin.store.visibleItems.first?.id)
        #expect(model.libraryPlugin.store.activeDetailItemID == scannedID)
        #expect(model.libraryPlugin.store.activeFixMatchItemID == nil)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/fix-match-sheet"))))
        #expect(model.libraryPlugin.store.activeFixMatchItemID == scannedID)
        #expect(model.libraryPlugin.store.activeDetailItemID == nil)
        // Re-opening detail sheet dismisses fix-match sheet
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/library-detail-sheet"))))
        #expect(model.libraryPlugin.store.activeDetailItemID == scannedID)
        #expect(model.libraryPlugin.store.activeFixMatchItemID == nil)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/podcasts"))))
        #expect(model.workspaceMode == .stage(pluginID: PodcastsPlugin.pluginID))

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/add-podcast-feed-sheet"))))
        #expect(model.isPodcastAddFeedSheetPresented)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/wall-shortcuts"))))
        #expect(model.workspaceMode == .stage(pluginID: TubeWallPlugin.pluginID))
        #expect(model.tubeWallPlugin.controller.isShortcutsPopoverPresented)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/wall-stream-url-sheet"))))
        #expect(model.tubeWallPlugin.controller.isStreamSheetPresented)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/open-url-sheet"))))
        #expect(model.isOpenURLSheetPresented)

        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-1"))))
        #expect(model.selectedSettingsTab == .general)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-2"))))
        #expect(model.selectedSettingsTab == .playback)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-3"))))
        #expect(model.selectedSettingsTab == .channels)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-plugins"))))
        #expect(model.selectedSettingsTab == .plugins)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/add-web-channel-sheet"))))
        #expect(model.isAddWebChannelSheetPresented)
        #expect(model.configuringWebChannelDescriptor == nil)
        // Untouched add-web-channel sheet transitions cleanly to channel-configuration-sheet
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/channel-configuration-sheet"))))
        #expect(model.configuringWebChannelDescriptor != nil)
        #expect(!model.isAddWebChannelSheetPresented)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/add-web-channel-sheet"))))
        #expect(model.isAddWebChannelSheetPresented)
        #expect(model.configuringWebChannelDescriptor == nil)
        // Dirty draft in add-web-channel sheet refuses dismissal by sibling deep link
        model.addWebChannelSheetHasDraft = true
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/channel-configuration-sheet"))))
        #expect(model.isAddWebChannelSheetPresented)
        #expect(model.configuringWebChannelDescriptor == nil)
        model.addWebChannelSheetHasDraft = false
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-4"))))
        #expect(model.selectedSettingsTab == .videoWall)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-6"))))
        #expect(model.selectedSettingsTab == .ratings)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/settings-tab-ratings"))))
        #expect(model.selectedSettingsTab == .ratings)
        #expect(model.handleDeepLink(try #require(URL(string: "scena://route/rename-collection-sheet"))))
        let firstRename = model.tubeWallPlugin.controller.pendingRenameCollection
        #expect(firstRename != nil)
        // Active rename session cannot be hijacked by another rename-collection-sheet deep link
        model.tubeWallPlugin.controller.pendingRenameCollection = "CustomCollection"
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/rename-collection-sheet"))))
        #expect(model.tubeWallPlugin.controller.pendingRenameCollection == "CustomCollection")
        model.tubeWallPlugin.controller.pendingRenameCollection = nil

        // Disabled plugins must fail closed
        model.setPluginEnabled(PodcastsPlugin.pluginID, enabled: false)
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/podcasts"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/add-podcast-feed-sheet"))))

        model.setPluginEnabled(TubeWallPlugin.pluginID, enabled: false)
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/wall-shortcuts"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/wall-stream-url-sheet"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/rename-collection-sheet"))))

        #expect(!model.handleDeepLink(try #require(URL(string: "https://example.com/route/podcasts"))))
        #expect(!model.handleDeepLink(try #require(URL(string: "scena://route/nonexistent"))))
    }
}
