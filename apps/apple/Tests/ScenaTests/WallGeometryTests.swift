import Foundation
import Testing
import TubeWallCore

@Suite("WallGeometry 2-Tile & Aspect Layout Tests")
struct WallGeometryTests {
    @Test("2-tile landscape layout places tiles side-by-side in 2x1 with 16:9 aspect framing centered vertically")
    func twoTileSideBySideLandscape() {
        let dims = WallGeometry.gridDimensions(count: 2, canvasWidth: 1280, canvasHeight: 720)
        #expect(dims.columns == 2)
        #expect(dims.rows == 1)

        let frames = WallGeometry.computeFrames(
            count: 2,
            style: .grid,
            canvasWidth: 1280,
            canvasHeight: 720,
            heroIndex: 0,
            gutter: 10,
            tileRadius: 12
        )
        #expect(frames.count == 2)
        // Side-by-side: same Y center, second tile to the right of first tile
        #expect(abs(frames[0].rect.midY - frames[1].rect.midY) < 0.01)
        #expect(frames[1].rect.x > frames[0].rect.x + frames[0].rect.width)
        // Aspect ratio strictly 16:9
        let aspect0 = frames[0].rect.width / frames[0].rect.height
        let aspect1 = frames[1].rect.width / frames[1].rect.height
        #expect(abs(aspect0 - (16.0 / 9.0)) < 0.01)
        #expect(abs(aspect1 - (16.0 / 9.0)) < 0.01)
        // Vertically centered inside canvas
        #expect(abs(frames[0].rect.midY - 360.0) < 0.01)
    }

    @Test("2-tile square/portrait canvas remains valid without distortion or clipping")
    func twoTilePortraitAndBounds() {
        let frames = WallGeometry.computeFrames(
            count: 2,
            style: .grid,
            canvasWidth: 600,
            canvasHeight: 900,
            gutter: 10
        )
        #expect(frames.count == 2)
        for frame in frames {
            #expect(frame.rect.width > 0)
            #expect(frame.rect.height > 0)
            #expect(frame.rect.x >= 0)
            #expect(frame.rect.y >= 0)
            #expect(frame.rect.x + frame.rect.width <= 600.01)
            #expect(frame.rect.y + frame.rect.height <= 900.01)
        }
    }
}
