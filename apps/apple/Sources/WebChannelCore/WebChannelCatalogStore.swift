import Darwin
import Foundation
import Observation

public enum WebChannelCatalogError: Error, LocalizedError, Equatable {
    case invalidChannelName
    case invalidHomeURL
    case duplicateChannelID(String)
    case duplicateDataStoreID(UUID, String)
    case notRemovableChannel(String)
    case channelNotFound(String)
    case unsafeChannelPath(String)
    case invalidManifestImport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidChannelName:
            return "Enter a non-empty channel name."
        case .invalidHomeURL:
            return "Home URL must be a valid https:// URL with a host."
        case .duplicateChannelID(let id):
            return "A web channel with ID '\(id)' is already installed."
        case .duplicateDataStoreID(let storeID, let conflictID):
            return "isolatedDataStoreID '\(storeID.uuidString)' conflicts with existing channel '\(conflictID)'."
        case .notRemovableChannel(let id):
            return "Channel '\(id)' cannot be removed."
        case .channelNotFound(let id):
            return "Channel '\(id)' was not found."
        case .unsafeChannelPath(let id):
            return "Channel '\(id)' path is outside the allowed directories or is not a web channel."
        case .invalidManifestImport(let detail):
            return "Invalid channel manifest: \(detail)"
        }
    }
}

public struct DiscoveredWebChannel: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let summary: String
    public let author: String
    public let isBuiltIn: Bool
    public let isLegacyPluginsFallback: Bool
    public let descriptor: WebChannelDescriptor
    public let manifestURL: URL?
    public let directoryURL: URL?

    public init(
        id: String,
        name: String,
        version: String,
        summary: String,
        author: String,
        isBuiltIn: Bool,
        isLegacyPluginsFallback: Bool,
        descriptor: WebChannelDescriptor,
        manifestURL: URL?,
        directoryURL: URL?
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.summary = summary
        self.author = author
        self.isBuiltIn = isBuiltIn
        self.isLegacyPluginsFallback = isLegacyPluginsFallback
        self.descriptor = descriptor
        self.manifestURL = manifestURL
        self.directoryURL = directoryURL
    }
}

private struct ChannelsStateFile: Codable {
    var disabledChannelIDs: [String]
    var pinnedChannelIDs: [String]
    var channelOrder: [String]
    var migratedFromPluginsState: Bool
}

private struct LegacyPluginsStateSnapshot: Decodable {
    var disabledIds: [String]?
    var pinnedChannelIds: [String]?
    var channelOrder: [String]?
}

private struct RawChannelManifest: Codable {
    let id: String
    let name: String
    let version: String?
    let summary: String?
    let author: String?
    let capabilities: [String]?
    let permissions: [String]?
    let executablePath: String?
    let executable: String?
    let webChannel: WebChannelDescriptor?
}

private struct EncodedChannelManifest: Codable {
    let id: String
    let name: String
    let version: String
    let summary: String
    let capabilities: [String]
    let permissions: [String]
    let author: String
    let webChannel: WebChannelDescriptor
}

/// Canonical macOS web channel catalog owning built-in + user `Channels/` discovery,
/// read-only legacy `Plugins/` fallback, `channels-state.json` persistence (`0600`),
/// and one-time non-destructive migration from `plugins-state.json`.
@MainActor
@Observable
public final class WebChannelCatalogStore {
    public static let stateFileName = "channels-state.json"
    public static let defaultReservedPluginIDs: Set<String> = [
        "com.scenaplayer.plugin.library",
        "com.scenaplayer.plugin.podcasts",
        "com.scenaplayer.plugin.tubewall",
        "com.scenaplayer.plugin.webchannels",
        "com.scenaplayer.plugin.ytdlp"
    ]

    public let appSupportDir: URL
    public let channelsDir: URL
    public let legacyPluginsDir: URL
    public let stateFileURL: URL
    public let stateLockFileURL: URL
    public let legacyPluginsStateFileURL: URL
    public var reservedPluginIDs: Set<String> = WebChannelCatalogStore.defaultReservedPluginIDs

    public private(set) var channels: [DiscoveredWebChannel] = []
    public private(set) var disabledChannelIDs: Set<String> = []
    public private(set) var pinnedChannelIDs: [String] = []
    public private(set) var channelOrder: [String] = []
    public private(set) var migratedFromPluginsState: Bool = false
    public private(set) var channelErrors: [String: String] = [:]
    public private(set) var revision: Int = 0
    public private(set) var lastCorruptBackupURL: URL?

    private var channelsByID: [String: DiscoveredWebChannel] = [:]
    private var didFailCorruptStateWithoutBackup: Bool = false
    private var didLoadStateFromDisk: Bool = false
    private var stateFileCorruptRecovered: Bool = false

    public init(appSupportDir: URL, reservedPluginIDs: Set<String> = WebChannelCatalogStore.defaultReservedPluginIDs) {
        self.appSupportDir = appSupportDir
        self.channelsDir = appSupportDir.appendingPathComponent("Channels", isDirectory: true)
        self.legacyPluginsDir = appSupportDir.appendingPathComponent("Plugins", isDirectory: true)
        self.stateFileURL = appSupportDir.appendingPathComponent(Self.stateFileName)
        self.stateLockFileURL = appSupportDir.appendingPathComponent(".channels-state.lock")
        self.legacyPluginsStateFileURL = appSupportDir.appendingPathComponent("plugins-state.json")
        self.reservedPluginIDs = reservedPluginIDs

        loadState()
        _ = discoverAllChannels()
        migrateFromLegacyPluginsStateIfNeeded()
    }

    public func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: channelsDir, withIntermediateDirectories: true)
    }

    // MARK: - Queries

    public var orderedChannels: [DiscoveredWebChannel] {
        _ = revision
        return ordered(channels)
    }

    public var enabledChannels: [DiscoveredWebChannel] {
        orderedChannels.filter { isChannelEnabled($0.id) }
    }

    public func channel(id: String) -> DiscoveredWebChannel? {
        if let direct = channelsByID[id] {
            return direct
        }
        return channels.first { $0.descriptor.id == id }
    }

    public func descriptor(for id: String) -> WebChannelDescriptor? {
        channel(id: id)?.descriptor
    }

    public func directoryURL(for id: String) -> URL? {
        channel(id: id)?.directoryURL
    }

    public func isChannelEnabled(_ id: String) -> Bool {
        guard let resolvedID = channel(id: id)?.id ?? nonEmpty(id) else { return false }
        return !disabledChannelIDs.contains(resolvedID)
    }

    public func isChannelPinned(_ id: String) -> Bool {
        let resolvedID = channel(id: id)?.id ?? id
        return pinnedChannelIDs.contains(resolvedID)
    }

    public func ordered(_ items: [DiscoveredWebChannel]) -> [DiscoveredWebChannel] {
        let orderLookup = Dictionary(uniqueKeysWithValues: channelOrder.enumerated().map { ($0.element, $0.offset) })
        let pinnedSet = Set(pinnedChannelIDs)
        let pinLookup = Dictionary(uniqueKeysWithValues: pinnedChannelIDs.enumerated().map { ($0.element, $0.offset) })
        return items.enumerated().sorted { lhs, rhs in
            let lPinned = pinnedSet.contains(lhs.element.id)
            let rPinned = pinnedSet.contains(rhs.element.id)
            if lPinned != rPinned {
                return lPinned
            }
            if lPinned, let li = pinLookup[lhs.element.id], let ri = pinLookup[rhs.element.id], li != ri {
                return li < ri
            }
            let lOrder = orderLookup[lhs.element.id] ?? Int.max
            let rOrder = orderLookup[rhs.element.id] ?? Int.max
            if lOrder != rOrder {
                return lOrder < rOrder
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - State Mutations

    public func setChannelEnabledThrowing(_ id: String, enabled: Bool) throws {
        guard let resolved = channel(id: id) else {
            throw WebChannelCatalogError.channelNotFound(id)
        }
        try mutateStateAndSave { state in
            var disabled = Set(state.disabledChannelIDs)
            if enabled {
                disabled.remove(resolved.id)
            } else {
                disabled.insert(resolved.id)
            }
            state.disabledChannelIDs = disabled.sorted()
        }
    }

    @discardableResult
    public func setChannelEnabled(_ id: String, enabled: Bool) -> Bool {
        do {
            try setChannelEnabledThrowing(id, enabled: enabled)
            return true
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
            return false
        }
    }

    public func togglePinChannel(_ id: String) {
        guard let resolved = channel(id: id) else { return }
        do {
            try mutateStateAndSave { state in
                if let idx = state.pinnedChannelIDs.firstIndex(of: resolved.id) {
                    state.pinnedChannelIDs.remove(at: idx)
                } else {
                    state.pinnedChannelIDs.append(resolved.id)
                }
            }
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
        }
    }

    public func moveChannel(id: String, offset: Int) {
        let allIDs = orderedChannels.map(\.id)
        guard let currentIndex = allIDs.firstIndex(of: id) else { return }
        let targetIndex = max(0, min(allIDs.count - 1, currentIndex + offset))
        guard targetIndex != currentIndex else { return }
        var updated = allIDs
        let moved = updated.remove(at: currentIndex)
        updated.insert(moved, at: targetIndex)
        do {
            try mutateStateAndSave { state in
                state.channelOrder = updated
                if let pIdx = state.pinnedChannelIDs.firstIndex(of: id), state.pinnedChannelIDs.count > 1 {
                    let newPinIndex = max(0, min(state.pinnedChannelIDs.count - 1, pIdx + offset))
                    if newPinIndex != pIdx {
                        let pinMoved = state.pinnedChannelIDs.remove(at: pIdx)
                        state.pinnedChannelIDs.insert(pinMoved, at: newPinIndex)
                    }
                }
            }
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
        }
    }

    public func reorderChannels(from source: IndexSet, to destination: Int, within ids: [String]) {
        guard !ids.isEmpty else { return }
        var reordered = ids
        let moving = source.sorted().reversed().compactMap { idx -> String? in
            guard reordered.indices.contains(idx) else { return nil }
            return reordered.remove(at: idx)
        }.reversed()
        let insertAt = min(reordered.count, max(0, destination - source.filter { $0 < destination }.count))
        reordered.insert(contentsOf: moving, at: insertAt)

        let full = orderedChannels.map(\.id)
        let subset = Set(ids)
        var cursor = 0
        let nextOrder = full.map { item in
            if subset.contains(item) {
                defer { cursor += 1 }
                return reordered[cursor]
            }
            return item
        }
        do {
            try mutateStateAndSave { state in
                state.channelOrder = nextOrder
            }
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
        }
    }

    // MARK: - Reload & CRUD

    /// Re-reads `channels-state.json` and re-scans built-ins, `Channels/`, and read-only legacy `Plugins/`. Returns IDs removed or changed.
    @discardableResult
    public func reload() -> Set<String> {
        loadState()
        let previous = channelsByID
        let current = discoverAllChannels()
        migrateFromLegacyPluginsStateIfNeeded()
        var changed = Set<String>()
        for (id, prev) in previous {
            guard let next = current[id] else {
                changed.insert(id)
                continue
            }
            if next != prev {
                changed.insert(id)
            }
        }
        for id in current.keys where previous[id] == nil {
            changed.insert(id)
        }
        revision += 1
        return changed
    }

    @discardableResult
    public func addChannel(
        name: String,
        homeURL: String,
        systemImage: String = WebChannelDescriptor.defaultSystemImage,
        allowedHosts: [String] = [],
        authHosts: [String] = [],
        historyPatterns: [String] = [],
        summary: String? = nil
    ) throws -> DiscoveredWebChannel {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw WebChannelCatalogError.invalidChannelName
        }
        guard let validatedHome = WebChannelNavigationPolicy.validatedHTTPSURL(homeURL) else {
            throw WebChannelCatalogError.invalidHomeURL
        }

        let slug = Self.channelSlug(from: trimmedName)
        let slugNoHyphens = slug.replacingOccurrences(of: "-", with: "")
        let channelID = "com.scenaplayer.plugin.\(slugNoHyphens)"
        guard !hasReservedOrChannelIDCaseInsensitive(channelID) else {
            throw WebChannelCatalogError.duplicateChannelID(channelID)
        }

        var mergedAllowed: [String] = []
        if let host = validatedHome.host?.lowercased(), !host.isEmpty {
            let stripped = (host.hasPrefix("www.") && host.count > 4) ? String(host.dropFirst(4)) : host
            mergedAllowed.append(stripped)
        }
        for rawHost in allowedHosts {
            let trimmedHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty else { continue }
            if !mergedAllowed.contains(where: { $0.lowercased() == trimmedHost.lowercased() }) {
                mergedAllowed.append(trimmedHost)
            }
        }

        let cleanedAuth = authHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let cleanedHistory = historyPatterns.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let resolvedIcon = nonEmpty(systemImage) ?? WebChannelDescriptor.defaultSystemImage
        let resolvedSummary = nonEmpty(summary) ?? "External streaming channel for \(trimmedName)"

        let descriptor = try WebChannelDescriptor(
            id: channelID,
            name: trimmedName,
            systemImage: resolvedIcon,
            homeURL: validatedHome.absoluteString,
            allowedHosts: mergedAllowed,
            authHosts: cleanedAuth,
            historyPatterns: cleanedHistory
        ).validated()

        if let conflict = conflictingDataStoreID(descriptor.isolatedDataStoreID, excluding: channelID) {
            throw WebChannelCatalogError.duplicateDataStoreID(descriptor.isolatedDataStoreID, conflict)
        }

        let encoded = EncodedChannelManifest(
            id: channelID,
            name: trimmedName,
            version: "1.0.0",
            summary: resolvedSummary,
            capabilities: ["webChannel"],
            permissions: ["network.outbound"],
            author: "User",
            webChannel: descriptor
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(encoded)

        ensureDirectories()
        let targetDir = availableChannelDirectory(baseSlug: slug)
        let targetManifestURL = targetDir.appendingPathComponent("plugin.json")
        let fm = FileManager.default
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: false)
        do {
            try Self.writeAtomicPrivateFile(data: manifestData, to: targetManifestURL)
            let channel = try Self.decodeChannel(
                data: manifestData,
                manifestURL: targetManifestURL,
                directoryURL: targetDir,
                isLegacyFallback: false
            )
            try mutateStateAndSave { state in
                state.disabledChannelIDs.removeAll { $0 == channel.id }
            }
            _ = discoverAllChannels()
            return channelsByID[channel.id] ?? channel
        } catch {
            try? fm.removeItem(at: targetDir)
            throw error
        }
    }

    @discardableResult
    public func importChannel(from sourceURL: URL) throws -> DiscoveredWebChannel {
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedSource.path, isDirectory: &isDir) else {
            throw WebChannelCatalogError.invalidManifestImport("Selected path does not exist.")
        }

        let isDirectoryImport = isDir.boolValue
        let canonicalManifestName: String
        let sourceManifestURL: URL
        if isDirectoryImport {
            let channelJSON = resolvedSource.appendingPathComponent("channel.json")
            let pluginJSON = resolvedSource.appendingPathComponent("plugin.json")
            if fm.fileExists(atPath: channelJSON.path) {
                canonicalManifestName = "channel.json"
                sourceManifestURL = channelJSON
            } else if fm.fileExists(atPath: pluginJSON.path) {
                canonicalManifestName = "plugin.json"
                sourceManifestURL = pluginJSON
            } else {
                throw WebChannelCatalogError.invalidManifestImport("Selected folder does not contain channel.json or plugin.json.")
            }
            for base in [channelsDir, legacyPluginsDir] {
                let resolvedBase = base.resolvingSymlinksInPath().standardizedFileURL
                let prefix = resolvedSource.path.hasSuffix("/") ? resolvedSource.path : resolvedSource.path + "/"
                if resolvedBase.path == resolvedSource.path || resolvedBase.path.hasPrefix(prefix) {
                    throw WebChannelCatalogError.invalidManifestImport("Cannot import Scena's managed Channels or Plugins directory.")
                }
            }
            let ytDlpDir = legacyPluginsDir.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("yt-dlp", isDirectory: true)
            if resolvedSource.path == ytDlpDir.path || resolvedSource.path.hasPrefix(ytDlpDir.path + "/") {
                throw WebChannelCatalogError.invalidManifestImport("Cannot import from the managed yt-dlp directory.")
            }
        } else {
            guard resolvedSource.pathExtension.lowercased() == "json" else {
                throw WebChannelCatalogError.invalidManifestImport("Select a channel/plugin JSON file or channel folder.")
            }
            canonicalManifestName = resolvedSource.lastPathComponent
            sourceManifestURL = resolvedSource
        }

        let data = try Data(contentsOf: sourceManifestURL)
        guard Self.isStrictWebChannelJSON(data: data) else {
            throw WebChannelCatalogError.invalidManifestImport("Manifest does not define a valid 'webChannel' object or declares an executable.")
        }
        let candidate = try Self.decodeChannel(
            data: data,
            manifestURL: sourceManifestURL,
            directoryURL: isDirectoryImport ? resolvedSource : nil,
            isLegacyFallback: false
        )
        guard !hasReservedOrChannelIDCaseInsensitive(candidate.id),
              !hasReservedOrChannelIDCaseInsensitive(candidate.descriptor.id) else {
            throw WebChannelCatalogError.duplicateChannelID(candidate.id)
        }
        if let conflict = conflictingDataStoreID(candidate.descriptor.isolatedDataStoreID, excluding: candidate.id) {
            throw WebChannelCatalogError.duplicateDataStoreID(candidate.descriptor.isolatedDataStoreID, conflict)
        }
        if !isDirectoryImport, (candidate.descriptor.userScriptPath != nil || candidate.descriptor.customCSSPath != nil) {
            throw WebChannelCatalogError.invalidManifestImport("Manifest references local script or CSS assets; import the channel folder instead.")
        }

        let slugSource = nonEmpty(candidate.name) ?? (candidate.id.split(separator: ".").last.map(String.init) ?? candidate.id)
        ensureDirectories()
        let targetDir = availableChannelDirectory(baseSlug: Self.channelSlug(from: slugSource))
        let targetManifestURL = targetDir.appendingPathComponent("plugin.json")

        do {
            if isDirectoryImport {
                try fm.copyItem(at: resolvedSource, to: targetDir)
                let copiedChannelJSON = targetDir.appendingPathComponent("channel.json")
                if canonicalManifestName == "channel.json", fm.fileExists(atPath: copiedChannelJSON.path) {
                    try fm.removeItem(at: copiedChannelJSON)
                }
                try Self.writeAtomicPrivateFile(data: data, to: targetManifestURL)
            } else {
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: false)
                try Self.writeAtomicPrivateFile(data: data, to: targetManifestURL)
            }
            let copied = try Data(contentsOf: targetManifestURL)
            let decoded = try Self.decodeChannel(
                data: copied,
                manifestURL: targetManifestURL,
                directoryURL: targetDir,
                isLegacyFallback: false
            )
            try mutateStateAndSave { state in
                state.disabledChannelIDs.removeAll { $0 == decoded.id }
            }
            _ = discoverAllChannels()
            return channelsByID[decoded.id] ?? decoded
        } catch {
            if Self.itemOrSymlinkExists(at: targetDir) {
                try? fm.removeItem(at: targetDir)
            }
            if let catErr = error as? WebChannelCatalogError {
                throw catErr
            }
            throw WebChannelCatalogError.invalidManifestImport(error.localizedDescription)
        }
    }

    public func isRemovableChannel(_ id: String) -> Bool {
        guard let ch = channel(id: id), !ch.isBuiltIn, let dir = ch.directoryURL, let manifest = ch.manifestURL else {
            return false
        }
        return validatedRemovableDirectory(channelID: ch.id, directoryURL: dir, manifestURL: manifest) != nil
    }

    public func removeChannel(id: String) throws {
        guard let ch = channel(id: id) else {
            throw WebChannelCatalogError.channelNotFound(id)
        }
        guard !ch.isBuiltIn, let dir = ch.directoryURL, let manifest = ch.manifestURL else {
            throw WebChannelCatalogError.notRemovableChannel(id)
        }
        guard let safeDir = validatedRemovableDirectory(channelID: ch.id, directoryURL: dir, manifestURL: manifest) else {
            throw WebChannelCatalogError.unsafeChannelPath(id)
        }
        if Self.itemOrSymlinkExists(at: safeDir) {
            try FileManager.default.removeItem(at: safeDir)
        }
        _ = discoverAllChannels()
        try? mutateStateAndSave { state in
            state.disabledChannelIDs.removeAll { $0 == ch.id }
            state.pinnedChannelIDs.removeAll { $0 == ch.id }
            state.channelOrder.removeAll { $0 == ch.id }
        }
    }

    // MARK: - Helpers

    nonisolated public static func isWebChannelManifestURL(_ sourceURL: URL) -> Bool {
        let fm = FileManager.default
        let resolved = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else { return false }
        let manifestURL: URL
        if isDir.boolValue {
            let channelJSON = resolved.appendingPathComponent("channel.json")
            let pluginJSON = resolved.appendingPathComponent("plugin.json")
            if fm.fileExists(atPath: channelJSON.path) {
                manifestURL = channelJSON
            } else if fm.fileExists(atPath: pluginJSON.path) {
                manifestURL = pluginJSON
            } else {
                return false
            }
        } else {
            guard resolved.pathExtension.lowercased() == "json" else { return false }
            manifestURL = resolved
        }
        guard let data = try? Data(contentsOf: manifestURL) else { return false }
        return isStrictWebChannelJSON(data: data)
    }

    nonisolated static func isStrictWebChannelJSON(data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let webChannel = obj["webChannel"] as? [String: Any],
              !webChannel.isEmpty else {
            return false
        }
        if let execPath = obj["executablePath"] as? String, !execPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if let exec = obj["executable"] as? String, !exec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    private func validatedRemovableDirectory(channelID: String, directoryURL: URL, manifestURL: URL) -> URL? {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: manifestURL), Self.isStrictWebChannelJSON(data: data) else {
            return nil
        }
        if let attrs = try? fm.attributesOfItem(atPath: directoryURL.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }
        let resolvedDir = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let dirName = resolvedDir.lastPathComponent
        guard !dirName.isEmpty, dirName != ".", dirName != "..", dirName.lowercased() != "yt-dlp" else {
            return nil
        }
        for allowedRoot in [channelsDir, legacyPluginsDir] {
            let rootResolved = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
            let prefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
            if resolvedDir.path.hasPrefix(prefix), resolvedDir.deletingLastPathComponent().path == rootResolved.path {
                return resolvedDir
            }
        }
        return nil
    }

    @discardableResult
    private func discoverAllChannels() -> [String: DiscoveredWebChannel] {
        var nextErrors: [String: String] = [:]
        var nextList: [DiscoveredWebChannel] = []
        var nextMap: [String: DiscoveredWebChannel] = [:]
        var seenIDsLower: Set<String> = []
        var seenStores: [UUID: String] = [:]

        // 1. Built-in canonical channels (IDs preserved verbatim).
        let builtIns = [
            DiscoveredWebChannel(
                id: WebChannelCatalog.netflixID,
                name: "Netflix",
                version: "1.0.0",
                summary: "Watch Netflix in an isolated native WKWebView with persistent login and macOS Safari FairPlay DRM playback.",
                author: "Scena",
                isBuiltIn: true,
                isLegacyPluginsFallback: false,
                descriptor: WebChannelCatalog.netflix,
                manifestURL: nil,
                directoryURL: nil
            ),
            DiscoveredWebChannel(
                id: WebChannelCatalog.primeVideoID,
                name: "Prime Video",
                version: "1.0.0",
                summary: "Watch Amazon Prime Video with region presets (Global, US, Japan, UK, Germany), isolated login, and Safari FairPlay DRM playback.",
                author: "Scena",
                isBuiltIn: true,
                isLegacyPluginsFallback: false,
                descriptor: WebChannelCatalog.primeVideo,
                manifestURL: nil,
                directoryURL: nil
            )
        ]
        for ch in builtIns {
            nextList.append(ch)
            nextMap[ch.id] = ch
            seenIDsLower.insert(ch.id.lowercased())
            seenIDsLower.insert(ch.descriptor.id.lowercased())
            seenStores[ch.descriptor.isolatedDataStoreID] = ch.id
        }

        // 2. Primary user directory: Channels/*/{channel,plugin}.json (wins over legacy Plugins/ on ID clash).
        scanDirectory(
            channelsDir,
            manifestNames: ["channel.json", "plugin.json"],
            isLegacyFallback: false,
            intoList: &nextList,
            map: &nextMap,
            seenIDsLower: &seenIDsLower,
            seenStores: &seenStores,
            errors: &nextErrors
        )

        // 3. Read-only legacy fallback: Plugins/*/plugin.json containing "webChannel".
        scanDirectory(
            legacyPluginsDir,
            manifestNames: ["plugin.json"],
            isLegacyFallback: true,
            intoList: &nextList,
            map: &nextMap,
            seenIDsLower: &seenIDsLower,
            seenStores: &seenStores,
            errors: &nextErrors
        )

        if let corruptMsg = channelErrors["com.scenaplayer.channels.state"] {
            nextErrors["com.scenaplayer.channels.state"] = corruptMsg
        }
        channels = nextList
        channelsByID = nextMap
        channelErrors = nextErrors
        return nextMap
    }

    private func scanDirectory(
        _ root: URL,
        manifestNames: [String],
        isLegacyFallback: Bool,
        intoList list: inout [DiscoveredWebChannel],
        map: inout [String: DiscoveredWebChannel],
        seenIDsLower: inout Set<String>,
        seenStores: inout [UUID: String],
        errors: inout [String: String]
    ) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for dir in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = manifestNames
                .map { dir.appendingPathComponent($0) }
                .first { fm.fileExists(atPath: $0.path) }
            guard let manifestURL, let data = try? Data(contentsOf: manifestURL) else { continue }
            guard Self.isStrictWebChannelJSON(data: data) else {
                // Non-channel plugins (e.g. yt-dlp / stdio plugins) live in Plugins/ and are silently skipped here.
                if !isLegacyFallback {
                    errors["channel.\(dir.lastPathComponent)"] = "Invalid channel manifest: missing 'webChannel' object or contains executable."
                }
                continue
            }
            let errorKey = "channel.\(dir.lastPathComponent)"
            do {
                let channel = try Self.decodeChannel(
                    data: data,
                    manifestURL: manifestURL,
                    directoryURL: dir,
                    isLegacyFallback: isLegacyFallback
                )
                let lowerID = channel.id.lowercased()
                let lowerDescID = channel.descriptor.id.lowercased()
                if isReservedPluginID(channel.id) || isReservedPluginID(channel.descriptor.id) {
                    errors[errorKey] = "Channel ID '\(channel.id)' conflicts with a registered plugin ID."
                    continue
                }
                if seenIDsLower.contains(lowerID) || (lowerDescID != lowerID && seenIDsLower.contains(lowerDescID)) {
                    // On ID clash between Channels/ and legacy Plugins/, Channels/ wins silently without spamming an error.
                    if isLegacyFallback, let winner = map.first(where: { $0.key.lowercased() == lowerID })?.value,
                       !winner.isBuiltIn && !winner.isLegacyPluginsFallback {
                        continue
                    }
                    errors[errorKey] = "Duplicate channel or webChannel ID '\(channel.id)' / '\(channel.descriptor.id)' conflicts with an existing channel."
                    continue
                }
                if let storeConflict = seenStores[channel.descriptor.isolatedDataStoreID] {
                    errors[errorKey] = "isolatedDataStoreID '\(channel.descriptor.isolatedDataStoreID.uuidString)' conflicts with '\(storeConflict)'."
                    continue
                }
                seenIDsLower.insert(lowerID)
                seenIDsLower.insert(lowerDescID)
                seenStores[channel.descriptor.isolatedDataStoreID] = channel.id
                list.append(channel)
                map[channel.id] = channel
            } catch {
                errors[errorKey] = "Invalid channel manifest: \(error.localizedDescription)"
            }
        }
    }

    private func loadState() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stateFileURL.path) else {
            didLoadStateFromDisk = false
            disabledChannelIDs = []
            pinnedChannelIDs = []
            channelOrder = []
            migratedFromPluginsState = false
            didFailCorruptStateWithoutBackup = false
            stateFileCorruptRecovered = false
            return
        }
        if let data = try? Data(contentsOf: stateFileURL),
           let parsed = try? JSONDecoder().decode(ChannelsStateFile.self, from: data) {
            didLoadStateFromDisk = true
            disabledChannelIDs = Set(parsed.disabledChannelIDs)
            pinnedChannelIDs = parsed.pinnedChannelIDs
            channelOrder = parsed.channelOrder
            migratedFromPluginsState = parsed.migratedFromPluginsState
            didFailCorruptStateWithoutBackup = false
            stateFileCorruptRecovered = false
            channelErrors.removeValue(forKey: "com.scenaplayer.channels.state")
        } else {
            didLoadStateFromDisk = true
            let backupURL = Self.preserveCorruptBackupMs(at: stateFileURL)
            lastCorruptBackupURL = backupURL
            didFailCorruptStateWithoutBackup = (backupURL == nil)
            stateFileCorruptRecovered = (backupURL != nil)
            disabledChannelIDs = []
            pinnedChannelIDs = []
            channelOrder = []
            // Do not silently re-migrate or overwrite recovered corrupt file on load.
            migratedFromPluginsState = true
            if let backupURL {
                channelErrors["com.scenaplayer.channels.state"] = "Recovered from corrupt channels-state.json (backup saved to \(backupURL.lastPathComponent))."
            } else {
                channelErrors["com.scenaplayer.channels.state"] = "Failed to parse channels-state.json and backup failed; refusing to overwrite."
            }
        }
    }

    private func migrateFromLegacyPluginsStateIfNeeded() {
        guard !migratedFromPluginsState, !didFailCorruptStateWithoutBackup, !stateFileCorruptRecovered else {
            return
        }
        let fm = FileManager.default
        let hasLegacyFile = fm.fileExists(atPath: legacyPluginsStateFileURL.path)
        guard didLoadStateFromDisk || hasLegacyFile else {
            migratedFromPluginsState = true
            return
        }
        do {
            try withStateLock {
                var state = ChannelsStateFile(
                    disabledChannelIDs: [],
                    pinnedChannelIDs: [],
                    channelOrder: [],
                    migratedFromPluginsState: false
                )
                let stateExists = fm.fileExists(atPath: stateFileURL.path)
                if stateExists {
                    if let data = try? Data(contentsOf: stateFileURL),
                       let parsed = try? JSONDecoder().decode(ChannelsStateFile.self, from: data) {
                        state = parsed
                        if state.migratedFromPluginsState {
                            disabledChannelIDs = Set(state.disabledChannelIDs)
                            pinnedChannelIDs = state.pinnedChannelIDs
                            channelOrder = state.channelOrder
                            migratedFromPluginsState = true
                            didLoadStateFromDisk = true
                            stateFileCorruptRecovered = false
                            channelErrors.removeValue(forKey: "com.scenaplayer.channels.state")
                            return
                        }
                    } else {
                        let backupURL = Self.preserveCorruptBackupMs(at: stateFileURL)
                        lastCorruptBackupURL = backupURL
                        didFailCorruptStateWithoutBackup = (backupURL == nil)
                        stateFileCorruptRecovered = (backupURL != nil)
                        migratedFromPluginsState = true
                        if let backupURL {
                            channelErrors["com.scenaplayer.channels.state"] = "Recovered from corrupt channels-state.json (backup saved to \(backupURL.lastPathComponent))."
                        } else {
                            channelErrors["com.scenaplayer.channels.state"] = "Failed to parse channels-state.json and backup failed; refusing to overwrite."
                        }
                        return
                    }
                } else if !fm.fileExists(atPath: legacyPluginsStateFileURL.path) {
                    migratedFromPluginsState = true
                    return
                }

                if let legacyData = try? Data(contentsOf: legacyPluginsStateFileURL),
                   let legacy = try? JSONDecoder().decode(LegacyPluginsStateSnapshot.self, from: legacyData) {
                    let knownIDs = Set(channels.map(\.id))
                    var disabled = Set(state.disabledChannelIDs)
                    disabled.formUnion(
                        (legacy.disabledIds ?? [])
                            .map(Self.migrateLegacyID)
                            .filter { knownIDs.contains($0) }
                    )
                    state.disabledChannelIDs = disabled.sorted()
                    for id in (legacy.pinnedChannelIds ?? []).map(Self.migrateLegacyID) where knownIDs.contains(id) && !state.pinnedChannelIDs.contains(id) {
                        state.pinnedChannelIDs.append(id)
                    }
                    for id in (legacy.channelOrder ?? []).map(Self.migrateLegacyID) where knownIDs.contains(id) && !state.channelOrder.contains(id) {
                        state.channelOrder.append(id)
                    }
                }
                state.migratedFromPluginsState = true
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let encoded = try encoder.encode(state)
                try Self.writeAtomicPrivateFile(data: encoded, to: stateFileURL)
                disabledChannelIDs = Set(state.disabledChannelIDs)
                pinnedChannelIDs = state.pinnedChannelIDs
                channelOrder = state.channelOrder
                migratedFromPluginsState = true
                didLoadStateFromDisk = true
                stateFileCorruptRecovered = false
                channelErrors.removeValue(forKey: "com.scenaplayer.channels.state")
            }
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
        }
    }

    private func mutateStateAndSave(_ mutate: (inout ChannelsStateFile) -> Void) throws {
        guard !didFailCorruptStateWithoutBackup else {
            throw NSError(
                domain: "com.scenaplayer.channels",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Corrupt channels-state.json backup failed; refusing to overwrite."]
            )
        }
        try withStateLock {
            var state = ChannelsStateFile(
                disabledChannelIDs: [],
                pinnedChannelIDs: [],
                channelOrder: [],
                migratedFromPluginsState: migratedFromPluginsState
            )
            let fm = FileManager.default
            if fm.fileExists(atPath: stateFileURL.path) {
                let data = try Data(contentsOf: stateFileURL)
                if let parsed = try? JSONDecoder().decode(ChannelsStateFile.self, from: data) {
                    state = parsed
                } else {
                    let backupURL = Self.preserveCorruptBackupMs(at: stateFileURL)
                    lastCorruptBackupURL = backupURL
                    guard backupURL != nil else {
                        didFailCorruptStateWithoutBackup = true
                        throw NSError(
                            domain: "com.scenaplayer.channels",
                            code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "Corrupt channels-state.json backup failed; refusing to overwrite."]
                        )
                    }
                    state.migratedFromPluginsState = true
                }
            } else {
                state.disabledChannelIDs = disabledChannelIDs.sorted()
                state.pinnedChannelIDs = pinnedChannelIDs
                state.channelOrder = channelOrder
                state.migratedFromPluginsState = migratedFromPluginsState
            }
            mutate(&state)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = try encoder.encode(state)
            try Self.writeAtomicPrivateFile(data: encoded, to: stateFileURL)
            disabledChannelIDs = Set(state.disabledChannelIDs)
            pinnedChannelIDs = state.pinnedChannelIDs
            channelOrder = state.channelOrder
            migratedFromPluginsState = state.migratedFromPluginsState
            didLoadStateFromDisk = true
            stateFileCorruptRecovered = false
            channelErrors.removeValue(forKey: "com.scenaplayer.channels.state")
            revision += 1
        }
    }

    private func withStateLock<T>(_ body: () throws -> T) throws -> T {
        let fm = FileManager.default
        try fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        let fd = open(stateLockFileURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return try body()
    }

    private func saveState() {
        do {
            try withStateLock {
                guard !didFailCorruptStateWithoutBackup else { return }
                let payload = ChannelsStateFile(
                    disabledChannelIDs: disabledChannelIDs.sorted(),
                    pinnedChannelIDs: pinnedChannelIDs,
                    channelOrder: channelOrder,
                    migratedFromPluginsState: migratedFromPluginsState
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(payload)
                try Self.writeAtomicPrivateFile(data: data, to: stateFileURL)
                didLoadStateFromDisk = true
                stateFileCorruptRecovered = false
                channelErrors.removeValue(forKey: "com.scenaplayer.channels.state")
            }
        } catch {
            channelErrors["com.scenaplayer.channels.state"] = "Failed to save channels-state.json: \(error.localizedDescription)"
        }
    }

    nonisolated private static func decodeChannel(
        data: Data,
        manifestURL: URL,
        directoryURL: URL?,
        isLegacyFallback: Bool
    ) throws -> DiscoveredWebChannel {
        let raw = try JSONDecoder().decode(RawChannelManifest.self, from: data)
        guard let rawChannel = raw.webChannel else {
            throw WebChannelCatalogError.invalidManifestImport("Missing 'webChannel' object.")
        }
        let resolved = rawChannel.resolved(fallbackID: raw.id, fallbackName: raw.name)
        let validated = try resolved.validated()
        if let directoryURL {
            if let scriptPath = validated.userScriptPath {
                _ = try WebChannelNavigationPolicy.validatedAssetURL(
                    relativePath: scriptPath,
                    pluginDirectoryURL: directoryURL
                )
            }
            if let cssPath = validated.customCSSPath {
                _ = try WebChannelNavigationPolicy.validatedAssetURL(
                    relativePath: cssPath,
                    pluginDirectoryURL: directoryURL
                )
            }
        }
        if validated.isolatedDataStoreID == WebChannelDescriptor.sharedDefaultDataStoreID
            || validated.isolatedDataStoreID == WebChannelDescriptor.sharedSecretDataStoreID {
            throw WebChannelCatalogError.invalidManifestImport("isolatedDataStoreID uses a reserved shared profile UUID.")
        }
        return DiscoveredWebChannel(
            id: raw.id,
            name: raw.name,
            version: raw.version ?? "1.0.0",
            summary: raw.summary ?? "External streaming web channel",
            author: raw.author ?? "Third-party",
            isBuiltIn: false,
            isLegacyPluginsFallback: isLegacyFallback,
            descriptor: validated,
            manifestURL: manifestURL,
            directoryURL: directoryURL
        )
    }

    private func isReservedPluginID(_ id: String) -> Bool {
        let lower = id.lowercased()
        return reservedPluginIDs.contains { $0.lowercased() == lower }
    }

    private func hasReservedOrChannelIDCaseInsensitive(_ id: String) -> Bool {
        if isReservedPluginID(id) {
            return true
        }
        let lower = id.lowercased()
        return channels.contains { $0.id.lowercased() == lower || $0.descriptor.id.lowercased() == lower }
    }

    private func conflictingDataStoreID(_ storeID: UUID, excluding excludedID: String?) -> String? {
        if storeID == WebChannelDescriptor.sharedDefaultDataStoreID
            || storeID == WebChannelDescriptor.sharedSecretDataStoreID {
            return "reserved shared profile"
        }
        for ch in channels {
            if let excludedID, ch.id.lowercased() == excludedID.lowercased() {
                continue
            }
            if ch.descriptor.isolatedDataStoreID == storeID {
                return ch.id
            }
        }
        return nil
    }

    private func availableChannelDirectory(baseSlug: String) -> URL {
        let sanitized = baseSlug.isEmpty ? "channel" : baseSlug
        var suffix = 1
        while true {
            let name = suffix == 1 ? sanitized : "\(sanitized)-\(suffix)"
            let candidate = channelsDir.appendingPathComponent(name, isDirectory: true)
            if name.lowercased() != "yt-dlp" && !Self.itemOrSymlinkExists(at: candidate) {
                return candidate
            }
            suffix += 1
        }
    }

    private func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    nonisolated private static func migrateLegacyID(_ id: String) -> String {
        if id.hasPrefix("com.scena.plugin.") {
            return "com.scenaplayer.plugin." + id.dropFirst("com.scena.plugin.".count)
        }
        return id
    }

    nonisolated private static func itemOrSymlinkExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    nonisolated private static func preserveCorruptBackupMs(at fileURL: URL, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let corruptData = try? Data(contentsOf: fileURL) else { return nil }
        let parent = fileURL.deletingLastPathComponent()
        let baseName = fileURL.lastPathComponent
        let backupPrefix = "\(baseName).corrupt."
        if let siblings = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for sibling in siblings.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = sibling.lastPathComponent
                guard name.hasPrefix(backupPrefix), name.hasSuffix(".bak"),
                      let existingData = try? Data(contentsOf: sibling),
                      existingData == corruptData else { continue }
                return sibling
            }
        }
        let ms = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        var candidate = parent.appendingPathComponent("\(backupPrefix)\(ms).bak")
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(backupPrefix)\(ms)-\(counter).bak")
            counter += 1
        }
        do {
            try fm.copyItem(at: fileURL, to: candidate)
            return candidate
        } catch {
            return nil
        }
    }

    nonisolated private static func writeAtomicPrivateFile(data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmpURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var fdOpen = true
        defer {
            if fdOpen {
                close(fd)
            }
        }
        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var remaining = rawBuf.count
                var offset = 0
                while remaining > 0 {
                    let written = write(fd, base.advanced(by: offset), remaining)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    offset += written
                    remaining -= written
                }
            }
            _ = fchmod(fd, 0o600)
            _ = fsync(fd)
            close(fd)
            fdOpen = false
            if rename(tmpURL.path, fileURL.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    nonisolated public static func channelSlug(from raw: String) -> String {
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
}
