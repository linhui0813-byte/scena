import Foundation

/// Generic metadata read from sibling `.info.json` sidecar files.
public struct SidecarMetadata: Codable, Sendable, Equatable {
    public let title: String?
    public let uploader: String?
    public let tags: [String]
    public let categories: [String]
    public let duration: Double?

    public init(
        title: String? = nil,
        uploader: String? = nil,
        tags: [String] = [],
        categories: [String] = [],
        duration: Double? = nil
    ) {
        self.title = title
        self.uploader = uploader
        self.tags = tags
        self.categories = categories
        self.duration = duration
    }

    public static let empty = SidecarMetadata()
}

/// Video item annotated with sidecar metadata and curation record for filtering.
public struct SidecarAnnotatedVideo: Sendable, Equatable, Identifiable {
    public var id: String { url.path }
    public let url: URL
    public let duration: Double
    public let metadata: SidecarMetadata
    public let record: FavoriteRecord?

    public init(url: URL, duration: Double, metadata: SidecarMetadata, record: FavoriteRecord?) {
        self.url = url
        self.duration = duration
        self.metadata = metadata
        self.record = record
    }
}

/// Auto-filter chips surfaced inside TubeWall Favorites & curation views.
public enum FavoriteFilterChip: Hashable, Sendable, Identifiable {
    case all
    case hasBookmarks
    case superFavorites
    case shortUnder10m
    case long10mPlus
    case channel(String)
    case tag(String)

    public var id: String {
        switch self {
        case .all: return "all"
        case .hasBookmarks: return "bookmarks"
        case .superFavorites: return "super"
        case .shortUnder10m: return "short"
        case .long10mPlus: return "long"
        case .channel(let name): return "channel:\(name)"
        case .tag(let name): return "tag:\(name)"
        }
    }

    public var label: String {
        switch self {
        case .all: return "All"
        case .hasBookmarks: return "Has Bookmarks"
        case .superFavorites: return "Super Favorites"
        case .shortUnder10m: return "<10m"
        case .long10mPlus: return "10m+"
        case .channel(let name): return name
        case .tag(let name): return "#\(name)"
        }
    }
}

public extension FavoritesStore {
    /// Computes sibling `<stem>.info.json` URL if present.
    static func siblingInfoJSONURL(for videoURL: URL) -> URL? {
        let stem = videoURL.deletingPathExtension().lastPathComponent
        guard !stem.isEmpty else { return nil }
        return videoURL.deletingLastPathComponent().appendingPathComponent("\(stem).info.json")
    }

    /// Reads generic metadata fields (`title`, `uploader`, `channel`, `tags`, `categories`, `duration`) from `.info.json`.
    static func readSidecarMetadata(for videoURL: URL) -> SidecarMetadata {
        guard let sidecarURL = siblingInfoJSONURL(for: videoURL),
              let data = try? Data(contentsOf: sidecarURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }
        let title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uploader = ((obj["uploader"] as? String) ?? (obj["channel"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = (obj["tags"] as? [Any])?.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } ?? []
        let categories = (obj["categories"] as? [Any])?.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } ?? []
        let duration: Double?
        if let num = obj["duration"] as? Double, num.isFinite, num >= 0 {
            duration = num
        } else if let num = obj["duration"] as? Int, num >= 0 {
            duration = Double(num)
        } else {
            duration = nil
        }
        return SidecarMetadata(
            title: title?.isEmpty == true ? nil : title,
            uploader: uploader?.isEmpty == true ? nil : uploader,
            tags: tags,
            categories: categories,
            duration: duration
        )
    }

    static func availableFilterChips(for items: [SidecarAnnotatedVideo], maxChannels: Int = 3, maxTags: Int = 4) -> [FavoriteFilterChip] {
        var chips: [FavoriteFilterChip] = [.all, .hasBookmarks, .superFavorites, .shortUnder10m, .long10mPlus]
        var channelCounts: [String: Int] = [:]
        var tagCounts: [String: Int] = [:]
        for item in items {
            if let ch = item.metadata.uploader, !ch.isEmpty {
                channelCounts[ch, default: 0] += 1
            }
            for tag in item.metadata.tags where !tag.isEmpty {
                tagCounts[tag, default: 0] += 1
            }
        }
        let topChannels = channelCounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(maxChannels)
        for (name, _) in topChannels {
            chips.append(.channel(name))
        }
        let topTags = tagCounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(maxTags)
        for (name, _) in topTags {
            chips.append(.tag(name))
        }
        return chips
    }

    static func filterItems(_ items: [SidecarAnnotatedVideo], by chip: FavoriteFilterChip) -> [SidecarAnnotatedVideo] {
        switch chip {
        case .all:
            return items
        case .hasBookmarks:
            return items.filter { !($0.record?.bookmarks.isEmpty ?? true) }
        case .superFavorites:
            return items.filter { $0.record?.isSuperFavorite == true }
        case .shortUnder10m:
            return items.filter {
                let d = $0.metadata.duration ?? $0.duration
                return d > 0 && d < 600
            }
        case .long10mPlus:
            return items.filter {
                let d = $0.metadata.duration ?? $0.duration
                return d >= 600
            }
        case .channel(let name):
            return items.filter { $0.metadata.uploader?.caseInsensitiveCompare(name) == .orderedSame }
        case .tag(let name):
            return items.filter { item in
                item.metadata.tags.contains { $0.caseInsensitiveCompare(name) == .orderedSame } ||
                    item.metadata.categories.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
            }
        }
    }
}
