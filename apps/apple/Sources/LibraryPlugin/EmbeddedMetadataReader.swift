import AVFoundation
import Foundation
import ScenaEngine

public struct EmbeddedMediaMetadata: Sendable, Equatable {
    public let title: String?
    public let description: String?
    public let year: Int?
    public let artist: String?
    public let album: String?
    public let hasEmbeddedArtwork: Bool

    public init(
        title: String? = nil,
        description: String? = nil,
        year: Int? = nil,
        artist: String? = nil,
        album: String? = nil,
        hasEmbeddedArtwork: Bool = false
    ) {
        self.title = title
        self.description = description
        self.year = year
        self.artist = artist
        self.album = album
        self.hasEmbeddedArtwork = hasEmbeddedArtwork
    }
}

/// Reads common embedded MP4/M4V/M4A metadata tags using `AVURLAsset.load(.commonMetadata)`.
public enum EmbeddedMetadataReader {
    public static func read(from url: URL) async -> EmbeddedMediaMetadata {
        let asset = ScenaAVAssetFactory.makeAsset(url: url)
        guard let common = try? await asset.load(.commonMetadata), !common.isEmpty else {
            return EmbeddedMediaMetadata()
        }

        let title = await loadFirstString(from: common, identifier: .commonIdentifierTitle)
        let description = await loadFirstString(from: common, identifier: .commonIdentifierDescription)
        let rawDate = await loadFirstString(from: common, identifier: .commonIdentifierCreationDate)
        let year = extractYear(from: rawDate)
        let artist = await loadFirstString(from: common, identifier: .commonIdentifierArtist)
        let album = await loadFirstString(from: common, identifier: .commonIdentifierAlbumName)
        let hasArtwork = !AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).isEmpty

        return EmbeddedMediaMetadata(
            title: title,
            description: description,
            year: year,
            artist: artist,
            album: album,
            hasEmbeddedArtwork: hasArtwork
        )
    }

    private static func loadFirstString(
        from items: [AVMetadataItem],
        identifier: AVMetadataIdentifier
    ) async -> String? {
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
            if let value = try? await item.load(.stringValue) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func extractYear(from raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, let year = Int(trimmed.prefix(4)), (1888...2200).contains(year) else {
            return nil
        }
        return year
    }
}
