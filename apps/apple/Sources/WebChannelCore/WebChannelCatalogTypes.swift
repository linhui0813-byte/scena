import Foundation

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

struct LegacyPluginsStateSnapshot: Decodable {
    var disabledIds: [String]?
    var pinnedChannelIds: [String]?
    var channelOrder: [String]?
}

struct RawChannelManifest: Codable {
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

struct EncodedChannelManifest: Codable {
    let id: String
    let name: String
    let version: String
    let summary: String
    let capabilities: [String]
    let permissions: [String]
    let author: String
    let webChannel: WebChannelDescriptor
}
