import Darwin
import Foundation
import RatingsCore

enum WebChannelCatalogValidation {
    static func isWebChannelManifestURL(_ sourceURL: URL) -> Bool {
        let fm = FileManager.default
        let resolved = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else { return false }
        let manifestURL: URL
        if isDir.boolValue {
            let channelJSON = resolved.appendingPathComponent("channel.json")
            let pluginJSON = resolved.appendingPathComponent("plugin.json")
            if fm.fileExists(atPath: channelJSON.path) { manifestURL = channelJSON }
            else if fm.fileExists(atPath: pluginJSON.path) { manifestURL = pluginJSON }
            else { return false }
        } else {
            guard resolved.pathExtension.lowercased() == "json" else { return false }
            manifestURL = resolved
        }
        guard let data = try? Data(contentsOf: manifestURL) else { return false }
        return isStrictWebChannelJSON(data: data)
    }

    static func isStrictWebChannelJSON(data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let webChannel = obj["webChannel"] as? [String: Any], !webChannel.isEmpty else { return false }
        for key in ["executablePath", "executable"] {
            if let s = obj[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        }
        return true
    }

    static func validateViaCore(
        manifestData: Data,
        existingIDs: [String],
        existingStoreIDs: [String],
        reservedPluginIDs: [String]
    ) throws {
        guard let obj = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else {
            throw WebChannelCatalogError.invalidManifestImport("Manifest is not a JSON object.")
        }
        let bridge = try ScenaCoreBridge.requireShared()
        do {
            _ = try bridge.dispatch(
                op: "channels_state.validate_descriptor",
                payload: [
                    "descriptor": obj,
                    "existingIds": existingIDs,
                    "existingStoreIds": existingStoreIDs,
                    "reservedPluginIds": reservedPluginIDs
                ]
            )
        } catch let err as ScenaCoreError {
            if err.code == "reservedPluginID" || err.code == "duplicateChannelID", let id = obj["id"] as? String {
                throw WebChannelCatalogError.duplicateChannelID(id)
            }
            throw WebChannelCatalogError.invalidManifestImport(err.message)
        }
    }

    static func decodeChannel(
        data: Data, manifestURL: URL, directoryURL: URL?, isLegacyFallback: Bool
    ) throws -> DiscoveredWebChannel {
        let raw = try JSONDecoder().decode(RawChannelManifest.self, from: data)
        guard let rawChannel = raw.webChannel else {
            throw WebChannelCatalogError.invalidManifestImport("Missing 'webChannel' object.")
        }
        let validated = try rawChannel.resolved(fallbackID: raw.id, fallbackName: raw.name).validated()
        if let directoryURL {
            if let p = validated.userScriptPath {
                _ = try WebChannelNavigationPolicy.validatedAssetURL(relativePath: p, pluginDirectoryURL: directoryURL)
            }
            if let p = validated.customCSSPath {
                _ = try WebChannelNavigationPolicy.validatedAssetURL(relativePath: p, pluginDirectoryURL: directoryURL)
            }
        }
        if validated.isolatedDataStoreID == WebChannelDescriptor.sharedDefaultDataStoreID
            || validated.isolatedDataStoreID == WebChannelDescriptor.sharedSecretDataStoreID {
            throw WebChannelCatalogError.invalidManifestImport("isolatedDataStoreID uses a reserved shared profile UUID.")
        }
        return DiscoveredWebChannel(
            id: raw.id, name: raw.name, version: raw.version ?? "1.0.0",
            summary: raw.summary ?? "External streaming web channel", author: raw.author ?? "Third-party",
            isBuiltIn: false, isLegacyPluginsFallback: isLegacyFallback,
            descriptor: validated, manifestURL: manifestURL, directoryURL: directoryURL
        )
    }

    static func resolveImportSource(
        _ sourceURL: URL, channelsDir: URL, legacyPluginsDir: URL
    ) throws -> (isDir: Bool, canonicalName: String, manifestURL: URL, resolvedSource: URL) {
        let fm = FileManager.default
        let resolvedSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        var isDirObj: ObjCBool = false
        guard fm.fileExists(atPath: resolvedSource.path, isDirectory: &isDirObj) else {
            throw WebChannelCatalogError.invalidManifestImport("Selected path does not exist.")
        }
        if isDirObj.boolValue {
            let channelJSON = resolvedSource.appendingPathComponent("channel.json")
            let pluginJSON = resolvedSource.appendingPathComponent("plugin.json")
            let (name, mURL): (String, URL)
            if fm.fileExists(atPath: channelJSON.path) { (name, mURL) = ("channel.json", channelJSON) }
            else if fm.fileExists(atPath: pluginJSON.path) { (name, mURL) = ("plugin.json", pluginJSON) }
            else {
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
            return (true, name, mURL, resolvedSource)
        }
        guard resolvedSource.pathExtension.lowercased() == "json" else {
            throw WebChannelCatalogError.invalidManifestImport("Select a channel/plugin JSON file or channel folder.")
        }
        return (false, resolvedSource.lastPathComponent, resolvedSource, resolvedSource)
    }

    static func installManifest(
        data: Data, targetDir: URL, copyFromDirectory: URL?, canonicalSourceName: String?, createdDirectory: inout Bool
    ) throws -> DiscoveredWebChannel {
        let fm = FileManager.default
        let targetManifestURL = targetDir.appendingPathComponent("plugin.json")
        if let srcDir = copyFromDirectory {
            try fm.copyItem(at: srcDir, to: targetDir)
            createdDirectory = true
            let copiedChannelJSON = targetDir.appendingPathComponent("channel.json")
            if canonicalSourceName == "channel.json", fm.fileExists(atPath: copiedChannelJSON.path) {
                try fm.removeItem(at: copiedChannelJSON)
            }
        } else {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: false)
            createdDirectory = true
        }
        try writeAtomicPrivateFile(data: data, to: targetManifestURL)
        return try decodeChannel(
            data: try Data(contentsOf: targetManifestURL), manifestURL: targetManifestURL,
            directoryURL: targetDir, isLegacyFallback: false
        )
    }

    static func availableChannelDirectory(baseSlug: String, in channelsDir: URL) -> URL {
        let sanitized = baseSlug.isEmpty ? "channel" : baseSlug
        var suffix = 1
        while true {
            let name = suffix == 1 ? sanitized : "\(sanitized)-\(suffix)"
            let candidate = channelsDir.appendingPathComponent(name, isDirectory: true)
            if name.lowercased() != "yt-dlp", !itemOrSymlinkExists(at: candidate) { return candidate }
            suffix += 1
        }
    }

    static func validatedRemovableDirectory(
        directoryURL: URL, manifestURL: URL, channelsDir: URL, legacyPluginsDir: URL
    ) -> URL? {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: manifestURL), isStrictWebChannelJSON(data: data) else { return nil }
        if let attrs = try? fm.attributesOfItem(atPath: directoryURL.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink { return nil }
        let resolvedDir = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let dirName = resolvedDir.lastPathComponent
        guard !dirName.isEmpty, dirName != ".", dirName != "..", dirName.lowercased() != "yt-dlp" else { return nil }
        for allowedRoot in [channelsDir, legacyPluginsDir] {
            let rootResolved = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
            let prefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
            if resolvedDir.path.hasPrefix(prefix), resolvedDir.deletingLastPathComponent().path == rootResolved.path {
                return resolvedDir
            }
        }
        return nil
    }

    static func itemOrSymlinkExists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func migrateLegacyID(_ id: String) -> String {
        id.hasPrefix("com.scena.plugin.") ? "com.scenaplayer.plugin." + id.dropFirst("com.scena.plugin.".count) : id
    }

    static func writeAtomicPrivateFile(data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmpURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var fdOpen = true
        defer { if fdOpen { close(fd) } }
        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var offset = 0
                while offset < rawBuf.count {
                    let w = write(fd, base.advanced(by: offset), rawBuf.count - offset)
                    if w < 0 { if errno == EINTR { continue }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    offset += w
                }
            }
            _ = fchmod(fd, 0o600); _ = fsync(fd); close(fd); fdOpen = false
            if rename(tmpURL.path, fileURL.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    static func channelSlug(from raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var result = ""; var pendingHyphen = false
        for s in folded.unicodeScalars {
            if (97...122).contains(s.value) || (48...57).contains(s.value) {
                if pendingHyphen && !result.isEmpty { result.append("-") }
                result.unicodeScalars.append(s); pendingHyphen = false
            } else if (65...90).contains(s.value), let lo = UnicodeScalar(s.value + 32) {
                if pendingHyphen && !result.isEmpty { result.append("-") }
                result.unicodeScalars.append(lo); pendingHyphen = false
            } else { pendingHyphen = true }
        }
        if result.isEmpty {
            let h = WebChannelDescriptor.deterministicStoreUUID(for: raw).uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
            return "channel-\(h)"
        }
        return result
    }

    static func withFileLock<T>(at lockURL: URL, parentDir: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = flock(fd, LOCK_UN); close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return try body()
    }
}
