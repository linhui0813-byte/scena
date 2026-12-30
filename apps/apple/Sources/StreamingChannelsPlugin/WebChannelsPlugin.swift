import AppKit
import Foundation
import ScenaDesignSystem
import ScenaPluginSDK
import WebChannelCore

/// Single canonical plugin owning all built-in and user-installed web channels,
/// their catalog state (`channels-state.json`), preferences (`web-channels.json`),
/// and isolated `WKWebView` session pool.
@MainActor
public final class WebChannelsPlugin: ScenaPlugin {
    nonisolated public static let pluginID = "com.scenaplayer.plugin.webchannels"

    public let manifest = PluginManifest(
        id: WebChannelsPlugin.pluginID,
        name: "Web Channels",
        version: "1.0.0",
        summary: "Built-in and user-installed streaming, reading, and listening web channels in isolated native WKWebView profiles.",
        kind: .inProcess,
        capabilities: [.webChannel],
        permissions: ["network.outbound"],
        author: "Scena"
    )

    public let catalogStore: WebChannelCatalogStore
    public let pool: WebChannelSessionPool
    public var preferencesStore: WebChannelPreferencesStore { pool.preferencesStore }
    public var isChannelVisibleProvider: @MainActor (String) -> Bool = { _ in true }
    public private(set) var isActive: Bool = false

    public init(
        catalogStore: WebChannelCatalogStore,
        pool: WebChannelSessionPool
    ) {
        self.catalogStore = catalogStore
        self.pool = pool
    }

    public convenience init(
        appSupportDir: URL = PluginManager.defaultAppSupportDirectory(),
        pool: WebChannelSessionPool? = nil
    ) {
        let store = WebChannelCatalogStore(appSupportDir: appSupportDir)
        let resolvedPool = pool ?? WebChannelSessionPool(
            preferencesStore: WebChannelPreferencesStore(
                fileURL: appSupportDir.appendingPathComponent("web-channels.json")
            )
        )
        self.init(catalogStore: store, pool: resolvedPool)
    }

    public func activate(context: PluginHostContext) throws {
        isActive = true
        context.reportError(nil)
    }

    public func deactivate() {
        isActive = false
        pool.releaseAllSessions()
    }

    public var enabledChannels: [DiscoveredWebChannel] {
        guard isActive else { return [] }
        return catalogStore.enabledChannels
    }

    public func channel(forSidebarItemID sidebarID: String) -> DiscoveredWebChannel? {
        enabledChannels.first { PluginManager.channelSidebarID(for: $0.id) == sidebarID }
    }

    public func makeSidebarSections() -> [SidebarSectionContribution] {
        guard isActive else { return [] }
        let items = catalogStore.enabledChannels
            .filter { isChannelVisibleProvider($0.id) }
            .map { channel in
                SidebarNavItem(
                    id: PluginManager.channelSidebarID(for: channel.id),
                    title: channel.descriptor.name,
                    systemImage: channel.descriptor.systemImage,
                    onSelect: {}
                )
            }
        guard !items.isEmpty else { return [] }
        return [
            SidebarSectionContribution(
                id: PluginManager.streamingSectionID,
                pluginID: Self.pluginID,
                title: ScenaLocalized.navChannels,
                items: items
            )
        ]
    }

    public func setChannelEnabledThrowing(_ id: String, enabled: Bool) throws {
        let descriptorID = catalogStore.descriptor(for: id)?.id
        try catalogStore.setChannelEnabledThrowing(id, enabled: enabled)
        if !enabled {
            pool.releaseSession(for: id)
            if let descriptorID, descriptorID != id {
                pool.releaseSession(for: descriptorID)
            }
        }
    }

    public func setChannelEnabled(_ id: String, enabled: Bool) {
        let descriptorID = catalogStore.descriptor(for: id)?.id
        guard catalogStore.setChannelEnabled(id, enabled: enabled) else { return }
        if !enabled {
            pool.releaseSession(for: id)
            if let descriptorID, descriptorID != id {
                pool.releaseSession(for: descriptorID)
            }
        }
    }

    public func removeChannel(id: String) throws {
        let descriptorID = catalogStore.descriptor(for: id)?.id
        if catalogStore.isRemovableChannel(id) {
            pool.releaseSession(for: id)
            if let descriptorID, descriptorID != id {
                pool.releaseSession(for: descriptorID)
            }
        }
        try catalogStore.removeChannel(id: id)
    }

    @discardableResult
    public func reloadChannels() -> Set<String> {
        let previousDescriptors = Dictionary(
            uniqueKeysWithValues: catalogStore.channels.map { ($0.id, $0.descriptor.id) }
        )
        let changed = catalogStore.reload()
        for id in changed {
            pool.releaseSession(for: id)
            if let descID = previousDescriptors[id], descID != id {
                pool.releaseSession(for: descID)
            }
        }
        return changed
    }

    public func revealChannelsFolder() {
        catalogStore.ensureDirectories()
        NSWorkspace.shared.open(catalogStore.channelsDir)
    }
}
