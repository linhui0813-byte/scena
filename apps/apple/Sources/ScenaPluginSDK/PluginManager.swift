import AppKit
import Foundation
import Observation
import ScenaDesignSystem
import WebChannelCore

public enum ExternalManifestError: Error, LocalizedError, Equatable {
    case missingWebChannelDescriptor

    public var errorDescription: String? {
        switch self {
        case .missingWebChannelDescriptor:
            return "Manifest declares capability 'webChannel' but omits the 'webChannel' configuration object."
        }
    }
}

public enum ExternalPluginManagementError: Error, LocalizedError, Equatable {
    case invalidPluginName
    case invalidHomeURL
    case duplicatePluginID(String)
    case duplicateWebChannelID(String, String)
    case duplicateDataStoreID(UUID, String)
    case notExternalPlugin(String)
    case pluginNotFound(String)
    case unsafePluginPath(String)
    case invalidManifestImport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPluginName:
            return "Enter a non-empty channel name."
        case .invalidHomeURL:
            return "Home URL must be a valid https:// URL with a host."
        case .duplicatePluginID(let id):
            return "A plugin with ID '\(id)' is already installed."
        case .duplicateWebChannelID(let channelID, let conflictID):
            return "Web channel ID '\(channelID)' conflicts with existing plugin '\(conflictID)'."
        case .duplicateDataStoreID(let storeID, let conflictID):
            return "isolatedDataStoreID '\(storeID.uuidString)' conflicts with existing plugin '\(conflictID)'."
        case .notExternalPlugin(let id):
            return "Built-in plugin '\(id)' cannot be removed."
        case .pluginNotFound(let id):
            return "Plugin '\(id)' was not found."
        case .unsafePluginPath(let id):
            return "Plugin '\(id)' directory is outside the Plugins folder and cannot be removed safely."
        case .invalidManifestImport(let detail):
            return "Invalid plugin manifest: \(detail)"
        }
    }
}

private struct PluginsStateFile: Codable {
    var enabledIds: [String]
    var disabledIds: [String]?
    var pinnedChannelIds: [String]?
    var channelOrder: [String]?
}

@MainActor
@Observable
public final class PluginManager {
    public let appSupportDir: URL
    public let pluginsDir: URL
    public let bundledPluginsDir: URL?
    public let settingsDir: URL
    public let stateFileURL: URL

    public private(set) var registeredManifests: [PluginManifest] = []
    public private(set) var enabledIDs: Set<String> = []
    public private(set) var disabledIDs: Set<String> = []
    public private(set) var pluginErrors: [String: String] = [:]
    public private(set) var revision: Int = 0

    // Preserved verbatim when re-encoding plugins-state.json so legacy channel ordering is never stripped.
    private var legacyPinnedChannelIDs: [String]?
    private var legacyChannelOrder: [String]?

    private var pluginsByID: [String: any ScenaPlugin] = [:]
    private var manifestPathsByID: [String: String] = [:]
    private var activeIDs: Set<String> = []
    private var activeContextsByID: [String: PluginHostContext] = [:]
    private var didFailCorruptStateWithoutBackup: Bool = false

    private let snapshotProvider: @MainActor () -> PlaybackSnapshot
    private let actions: PluginHostActions

    public static func defaultAppSupportDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["SCENA_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("Scena", isDirectory: true)
    }

    public static func defaultBundledPluginsDirectory() -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Plugins", isDirectory: true)
    }

    public init(
        appSupportDir: URL = PluginManager.defaultAppSupportDirectory(),
        bundledPluginsDir: URL? = PluginManager.defaultBundledPluginsDirectory(),
        snapshotProvider: @escaping @MainActor () -> PlaybackSnapshot = { PlaybackSnapshot() },
        actions: PluginHostActions = PluginHostActions()
    ) {
        self.appSupportDir = appSupportDir
        self.pluginsDir = appSupportDir.appendingPathComponent("Plugins", isDirectory: true)
        self.bundledPluginsDir = bundledPluginsDir
        self.settingsDir = appSupportDir.appendingPathComponent("plugin-settings", isDirectory: true)
        self.stateFileURL = appSupportDir.appendingPathComponent("plugins-state.json")
        self.snapshotProvider = snapshotProvider
        self.actions = actions

        loadPersistedState()
    }

    public func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: settingsDir, withIntermediateDirectories: true)
    }

    public static let watchSectionID = "core.watch"
    public static let streamingSectionID = "core.streaming"

    public static let builtInDefaultPluginIDs: Set<String> = Set(
        ScenaTokens.Defaults.enabledPluginIds
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    ).union(["com.scenaplayer.plugin.webchannels"])

    public static func channelSidebarID(for pluginID: String) -> String {
        "\(pluginID).channel"
    }

    public func register(_ plugin: any ScenaPlugin) {
        let manifest = plugin.manifest
        pluginsByID[manifest.id] = plugin
        if !registeredManifests.contains(where: { $0.id == manifest.id }) {
            registeredManifests.append(manifest)
        } else if let idx = registeredManifests.firstIndex(where: { $0.id == manifest.id }) {
            registeredManifests[idx] = manifest
        }
        let autoEnableByDefault = Self.builtInDefaultPluginIDs.contains(manifest.id)
            || manifest.kind == .externalStdio
            || manifest.capabilities.contains(.webChannel)
        if autoEnableByDefault && !disabledIDs.contains(manifest.id) {
            enabledIDs.insert(manifest.id)
        }
        if enabledIDs.contains(manifest.id) && !disabledIDs.contains(manifest.id) {
            activatePlugin(plugin)
        }
        revision += 1
    }

    public func discoverExternalPlugins() {
        _ = discoverExternalPlugins(refreshChangedExternal: false)
    }

    @discardableResult
    private func discoverExternalPlugins(refreshChangedExternal: Bool) -> [String: String] {
        var pathToID: [String: String] = [:]
        var seenExternalIDsLower: [String: String] = [:]
        scanExternalPluginsDirectory(
            pluginsDir,
            isBundledFallback: false,
            refreshChangedExternal: refreshChangedExternal,
            pathToID: &pathToID,
            seenExternalIDsLower: &seenExternalIDsLower
        )
        if let bundledPluginsDir {
            scanExternalPluginsDirectory(
                bundledPluginsDir,
                isBundledFallback: true,
                refreshChangedExternal: refreshChangedExternal,
                pathToID: &pathToID,
                seenExternalIDsLower: &seenExternalIDsLower
            )
        }
        return pathToID
    }

    private func scanExternalPluginsDirectory(
        _ rootDir: URL,
        isBundledFallback: Bool,
        refreshChangedExternal: Bool,
        pathToID: inout [String: String],
        seenExternalIDsLower: inout [String: String]
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDir.path) else { return }
        guard let entries = try? fm.contentsOfDirectory(
            at: rootDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for dir in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = manifestNamesCandidate(in: dir)
            guard let manifestURL else { continue }
            if WebChannelCatalogStore.isWebChannelManifestURL(manifestURL) {
                // Per-site web channels are owned strictly by WebChannelsPlugin / WebChannelCatalogStore.
                continue
            }
            let fallbackID = "external.\(dir.lastPathComponent)"
            do {
                let data = try Data(contentsOf: manifestURL)
                let manifest = try Self.decodeExternalManifest(data: data, pluginDirectoryURL: dir)
                if manifest.capabilities.contains(.webChannel) || manifest.webChannel != nil {
                    continue
                }
                let lowerID = manifest.id.lowercased()
                if let firstPath = seenExternalIDsLower[lowerID] {
                    if !isBundledFallback {
                        pluginErrors[fallbackID] = "Duplicate external plugin ID '\(manifest.id)' conflicts with '\(firstPath)'."
                    }
                    continue
                }
                if let existingEntry = pluginsByID.first(where: { $0.key.lowercased() == lowerID }) {
                    let existingID = existingEntry.key
                    let existing = existingEntry.value
                    if isBundledFallback {
                        continue
                    }
                    if existing.manifest.kind == .inProcess {
                        pluginErrors[fallbackID] = "External plugin conflicts with built-in plugin '\(existingID)'."
                        continue
                    }
                    if existingID != manifest.id {
                        pluginErrors[fallbackID] = "External plugin ID '\(manifest.id)' conflicts (case-insensitive) with '\(existingID)'."
                        continue
                    }
                    if let existingPath = manifestPathsByID[existingID],
                       existingPath != manifestURL.path,
                       fm.fileExists(atPath: existingPath) {
                        pluginErrors[fallbackID] = "Duplicate external plugin ID '\(manifest.id)' conflicts with '\(existingPath)'."
                        continue
                    }
                }
                if let existing = pluginsByID[manifest.id] {
                    seenExternalIDsLower[lowerID] = manifestURL.path
                    pathToID[manifestURL.path] = manifest.id
                    if existing.manifest == manifest && manifestPathsByID[manifest.id] == manifestURL.path {
                        continue
                    }
                    if refreshChangedExternal && existing.manifest != manifest {
                        deactivatePlugin(existing)
                    }
                }
                seenExternalIDsLower[lowerID] = manifestURL.path
                pathToID[manifestURL.path] = manifest.id
                manifestPathsByID[manifest.id] = manifestURL.path
                let plugin = Self.makeExternalPlugin(
                    manifest: manifest,
                    manifestURL: manifestURL,
                    pluginDirectoryURL: dir
                )
                register(plugin)
            } catch {
                pluginErrors[fallbackID] = "Invalid plugin.json: \(error.localizedDescription)"
            }
        }
    }

    public func isRemovableExternalPlugin(_ id: String) -> Bool {
        guard let plugin = pluginsByID[id], plugin.manifest.kind != .inProcess else {
            return false
        }
        return externalPluginDirectory(for: id) != nil
    }

    public func externalPluginDirectory(for id: String) -> URL? {
        guard let manifestPath = manifestPathsByID[id], !manifestPath.isEmpty else {
            return nil
        }
        let pluginsBase = pluginsDir.resolvingSymlinksInPath().standardizedFileURL
        let pluginsBasePrefix = pluginsBase.path.hasSuffix("/") ? pluginsBase.path : pluginsBase.path + "/"
        let parentRaw = URL(fileURLWithPath: manifestPath).deletingLastPathComponent()

        if let attrs = try? FileManager.default.attributesOfItem(atPath: parentRaw.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }

        let parentResolved = parentRaw.resolvingSymlinksInPath().standardizedFileURL
        let dirName = parentResolved.lastPathComponent
        guard !dirName.isEmpty,
              dirName != ".",
              dirName != "..",
              parentResolved.path != pluginsBase.path,
              parentResolved.path.hasPrefix(pluginsBasePrefix),
              parentResolved.deletingLastPathComponent().path == pluginsBase.path else {
            return nil
        }
        return parentResolved
    }

    @discardableResult
    public func importExternalPlugin(from sourceURL: URL) throws -> PluginManifest {
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedSource.path, isDirectory: &isDir) else {
            throw ExternalPluginManagementError.invalidManifestImport("Selected path does not exist.")
        }

        let isDirectoryImport = isDir.boolValue
        let sourceManifestURL: URL
        if isDirectoryImport {
            sourceManifestURL = resolvedSource.appendingPathComponent("plugin.json")
            var manifestIsDir: ObjCBool = false
            guard fm.fileExists(atPath: sourceManifestURL.path, isDirectory: &manifestIsDir), !manifestIsDir.boolValue else {
                throw ExternalPluginManagementError.invalidManifestImport("Selected folder does not contain a plugin.json file.")
            }
            let pluginsBase = pluginsDir.resolvingSymlinksInPath().standardizedFileURL
            let sourcePrefix = resolvedSource.path.hasSuffix("/") ? resolvedSource.path : resolvedSource.path + "/"
            if pluginsBase.path == resolvedSource.path || pluginsBase.path.hasPrefix(sourcePrefix) {
                throw ExternalPluginManagementError.invalidManifestImport("Cannot import the Plugins directory itself.")
            }
            let ytDlpDir = pluginsBase.appendingPathComponent("yt-dlp", isDirectory: true)
            if resolvedSource.path == ytDlpDir.path || resolvedSource.path.hasPrefix(ytDlpDir.path + "/") {
                throw ExternalPluginManagementError.invalidManifestImport("Cannot import from the managed yt-dlp directory.")
            }
        } else {
            guard resolvedSource.lastPathComponent == "plugin.json" || resolvedSource.pathExtension.lowercased() == "json" else {
                throw ExternalPluginManagementError.invalidManifestImport("Select a plugin.json manifest or a plugin folder.")
            }
            sourceManifestURL = resolvedSource
        }

        let data: Data
        let validatedManifest: PluginManifest
        let manifest: PluginManifest
        do {
            data = try Data(contentsOf: sourceManifestURL)
            manifest = try Self.decodeExternalManifest(
                data: data,
                pluginDirectoryURL: isDirectoryImport ? resolvedSource : nil
            )
        } catch {
            throw ExternalPluginManagementError.invalidManifestImport(error.localizedDescription)
        }
        validatedManifest = manifest
        if manifest.kind == .externalWebChannel || manifest.capabilities.contains(.webChannel) || manifest.webChannel != nil {
            throw ExternalPluginManagementError.invalidManifestImport("Web channel manifests must be imported via WebChannelCatalogStore into Channels/.")
        }

        let trimmedID = validatedManifest.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw ExternalPluginManagementError.invalidManifestImport("Manifest requires a non-empty id.")
        }
        guard !hasPluginIDCaseInsensitive(trimmedID) else {
            throw ExternalPluginManagementError.duplicatePluginID(trimmedID)
        }

        if !isDirectoryImport {
            if let wc = validatedManifest.webChannel, (wc.userScriptPath != nil || wc.customCSSPath != nil) {
                throw ExternalPluginManagementError.invalidManifestImport(
                    "Manifest references local script or CSS assets; import the plugin folder instead."
                )
            }
            if validatedManifest.kind == .externalStdio, validatedManifest.executablePath != nil {
                throw ExternalPluginManagementError.invalidManifestImport(
                    "Manifest references an executable; import the plugin folder instead."
                )
            }
        }

        let slugSource = validatedManifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (trimmedID.split(separator: ".").last.map(String.init) ?? trimmedID)
            : validatedManifest.name
        let baseSlug = Self.pluginSlug(from: slugSource)

        ensureDirectories()
        let targetDir = availablePluginDirectory(baseSlug: baseSlug)
        let targetManifestURL = targetDir.appendingPathComponent("plugin.json")

        do {
            if isDirectoryImport {
                try fm.copyItem(at: resolvedSource, to: targetDir)
            } else {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: false)
                try data.write(to: targetManifestURL, options: .atomic)
            }
            let copiedData = try Data(contentsOf: targetManifestURL)
            return try installAndActivateExternalPlugin(
                data: copiedData,
                targetDir: targetDir,
                targetManifestURL: targetManifestURL
            )
        } catch {
            if Self.itemOrSymlinkExists(at: targetDir) {
                try? fm.removeItem(at: targetDir)
            }
            if let mgmt = error as? ExternalPluginManagementError {
                throw mgmt
            }
            throw ExternalPluginManagementError.invalidManifestImport(error.localizedDescription)
        }
    }

    public func removeExternalPlugin(id: String) throws {
        guard let plugin = pluginsByID[id] else {
            throw ExternalPluginManagementError.pluginNotFound(id)
        }
        guard plugin.manifest.kind != .inProcess else {
            throw ExternalPluginManagementError.notExternalPlugin(id)
        }
        guard let pluginDir = externalPluginDirectory(for: id) else {
            throw ExternalPluginManagementError.unsafePluginPath(id)
        }

        deactivatePlugin(plugin)
        if Self.itemOrSymlinkExists(at: pluginDir) {
            try FileManager.default.removeItem(at: pluginDir)
        }

        pluginsByID.removeValue(forKey: id)
        registeredManifests.removeAll { $0.id == id }
        manifestPathsByID.removeValue(forKey: id)
        enabledIDs.remove(id)
        disabledIDs.remove(id)
        activeIDs.remove(id)
        activeContextsByID.removeValue(forKey: id)
        pluginErrors.removeValue(forKey: id)
        pluginErrors.removeValue(forKey: "external.\(pluginDir.lastPathComponent)")
        savePersistedState()
        revision += 1
    }

    public func reloadExternalPlugins() {
        var changed = false

        let externalIDs = registeredManifests
            .filter { $0.kind != .inProcess }
            .map(\.id)

        for id in externalIDs {
            let shouldDropBeforeScan: Bool
            if let path = manifestPathsByID[id], FileManager.default.fileExists(atPath: path) {
                let dirURL = URL(fileURLWithPath: path).deletingLastPathComponent()
                if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                   let decoded = try? Self.decodeExternalManifest(data: data, pluginDirectoryURL: dirURL) {
                    shouldDropBeforeScan = (decoded.id != id)
                } else {
                    shouldDropBeforeScan = false
                }
            } else {
                shouldDropBeforeScan = true
            }
            if shouldDropBeforeScan {
                removeStaleExternalEntry(id: id)
                changed = true
            }
        }

        let staleExternalErrorKeys = pluginErrors.keys.filter { $0.hasPrefix("external.") }
        for key in staleExternalErrorKeys {
            pluginErrors.removeValue(forKey: key)
            changed = true
        }

        let discoveredPathToID = discoverExternalPlugins(refreshChangedExternal: true)

        // Drop stale entries whose plugin directory changed its manifest ID or became invalid/duplicate on reload.
        let remainingExternalIDs = registeredManifests
            .filter { $0.kind != .inProcess }
            .map(\.id)
        for id in remainingExternalIDs {
            guard let oldPath = manifestPathsByID[id] else { continue }
            if discoveredPathToID[oldPath] != id {
                removeStaleExternalEntry(id: id)
                changed = true
            }
        }

        if changed {
            revision += 1
        }
    }

    private func removeStaleExternalEntry(id: String) {
        if let plugin = pluginsByID[id] {
            deactivatePlugin(plugin)
        }
        pluginsByID.removeValue(forKey: id)
        registeredManifests.removeAll { $0.id == id }
        manifestPathsByID.removeValue(forKey: id)
        activeIDs.remove(id)
        activeContextsByID.removeValue(forKey: id)
        pluginErrors.removeValue(forKey: id)
    }

    private func installAndActivateExternalPlugin(
        data: Data,
        targetDir: URL,
        targetManifestURL: URL
    ) throws -> PluginManifest {
        let manifest = try Self.decodeExternalManifest(data: data, pluginDirectoryURL: targetDir)
        if let conflict = pluginsByID.keys.first(where: { $0.lowercased() == manifest.id.lowercased() && $0 != manifest.id }) {
            throw ExternalPluginManagementError.duplicatePluginID(conflict)
        }
        let plugin = Self.makeExternalPlugin(
            manifest: manifest,
            manifestURL: targetManifestURL,
            pluginDirectoryURL: targetDir
        )
        let id = manifest.id
        let previousPlugin = pluginsByID[id]
        let previousManifestIndex = registeredManifests.firstIndex(where: { $0.id == id })
        let previousManifest = previousManifestIndex.map { registeredManifests[$0] }
        let previousManifestPath = manifestPathsByID[id]
        let wasEnabled = enabledIDs.contains(id)
        let wasDisabled = disabledIDs.contains(id)

        pluginsByID[id] = plugin
        if let idx = previousManifestIndex {
            registeredManifests[idx] = manifest
        } else {
            registeredManifests.append(manifest)
        }
        manifestPathsByID[id] = targetManifestURL.path
        disabledIDs.remove(id)
        enabledIDs.insert(id)

        do {
            try activatePluginThrowing(plugin)
        } catch {
            if let previousPlugin {
                pluginsByID[id] = previousPlugin
            } else {
                pluginsByID.removeValue(forKey: id)
            }
            if let previousManifest, let idx = previousManifestIndex {
                registeredManifests[idx] = previousManifest
            } else {
                registeredManifests.removeAll { $0.id == id }
            }
            if let previousManifestPath {
                manifestPathsByID[id] = previousManifestPath
            } else {
                manifestPathsByID.removeValue(forKey: id)
            }
            if wasEnabled { enabledIDs.insert(id) } else { enabledIDs.remove(id) }
            if wasDisabled { disabledIDs.insert(id) } else { disabledIDs.remove(id) }
            activeIDs.remove(id)
            activeContextsByID.removeValue(forKey: id)
            pluginErrors.removeValue(forKey: id)
            throw error
        }

        pluginErrors.removeValue(forKey: "external.\(targetDir.lastPathComponent)")
        savePersistedState()
        revision += 1
        return manifest
    }

    private func hasPluginIDCaseInsensitive(_ id: String) -> Bool {
        let lower = id.lowercased()
        return pluginsByID.keys.contains { $0.lowercased() == lower }
            || registeredManifests.contains { $0.id.lowercased() == lower }
    }

    private func availablePluginDirectory(baseSlug: String) -> URL {
        let sanitized = baseSlug.isEmpty ? "plugin" : baseSlug
        var suffix = 1
        while true {
            let candidateName = suffix == 1 ? sanitized : "\(sanitized)-\(suffix)"
            let candidateURL = pluginsDir.appendingPathComponent(candidateName, isDirectory: true)
            if candidateName.lowercased() != "yt-dlp" && !Self.itemOrSymlinkExists(at: candidateURL) {
                return candidateURL
            }
            suffix += 1
        }
    }

    private static func itemOrSymlinkExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func pluginSlug(from raw: String) -> String {
        let folded = raw.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        var result = ""
        var pendingHyphen = false
        for scalar in folded.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                if pendingHyphen && !result.isEmpty {
                    result.append("-")
                }
                result.unicodeScalars.append(scalar)
                pendingHyphen = false
            } else if scalar.value >= 65 && scalar.value <= 90 {
                if pendingHyphen && !result.isEmpty {
                    result.append("-")
                }
                if let lowered = UnicodeScalar(scalar.value + 32) {
                    result.unicodeScalars.append(lowered)
                }
                pendingHyphen = false
            } else {
                pendingHyphen = true
            }
        }
        if result.isEmpty {
            let shortHash = WebChannelDescriptor.deterministicStoreUUID(for: raw)
                .uuidString
                .replacingOccurrences(of: "-", with: "")
                .prefix(8)
                .lowercased()
            return "channel-\(shortHash)"
        }
        return result
    }

    private func manifestNamesCandidate(in dir: URL) -> URL? {
        let manifestURL = dir.appendingPathComponent("plugin.json")
        return FileManager.default.fileExists(atPath: manifestURL.path) ? manifestURL : nil
    }

    private static func makeExternalPlugin(
        manifest: PluginManifest,
        manifestURL: URL,
        pluginDirectoryURL: URL
    ) -> any ScenaPlugin {
        ExternalStdioPlugin(
            manifest: manifest,
            manifestURL: manifestURL,
            pluginDirectoryURL: pluginDirectoryURL
        )
    }

    public func setPluginEnabled(_ id: String, enabled: Bool) {
        guard let plugin = pluginsByID[id] else { return }
        if enabled {
            disabledIDs.remove(id)
            enabledIDs.insert(id)
            activatePlugin(plugin)
        } else {
            enabledIDs.remove(id)
            disabledIDs.insert(id)
            deactivatePlugin(plugin)
        }
        savePersistedState()
        revision += 1
    }

    public func isEnabled(_ id: String) -> Bool {
        enabledIDs.contains(id) && activeIDs.contains(id)
    }

    public func hasActiveCapability(_ capability: PluginCapability) -> Bool {
        _ = revision
        return activePlugins.contains { $0.manifest.capabilities.contains(capability) }
    }

    public var activePlugins: [any ScenaPlugin] {
        _ = revision
        return registeredManifests.compactMap { manifest in
            guard activeIDs.contains(manifest.id) else { return nil }
            return pluginsByID[manifest.id]
        }
    }

    public var mediaSourcePlugins: [any ScenaPlugin] {
        activePlugins.filter { $0.manifest.capabilities.contains(.mediaSource) }
    }

    public var workspaceStagePlugins: [any ScenaPlugin] {
        activePlugins.filter { $0.manifest.capabilities.contains(.workspaceStage) }
    }

    public var settingsTabs: [PluginSettingsTab] {
        activePlugins
            .filter { $0.manifest.capabilities.contains(.settingsPane) }
            .compactMap { $0.makeSettingsTab() }
    }

    public var sidebarSections: [SidebarSectionContribution] {
        var watchItems: [SidebarNavItem] = []
        for plugin in activePlugins {
            if plugin.manifest.capabilities.contains(.mediaSource) ||
                plugin.manifest.capabilities.contains(.workspaceStage) {
                let contributed = plugin.makeSidebarSections()
                if !contributed.isEmpty {
                    watchItems.append(contentsOf: contributed.flatMap(\.items))
                } else if plugin.manifest.capabilities.contains(.workspaceStage) {
                    watchItems.append(
                        SidebarNavItem(
                            id: "\(plugin.manifest.id).stage",
                            title: plugin.manifest.name,
                            systemImage: plugin.manifest.capabilities.first(where: { $0 == .workspaceStage })?.systemImage ?? "square.grid.3x3.fill",
                            onSelect: {}
                        )
                    )
                }
            }
        }

        var result: [SidebarSectionContribution] = []
        if !watchItems.isEmpty {
            result.append(
                SidebarSectionContribution(
                    id: Self.watchSectionID,
                    pluginID: Self.watchSectionID,
                    title: ScenaLocalized.navWatch,
                    items: watchItems
                )
            )
        }

        var channelItems: [SidebarNavItem] = []
        for plugin in activePlugins where plugin.manifest.capabilities.contains(.webChannel) {
            let contributed = plugin.makeSidebarSections()
            channelItems.append(contentsOf: contributed.flatMap(\.items))
        }
        if !channelItems.isEmpty {
            result.append(
                SidebarSectionContribution(
                    id: Self.streamingSectionID,
                    pluginID: Self.streamingSectionID,
                    title: ScenaLocalized.navChannels,
                    items: channelItems
                )
            )
        }

        return result
    }

    public func workspaceStagePlugin(forSidebarItemID id: String) -> (any ScenaPlugin)? {
        for plugin in workspaceStagePlugins {
            let contributed = plugin.makeSidebarSections()
            if contributed.contains(where: { section in section.items.contains(where: { $0.id == id }) }) {
                return plugin
            }
            if id == "\(plugin.manifest.id).stage" {
                return plugin
            }
        }
        return nil
    }

    public func inspectMedia(url: URL, duration: Double) async -> MediaInspectResult? {
        for plugin in overlayPlugins {
            if let result = await plugin.inspectMedia(url: url, duration: duration),
               result.overlay != nil || result.inspector != nil {
                return result
            }
        }
        return nil
    }

    public func libraryFolders() -> [URL] {
        var seen = Set<String>()
        var folders: [URL] = []
        for plugin in mediaSourcePlugins {
            for url in plugin.providedLibraryFolders() {
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted {
                    folders.append(url.standardizedFileURL)
                }
            }
        }
        return folders
    }

    public func libraryItems() -> [URL] {
        var seen = Set<String>()
        var items: [URL] = []
        for plugin in mediaSourcePlugins {
            for url in plugin.providedLibraryItems() {
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted {
                    items.append(url.standardizedFileURL)
                }
            }
        }
        return items
    }

    public func sidebarItem(id: String) -> SidebarNavItem? {
        for section in sidebarSections {
            if let match = section.items.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    public var overlayPlugins: [any ScenaPlugin] {
        activePlugins.filter { $0.manifest.capabilities.contains(.playerOverlay) }
    }

    public var urlResolverPlugins: [any ScenaPlugin] {
        activePlugins.filter { $0.manifest.capabilities.contains(.urlResolver) }
    }

    public func resolveURL(
        _ url: URL,
        maxHeight: Int = 1080
    ) async throws -> (plugin: any ScenaPlugin, resolved: ResolvedMediaResult)? {
        guard ExternalStdioPlugin.validatedHTTPURL(url.absoluteString) != nil else {
            return nil
        }
        var firstError: Error?
        for plugin in urlResolverPlugins {
            do {
                if let resolved = try await plugin.resolveURL(url, maxHeight: maxHeight) {
                    return (plugin: plugin, resolved: resolved)
                }
            } catch {
                if error is CancellationError {
                    throw error
                }
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw firstError
        }
        return nil
    }

    public var inspectorPanes: [PluginInspectorPane] {
        activePlugins
            .filter { $0.manifest.capabilities.contains(.inspectorPane) }
            .compactMap { $0.makeInspectorPane() }
    }

    public func notifyMediaChanged(url: URL?) {
        for plugin in activePlugins {
            plugin.mediaDidChange(url: url)
        }
    }

    public func notifyPlaybackPosition(url: URL, time: Double, duration: Double) {
        for plugin in activePlugins {
            plugin.playbackPositionDidUpdate(url: url, time: time, duration: duration)
        }
    }

    public func pluginSummaryRecords() -> [PluginSummaryRecord] {
        _ = revision
        return registeredManifests.map { manifest in
            PluginSummaryRecord(
                id: manifest.id,
                name: manifest.name,
                version: manifest.version,
                kind: manifest.kind,
                capabilities: manifest.capabilities,
                enabled: activeIDs.contains(manifest.id),
                author: manifest.author,
                summary: manifest.summary,
                error: pluginErrors[manifest.id],
                manifestPath: manifestPathsByID[manifest.id]
            )
        }
    }

    public func revealPluginsFolder() {
        ensureDirectories()
        NSWorkspace.shared.open(pluginsDir)
    }

    public func plugin(id: String) -> (any ScenaPlugin)? {
        pluginsByID[id]
    }

    private func makePluginHostContext(for id: String) -> PluginHostContext {
        var pluginActions = actions
        pluginActions.reportError = { [weak self] message in
            guard let self else { return }
            if let message, !message.isEmpty {
                self.pluginErrors[id] = message
            } else {
                self.pluginErrors.removeValue(forKey: id)
            }
            self.revision += 1
        }
        pluginActions.inspectMedia = { [weak self] url, duration in
            guard let self else { return nil }
            return await self.inspectMedia(url: url, duration: duration)
        }
        pluginActions.resolveURL = { [weak self] url, maxHeight in
            guard let self else { return nil }
            return try await self.resolveURL(url, maxHeight: maxHeight)?.resolved
        }
        pluginActions.libraryFolders = { [weak self] in
            guard let self else { return [] }
            return self.libraryFolders()
        }
        pluginActions.libraryItems = { [weak self] in
            guard let self else { return [] }
            return self.libraryItems()
        }
        return PluginHostContext(
            pluginID: id,
            settingsDirectoryURL: settingsDir,
            snapshotProvider: snapshotProvider,
            actions: pluginActions
        )
    }

    private func activatePluginThrowing(_ plugin: any ScenaPlugin) throws {
        let id = plugin.manifest.id
        guard !activeIDs.contains(id) else { return }
        let context = makePluginHostContext(for: id)
        try plugin.activate(context: context)
        activeContextsByID[id] = context
        activeIDs.insert(id)
        pluginErrors.removeValue(forKey: id)
        if let currentURL = snapshotProvider().currentURL {
            plugin.mediaDidChange(url: currentURL)
        }
    }

    private func activatePlugin(_ plugin: any ScenaPlugin) {
        let id = plugin.manifest.id
        guard !activeIDs.contains(id) else { return }
        do {
            try activatePluginThrowing(plugin)
        } catch {
            pluginErrors[id] = error.localizedDescription
            activeContextsByID.removeValue(forKey: id)
            enabledIDs.remove(id)
            activeIDs.remove(id)
        }
    }

    private func deactivatePlugin(_ plugin: any ScenaPlugin) {
        let id = plugin.manifest.id
        guard activeIDs.contains(id) else { return }
        plugin.deactivate()
        activeContextsByID.removeValue(forKey: id)
        activeIDs.remove(id)
    }

    private static func migrateLegacyPluginID(_ id: String) -> String {
        if id.hasPrefix("com.scena.plugin.") {
            return "com.scenaplayer.plugin." + id.dropFirst("com.scena.plugin.".count)
        }
        return id
    }

    private func migrateLegacyPluginSettingsIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: settingsDir, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files {
            let name = file.lastPathComponent
            guard name.hasPrefix("com.scena.plugin."), name.hasSuffix(".json") else { continue }
            let migratedName = "com.scenaplayer.plugin." + name.dropFirst("com.scena.plugin.".count)
            let dest = settingsDir.appendingPathComponent(migratedName)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            try? fm.moveItem(at: file, to: dest)
        }
    }

    private func loadPersistedState() {
        migrateLegacyPluginSettingsIfNeeded()
        guard FileManager.default.fileExists(atPath: stateFileURL.path) else {
            enabledIDs = Self.builtInDefaultPluginIDs
            disabledIDs = []
            legacyPinnedChannelIDs = nil
            legacyChannelOrder = nil
            didFailCorruptStateWithoutBackup = false
            return
        }
        if let data = try? Data(contentsOf: stateFileURL),
           let parsed = try? JSONDecoder().decode(PluginsStateFile.self, from: data) {
            didFailCorruptStateWithoutBackup = false
            let migratedEnabled = parsed.enabledIds.map(Self.migrateLegacyPluginID)
            let migratedDisabled = (parsed.disabledIds ?? []).map(Self.migrateLegacyPluginID)
            enabledIDs = Set(migratedEnabled)
            disabledIDs = Set(migratedDisabled)
            enabledIDs.subtract(disabledIDs)
            legacyPinnedChannelIDs = parsed.pinnedChannelIds
            legacyChannelOrder = parsed.channelOrder
            if migratedEnabled != parsed.enabledIds || migratedDisabled != (parsed.disabledIds ?? []) {
                savePersistedState()
            }
        } else {
            let backupURL = CorruptFileBackup.preserve(at: stateFileURL)
            didFailCorruptStateWithoutBackup = (backupURL == nil)
            if let backupURL {
                pluginErrors["com.scenaplayer.host.state"] = "Recovered from corrupt plugins-state.json (backup saved to \(backupURL.lastPathComponent))."
            } else {
                pluginErrors["com.scenaplayer.host.state"] = "Failed to parse plugins-state.json and backup failed; refusing to overwrite."
            }
            enabledIDs = Self.builtInDefaultPluginIDs
            disabledIDs = []
            legacyPinnedChannelIDs = nil
            legacyChannelOrder = nil
            if backupURL != nil {
                savePersistedState()
            }
        }
    }

    private func savePersistedState() {
        guard !didFailCorruptStateWithoutBackup else { return }
        do {
            try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
            let payload = PluginsStateFile(
                enabledIds: enabledIDs.sorted(),
                disabledIds: disabledIDs.sorted(),
                pinnedChannelIds: legacyPinnedChannelIDs,
                channelOrder: legacyChannelOrder
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: stateFileURL, options: .atomic)
        } catch {
            pluginErrors["com.scenaplayer.host.state"] = "Failed to save plugins-state.json: \(error.localizedDescription)"
        }
    }

    nonisolated public static func decodeExternalManifest(
        data: Data,
        pluginDirectoryURL: URL? = nil
    ) throws -> PluginManifest {
        struct RawExternalManifest: Codable {
            let id: String
            let name: String
            let version: String
            let summary: String?
            let capabilities: [PluginCapability]
            let permissions: [String]?
            let author: String?
            let executablePath: String?
            let executable: String?
            let webChannel: WebChannelDescriptor?
        }

        let raw = try JSONDecoder().decode(RawExternalManifest.self, from: data)
        let declaresWebChannel = raw.capabilities.contains(.webChannel) || raw.webChannel != nil

        if declaresWebChannel {
            guard let rawChannel = raw.webChannel else {
                throw ExternalManifestError.missingWebChannelDescriptor
            }
            let resolvedChannel = rawChannel.resolved(
                fallbackID: raw.id,
                fallbackName: raw.name
            )
            let validatedChannel = try resolvedChannel.validated()
            if let pluginDirectoryURL {
                if let scriptPath = validatedChannel.userScriptPath {
                    _ = try WebChannelNavigationPolicy.validatedAssetURL(
                        relativePath: scriptPath,
                        pluginDirectoryURL: pluginDirectoryURL
                    )
                }
                if let cssPath = validatedChannel.customCSSPath {
                    _ = try WebChannelNavigationPolicy.validatedAssetURL(
                        relativePath: cssPath,
                        pluginDirectoryURL: pluginDirectoryURL
                    )
                }
            }
            var caps = raw.capabilities
            if !caps.contains(.webChannel) {
                caps.append(.webChannel)
            }
            return PluginManifest(
                id: raw.id,
                name: raw.name,
                version: raw.version,
                summary: raw.summary ?? "External streaming web channel",
                kind: .externalWebChannel,
                capabilities: caps,
                permissions: raw.permissions ?? ["network.outbound"],
                author: raw.author ?? "Third-party",
                executablePath: nil,
                webChannel: validatedChannel
            )
        }

        let execCandidate = raw.executablePath ?? raw.executable
        return PluginManifest(
            id: raw.id,
            name: raw.name,
            version: raw.version,
            summary: raw.summary ?? "External JSON-RPC plugin",
            kind: .externalStdio,
            capabilities: raw.capabilities,
            permissions: raw.permissions ?? [],
            author: raw.author ?? "Third-party",
            executablePath: execCandidate,
            webChannel: nil
        )
    }
}
