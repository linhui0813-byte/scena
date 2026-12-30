import Foundation

enum WebChannelCatalogDiscovery {
    struct ScanResult {
        let channels: [DiscoveredWebChannel]
        let byID: [String: DiscoveredWebChannel]
        let errors: [String: String]
    }

    static func defaultBundledChannelsDirectory() -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Plugins/streaming/channels", isDirectory: true)
    }

    static func discoverAll(
        channelsDir: URL,
        legacyPluginsDir: URL,
        reservedPluginIDs: Set<String>,
        bundledChannelsDir: URL? = WebChannelCatalogDiscovery.defaultBundledChannelsDirectory()
    ) -> ScanResult {
        var nextErrors: [String: String] = [:]
        var nextList: [DiscoveredWebChannel] = []
        var nextMap: [String: DiscoveredWebChannel] = [:]
        var seenIDsLower: Set<String> = []
        var seenStores: [UUID: String] = [:]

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

        // Primary user directory: Channels/*/{channel,plugin}.json (wins over legacy Plugins/ on ID clash).
        scanDirectory(
            channelsDir,
            manifestNames: ["channel.json", "plugin.json"],
            isLegacyFallback: false,
            reservedPluginIDs: reservedPluginIDs,
            intoList: &nextList,
            map: &nextMap,
            seenIDsLower: &seenIDsLower,
            seenStores: &seenStores,
            errors: &nextErrors
        )

        // Read-only legacy fallback: Plugins/*/plugin.json containing "webChannel".
        scanDirectory(
            legacyPluginsDir,
            manifestNames: ["plugin.json"],
            isLegacyFallback: true,
            isBundledFallback: false,
            reservedPluginIDs: reservedPluginIDs,
            intoList: &nextList,
            map: &nextMap,
            seenIDsLower: &seenIDsLower,
            seenStores: &seenStores,
            errors: &nextErrors
        )

        // Read-only app bundle fallback: Resources/Plugins/streaming/channels/*/{channel,plugin}.json.
        if let bundledChannelsDir {
            scanDirectory(
                bundledChannelsDir,
                manifestNames: ["channel.json", "plugin.json"],
                isLegacyFallback: true,
                isBundledFallback: true,
                reservedPluginIDs: reservedPluginIDs,
                intoList: &nextList,
                map: &nextMap,
                seenIDsLower: &seenIDsLower,
                seenStores: &seenStores,
                errors: &nextErrors
            )
        }

        return ScanResult(channels: nextList, byID: nextMap, errors: nextErrors)
    }

    private static func scanDirectory(
        _ root: URL,
        manifestNames: [String],
        isLegacyFallback: Bool,
        isBundledFallback: Bool = false,
        reservedPluginIDs: Set<String>,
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
        let reservedLower = Set(reservedPluginIDs.map { $0.lowercased() })
        for dir in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = manifestNames
                .map { dir.appendingPathComponent($0) }
                .first { fm.fileExists(atPath: $0.path) }
            guard let manifestURL, let data = try? Data(contentsOf: manifestURL) else { continue }
            guard WebChannelCatalogValidation.isStrictWebChannelJSON(data: data) else {
                // Non-channel plugins (e.g. yt-dlp / stdio plugins) live in Plugins/ and are silently skipped here.
                if !isLegacyFallback {
                    errors["channel.\(dir.lastPathComponent)"] = "Invalid channel manifest: missing 'webChannel' object or contains executable."
                }
                continue
            }
            let errorKey = "channel.\(dir.lastPathComponent)"
            do {
                let channel = try WebChannelCatalogValidation.decodeChannel(
                    data: data,
                    manifestURL: manifestURL,
                    directoryURL: dir,
                    isLegacyFallback: isLegacyFallback
                )
                let lowerID = channel.id.lowercased()
                let lowerDescID = channel.descriptor.id.lowercased()
                if reservedLower.contains(lowerID) || reservedLower.contains(lowerDescID) {
                    errors[errorKey] = "Channel ID '\(channel.id)' conflicts with a registered plugin ID."
                    continue
                }
                if seenIDsLower.contains(lowerID) || (lowerDescID != lowerID && seenIDsLower.contains(lowerDescID)) {
                    // User Channels/ (and built-ins / legacy user overrides) always win silently over bundled fallback.
                    if isBundledFallback {
                        continue
                    }
                    // On ID clash between Channels/ and legacy Plugins/, Channels/ wins silently.
                    if isLegacyFallback,
                       let winner = map.first(where: { $0.key.lowercased() == lowerID })?.value,
                       !winner.isBuiltIn && !winner.isLegacyPluginsFallback {
                        continue
                    }
                    errors[errorKey] = "Duplicate channel or webChannel ID '\(channel.id)' / '\(channel.descriptor.id)' conflicts with an existing channel."
                    continue
                }
                if let storeConflict = seenStores[channel.descriptor.isolatedDataStoreID] {
                    if isBundledFallback {
                        continue
                    }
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
}
