import Foundation

/// Pure cross-platform rectangle value type (zero UI framework imports).
public struct WallRect: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
}

/// Supported TubeWall multi-stream layout styles.
public enum WallLayoutStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case grid
    case stageRail
    case dualHero
    case spotlight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .grid: return "Grid"
        case .stageRail: return "Stage + Rail"
        case .dualHero: return "Dual Hero"
        case .spotlight: return "Spotlight"
        }
    }

    public var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .stageRail: return "rectangle.split.2x1"
        case .dualHero: return "display.2"
        case .spotlight: return "rectangle.fill"
        }
    }

    public static func parse(_ raw: String) -> WallLayoutStyle? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "grid": return .grid
        case "stagerail", "stage-rail", "stage_rail", "stage": return .stageRail
        case "dualhero", "dual-hero", "dual_hero", "dual": return .dualHero
        case "spotlight", "solo": return .spotlight
        default: return nil
        }
    }
}

/// Deterministic layout output for one tile inside a wall canvas.
public struct WallTileFrame: Codable, Sendable, Equatable {
    public let index: Int
    public let rect: WallRect
    public let zIndex: Double
    public let cornerRadius: Double
    public let isHero: Bool

    public init(index: Int, rect: WallRect, zIndex: Double, cornerRadius: Double, isHero: Bool) {
        self.index = index
        self.rect = rect
        self.zIndex = zIndex
        self.cornerRadius = cornerRadius
        self.isHero = isHero
    }
}

/// Deterministic, pure-Foundation multi-stream layout solver ready for cross-platform ports.
public enum WallGeometry {
    public static let defaultMaxTilesPerPage = 16
    public static let defaultHeroWidthRatio = 0.74
    public static let targetTileAspect = 16.0 / 9.0

    /// Returns the tile index range for a paginated grid (max 4x4 = 16 tiles per page).
    public static func pageRange(
        totalCount: Int,
        page: Int,
        maxPerPage: Int = defaultMaxTilesPerPage
    ) -> Range<Int> {
        guard totalCount > 0, maxPerPage > 0 else { return 0..<0 }
        let pageCount = max(1, (totalCount + maxPerPage - 1) / maxPerPage)
        let clampedPage = max(0, min(pageCount - 1, page))
        let start = clampedPage * maxPerPage
        let end = min(totalCount, start + maxPerPage)
        return start..<end
    }

    public static func totalPages(totalCount: Int, maxPerPage: Int = defaultMaxTilesPerPage) -> Int {
        guard totalCount > 0, maxPerPage > 0 else { return 1 }
        return max(1, (totalCount + maxPerPage - 1) / maxPerPage)
    }

    /// Computes optimal `(columns, rows)` for an aspect-aware grid capped at `4x4`.
    public static func gridDimensions(
        count: Int,
        canvasWidth: Double,
        canvasHeight: Double,
        fixedGrid: Int? = nil
    ) -> (columns: Int, rows: Int) {
        let clampedCount = max(1, min(defaultMaxTilesPerPage, count))
        if let fixedGrid {
            let side = max(1, min(4, fixedGrid))
            return (side, side)
        }
        if clampedCount == 1 { return (1, 1) }
        if clampedCount == 2 && canvasWidth >= canvasHeight {
            return (2, 1)
        }

        let safeW = max(1, canvasWidth)
        let safeH = max(1, canvasHeight)
        var bestCols = 1
        var bestRows = clampedCount
        var bestScore = -Double.infinity

        for cols in 1...4 {
            let rows = Int(ceil(Double(clampedCount) / Double(cols)))
            guard rows <= 4 else { continue }
            let cellW = safeW / Double(cols)
            let cellH = safeH / Double(rows)
            let cellAspect = cellW / max(1, cellH)
            let aspectRatio = max(cellAspect / targetTileAspect, targetTileAspect / cellAspect)
            let fillArea = min(cellW, cellH * targetTileAspect) * min(cellH, cellW / targetTileAspect)
            let wastedCells = Double(cols * rows - clampedCount)
            let score = fillArea / (aspectRatio * (1.0 + wastedCells * 0.08))
            if score > bestScore {
                bestScore = score
                bestCols = cols
                bestRows = rows
            }
        }
        return (bestCols, bestRows)
    }

    /// Computes tile frames for the primary window canvas.
    ///
    /// - Note: For `.dualHero`, this returns the full **Grid** layout for the Wall display, while
    ///   `heroDisplayFrame(canvasWidth:canvasHeight:)` computes the 100% Hero output for the other display.
    public static func computeFrames(
        count: Int,
        style: WallLayoutStyle,
        canvasWidth: Double,
        canvasHeight: Double,
        heroIndex: Int = 0,
        fixedGrid: Int? = nil,
        gutter: Double = 10.0,
        tileRadius: Double = 12.0,
        heroRadius: Double = 14.0,
        heroWidthRatio: Double = defaultHeroWidthRatio
    ) -> [WallTileFrame] {
        guard count > 0, canvasWidth > 0, canvasHeight > 0 else { return [] }
        let safeHero = max(0, min(count - 1, heroIndex))
        let safeGutter = max(0, min(gutter, min(canvasWidth, canvasHeight) * 0.08))

        switch style {
        case .grid, .dualHero:
            return computeGridFrames(
                count: count,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                heroIndex: safeHero,
                fixedGrid: fixedGrid,
                gutter: safeGutter,
                tileRadius: tileRadius
            )
        case .stageRail:
            if count == 2 && canvasWidth >= canvasHeight {
                return computeGridFrames(
                    count: count,
                    canvasWidth: canvasWidth,
                    canvasHeight: canvasHeight,
                    heroIndex: safeHero,
                    fixedGrid: nil,
                    gutter: safeGutter,
                    tileRadius: heroRadius
                )
            }
            return computeStageRailFrames(
                count: count,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                heroIndex: safeHero,
                gutter: safeGutter,
                tileRadius: tileRadius,
                heroRadius: heroRadius,
                heroWidthRatio: heroWidthRatio
            )
        case .spotlight:
            return (0..<count).map { idx in
                let isHero = (idx == safeHero)
                return WallTileFrame(
                    index: idx,
                    rect: WallRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight),
                    zIndex: isHero ? 10 : 0,
                    cornerRadius: 0,
                    isHero: isHero
                )
            }
        }
    }

    /// Full-bleed 100% Hero frame used by Display 2 in Dual-Display Hero mode.
    public static func heroDisplayFrame(canvasWidth: Double, canvasHeight: Double) -> WallTileFrame {
        WallTileFrame(
            index: 0,
            rect: WallRect(x: 0, y: 0, width: max(0, canvasWidth), height: max(0, canvasHeight)),
            zIndex: 10,
            cornerRadius: 0,
            isHero: true
        )
    }

    private static func computeGridFrames(
        count: Int,
        canvasWidth: Double,
        canvasHeight: Double,
        heroIndex: Int,
        fixedGrid: Int?,
        gutter: Double,
        tileRadius: Double
    ) -> [WallTileFrame] {
        let dims = gridDimensions(
            count: count,
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight,
            fixedGrid: fixedGrid
        )
        let cols = dims.columns
        let rows = dims.rows
        let totalGapW = gutter * Double(cols + 1)
        let totalGapH = gutter * Double(rows + 1)
        let cellW = max(1, (canvasWidth - totalGapW) / Double(cols))
        let cellH = max(1, (canvasHeight - totalGapH) / Double(rows))

        return (0..<count).map { idx in
            let col = idx % cols
            let row = idx / cols
            let rawX = gutter + Double(col) * (cellW + gutter)
            let rawY = gutter + Double(row) * (cellH + gutter)
            let isHero = (idx == heroIndex)

            let rect: WallRect
            if count == 2 && cols == 2 && rows == 1 {
                let targetH = min(cellH, cellW / targetTileAspect)
                let targetW = targetH * targetTileAspect
                let centeredX = rawX + (cellW - targetW) * 0.5
                let centeredY = rawY + (cellH - targetH) * 0.5
                rect = WallRect(x: centeredX, y: centeredY, width: targetW, height: targetH)
            } else {
                rect = WallRect(x: rawX, y: rawY, width: cellW, height: cellH)
            }

            return WallTileFrame(
                index: idx,
                rect: rect,
                zIndex: isHero ? 2 : 1,
                cornerRadius: tileRadius,
                isHero: isHero
            )
        }
    }

    private static func computeStageRailFrames(
        count: Int,
        canvasWidth: Double,
        canvasHeight: Double,
        heroIndex: Int,
        gutter: Double,
        tileRadius: Double,
        heroRadius: Double,
        heroWidthRatio: Double
    ) -> [WallTileFrame] {
        let innerW = max(1, canvasWidth - gutter * 2)
        let innerH = max(1, canvasHeight - gutter * 2)

        if count == 1 {
            return [
                WallTileFrame(
                    index: 0,
                    rect: WallRect(x: gutter, y: gutter, width: innerW, height: innerH),
                    zIndex: 5,
                    cornerRadius: heroRadius,
                    isHero: true
                )
            ]
        }

        let clampedRatio = max(0.5, min(0.85, heroWidthRatio))
        let usableW = max(2, canvasWidth - gutter * 3)
        let heroW = usableW * clampedRatio
        let railW = max(1, usableW - heroW)
        let railX = gutter * 2 + heroW

        let railIndices = (0..<count).filter { $0 != heroIndex }
        let railCount = railIndices.count
        let totalRailGap = gutter * Double(max(0, railCount - 1))
        let railTileH = max(1, (innerH - totalRailGap) / Double(max(1, railCount)))

        var railPositions: [Int: Int] = [:]
        for (pos, idx) in railIndices.enumerated() {
            railPositions[idx] = pos
        }

        return (0..<count).map { idx in
            if idx == heroIndex {
                return WallTileFrame(
                    index: idx,
                    rect: WallRect(x: gutter, y: gutter, width: heroW, height: innerH),
                    zIndex: 5,
                    cornerRadius: heroRadius,
                    isHero: true
                )
            }
            let pos = railPositions[idx] ?? 0
            let y = gutter + Double(pos) * (railTileH + gutter)
            return WallTileFrame(
                index: idx,
                rect: WallRect(x: railX, y: y, width: railW, height: railTileH),
                zIndex: 1,
                cornerRadius: tileRadius,
                isHero: false
            )
        }
    }
}
