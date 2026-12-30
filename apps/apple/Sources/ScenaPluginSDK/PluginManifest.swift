import Foundation
import ScenaDesignSystem
import SwiftUI
import WebChannelCore

public enum PluginKind: String, Codable, Sendable, CaseIterable {
    case inProcess = "in-process"
    case externalStdio = "external-stdio"
    case externalWebChannel = "external-web-channel"

    public var displayName: String {
        switch self {
        case .inProcess: return ScenaLocalized.pluginKindInProcess
        case .externalStdio: return ScenaLocalized.pluginKindExternalStdio
        case .externalWebChannel: return ScenaLocalized.pluginKindExternalWebChannel
        }
    }
}

public enum PluginCapability: String, Codable, Sendable, CaseIterable, Identifiable {
    case mediaSource
    case workspaceStage
    case webChannel
    case settingsPane
    case playerOverlay
    case inspectorPane
    case urlResolver
    case commandPalette

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mediaSource: return ScenaLocalized.pluginCapabilityMediaSource
        case .workspaceStage: return ScenaLocalized.pluginCapabilityWorkspaceStage
        case .webChannel: return ScenaLocalized.pluginCapabilityWebChannel
        case .settingsPane: return ScenaLocalized.pluginCapabilitySettingsPane
        case .playerOverlay: return ScenaLocalized.pluginCapabilityPlayerOverlay
        case .inspectorPane: return ScenaLocalized.pluginCapabilityInspectorPane
        case .urlResolver: return ScenaLocalized.pluginCapabilityURLResolver
        case .commandPalette: return ScenaLocalized.pluginCapabilityCommandPalette
        }
    }

    public var systemImage: String {
        switch self {
        case .mediaSource: return "rectangle.stack.badge.play"
        case .workspaceStage: return "square.grid.3x3.fill"
        case .webChannel: return "play.tv"
        case .settingsPane: return "slider.horizontal.3"
        case .playerOverlay: return "waveform.path.ecg"
        case .inspectorPane: return "sidebar.trailing"
        case .urlResolver: return "link"
        case .commandPalette: return "command"
        }
    }
}

public struct PluginManifest: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let summary: String
    public let kind: PluginKind
    public let capabilities: [PluginCapability]
    public let permissions: [String]
    public let author: String
    public let executablePath: String?
    public let webChannel: WebChannelDescriptor?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case version
        case summary
        case kind
        case capabilities
        case permissions
        case author
        case executablePath
        case webChannel
    }

    public init(
        id: String,
        name: String,
        version: String,
        summary: String,
        kind: PluginKind,
        capabilities: [PluginCapability],
        permissions: [String] = [],
        author: String = "Scena",
        executablePath: String? = nil,
        webChannel: WebChannelDescriptor? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.summary = summary
        self.kind = kind
        self.capabilities = capabilities
        self.permissions = permissions
        self.author = author
        self.executablePath = executablePath
        self.webChannel = webChannel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.version = try container.decode(String.self, forKey: .version)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.kind = try container.decode(PluginKind.self, forKey: .kind)
        self.capabilities = try container.decode([PluginCapability].self, forKey: .capabilities)
        self.permissions = try container.decodeIfPresent([String].self, forKey: .permissions) ?? []
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? "Scena"
        self.executablePath = try container.decodeIfPresent(String.self, forKey: .executablePath)
        self.webChannel = try container.decodeIfPresent(WebChannelDescriptor.self, forKey: .webChannel)
    }
}

@MainActor
public struct SidebarNavItem: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let badgeCount: Int?
    public let isAction: Bool
    public let isDestructiveContextLabel: String?
    public let onSelect: @MainActor () -> Void
    public let onContextAction: (@MainActor () -> Void)?

    public init(
        id: String,
        title: String,
        systemImage: String,
        badgeCount: Int? = nil,
        isAction: Bool = false,
        isDestructiveContextLabel: String? = nil,
        onSelect: @escaping @MainActor () -> Void,
        onContextAction: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.badgeCount = badgeCount
        self.isAction = isAction
        self.isDestructiveContextLabel = isDestructiveContextLabel
        self.onSelect = onSelect
        self.onContextAction = onContextAction
    }
}

@MainActor
public struct SidebarSectionContribution: Identifiable {
    public let id: String
    public let pluginID: String
    public let title: String
    public let items: [SidebarNavItem]

    public init(
        id: String,
        pluginID: String,
        title: String,
        items: [SidebarNavItem]
    ) {
        self.id = id
        self.pluginID = pluginID
        self.title = title
        self.items = items
    }
}

public struct PluginInspectorPane: Identifiable {
    public let id: String
    public let pluginID: String
    public let title: String
    public let systemImage: String
    public let view: AnyView

    public init(
        id: String,
        pluginID: String,
        title: String,
        systemImage: String,
        view: AnyView
    ) {
        self.id = id
        self.pluginID = pluginID
        self.title = title
        self.systemImage = systemImage
        self.view = view
    }
}

public struct PluginSettingsTab: Identifiable {
    public let id: String
    public let pluginID: String
    public let title: String
    public let systemImage: String
    public let view: AnyView

    public init(
        id: String,
        pluginID: String,
        title: String,
        systemImage: String,
        view: AnyView
    ) {
        self.id = id
        self.pluginID = pluginID
        self.title = title
        self.systemImage = systemImage
        self.view = view
    }
}

public struct PluginSummaryRecord: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let version: String
    public let kind: PluginKind
    public let capabilities: [PluginCapability]
    public let enabled: Bool
    public let author: String
    public let summary: String
    public let error: String?
    public let manifestPath: String?

    public init(
        id: String,
        name: String,
        version: String,
        kind: PluginKind,
        capabilities: [PluginCapability],
        enabled: Bool,
        author: String,
        summary: String,
        error: String? = nil,
        manifestPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.kind = kind
        self.capabilities = capabilities
        self.enabled = enabled
        self.author = author
        self.summary = summary
        self.error = error
        self.manifestPath = manifestPath
    }
}
