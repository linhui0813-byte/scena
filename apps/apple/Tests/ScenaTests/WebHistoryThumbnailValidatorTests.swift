import CoreGraphics
import Foundation
import ImageIO
@testable import ScenaEngine
import Testing

@Suite("WebHistoryThumbnailValidator & Poster Fetcher Tests")
struct WebHistoryThumbnailValidatorTests {
    private static func makeImage(
        width: Int = 480,
        height: Int = 270,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = pixel(x, y)
                let idx = (y * width + x) * 4
                bytes[idx] = r
                bytes[idx + 1] = g
                bytes[idx + 2] = b
                bytes[idx + 3] = a
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    @Test("Rejects pure black DRM frames, near-black frames, flat grey loading frames, and tiny images")
    func rejectsBlackAndFlatFrames() throws {
        let pureBlack = try Self.makeImage { _, _ in (0, 0, 0, 255) }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(pureBlack))

        let nearBlack = try Self.makeImage { x, y in
            let v = UInt8((x + y) % 10)
            return (v, v, v, 255)
        }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(nearBlack))

        let flatGrey = try Self.makeImage { _, _ in (128, 128, 128, 255) }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(flatGrey))

        let flatBlue = try Self.makeImage { _, _ in (30, 90, 200, 255) }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(flatBlue))

        let transparent = try Self.makeImage { _, _ in (255, 255, 255, 0) }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(transparent))

        let tiny = try Self.makeImage(width: 8, height: 8) { x, y in
            let v = UInt8((x * 30 + y * 20) % 255)
            return (v, v, 255 - v, 255)
        }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(tiny))

        // Black DRM frame with a tiny bright watermark dot in the corner stays rejected (> 92% dark).
        let blackWithDot = try Self.makeImage { x, y in
            if x < 12 && y < 12 { return (255, 255, 255, 255) }
            return (2, 2, 2, 255)
        }
        #expect(!WebHistoryThumbnailValidator.isUsableThumbnail(blackWithDot))
    }

    @Test("Accepts varied frames and encodes valid resized PNG <= 480x270 without upscaling")
    func acceptsVariedFrameAndResizesPNG() throws {
        let gradient = try Self.makeImage(width: 960, height: 540) { x, y in
            let r = UInt8((x * 255) / 959)
            let g = UInt8((y * 255) / 539)
            let b = UInt8(((x + y) * 127) / 1498)
            return (r, g, b, 255)
        }
        #expect(WebHistoryThumbnailValidator.isUsableThumbnail(gradient))

        let pngData = try #require(WebHistoryThumbnailValidator.encodeResizedPNG(gradient))
        let src = try #require(CGImageSourceCreateWithData(pngData as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(decoded.width == 480)
        #expect(decoded.height == 270)
        #expect(WebHistoryThumbnailValidator.isUsableThumbnail(decoded))

        // Non-16:9 image fits within 480x270 preserving aspect ratio
        let tall = try Self.makeImage(width: 600, height: 900) { x, y in
            let v = UInt8((y * 255) / 899)
            return (v, UInt8((x * 200) / 599), 180, 255)
        }
        let tallPNG = try #require(WebHistoryThumbnailValidator.encodeResizedPNG(tall))
        let tallDecoded = try #require(WebHistoryThumbnailValidator.decodeCGImage(from: tallPNG))
        #expect(tallDecoded.width <= 480)
        #expect(tallDecoded.height == 270)

        // Small image is not upscaled
        let small = try Self.makeImage(width: 240, height: 135) { x, y in
            let v = UInt8((x * 255) / 239)
            return (v, 100, UInt8(255 - ((y * 255) / 134)), 255)
        }
        let smallPNG = try #require(WebHistoryThumbnailValidator.encodeResizedPNG(small))
        let smallDecoded = try #require(WebHistoryThumbnailValidator.decodeCGImage(from: smallPNG))
        #expect(smallDecoded.width == 240)
        #expect(smallDecoded.height == 135)
    }

    @Test("WebHistoryPosterFetcher rejects non-HTTPS URLs and enforces HTTPS-only, 2xx, and maxBytes guards")
    func posterFetcherSafety() async throws {
        // Non-HTTPS URL rejected immediately before network
        let httpURL = try #require(URL(string: "http://example.com/poster.jpg"))
        #expect(await WebHistoryPosterFetcher.fetchImageData(from: httpURL) == nil)
        let fileURL = URL(fileURLWithPath: "/etc/hosts")
        #expect(await WebHistoryPosterFetcher.fetchImageData(from: fileURL) == nil)

        final class MockPosterProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                guard let url = request.url else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                switch url.path {
                case "/ok.png":
                    let res = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
                    client?.urlProtocolDidFinishLoading(self)
                case "/404.png":
                    let res = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
                    client?.urlProtocolDidFinishLoading(self)
                case "/insecure-redirect":
                    let res = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": "http://insecure.example.com/img.png"])!
                    let next = URLRequest(url: URL(string: "http://insecure.example.com/img.png")!)
                    client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: res)
                case "/huge.png":
                    let res = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(repeating: 0xAB, count: 1024))
                    client?.urlProtocolDidFinishLoading(self)
                case "/html":
                    let res = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!
                    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data("<html>nope</html>".utf8))
                    client?.urlProtocolDidFinishLoading(self)
                default:
                    let res = HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
                    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                }
            }
            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockPosterProtocol.self]

        let ok = await WebHistoryPosterFetcher.fetchImageData(
            from: URL(string: "https://cdn.example.com/ok.png")!,
            maxBytes: 512,
            configuration: config
        )
        #expect(ok?.count == 8)

        #expect(await WebHistoryPosterFetcher.fetchImageData(
            from: URL(string: "https://cdn.example.com/404.png")!,
            configuration: config
        ) == nil)
        #expect(await WebHistoryPosterFetcher.fetchImageData(
            from: URL(string: "https://cdn.example.com/insecure-redirect")!,
            configuration: config
        ) == nil)
        #expect(await WebHistoryPosterFetcher.fetchImageData(
            from: URL(string: "https://cdn.example.com/huge.png")!,
            maxBytes: 512,
            configuration: config
        ) == nil)
        #expect(await WebHistoryPosterFetcher.fetchImageData(
            from: URL(string: "https://cdn.example.com/html")!,
            configuration: config
        ) == nil)
    }
}
