import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure CoreGraphics validator and PNG encoder for cached Recently Watched thumbnails.
/// Rejects FairPlay/Widevine solid-black DRM frames and flat blank loading frames.
public enum WebHistoryThumbnailValidator {
    public static let defaultMaxWidth = 480
    public static let defaultMaxHeight = 270
    public static let maxPosterBytes = 4 * 1024 * 1024
    public static let defaultDecodeMaxPixelSize = 960
    public static let darkLumaThreshold: Double = 14.0
    public static let maxDarkPixelRatio: Double = 0.92
    public static let minLumaStdDev: Double = 4.0
    public static let minimumDimension = 16
    private static let sampleGridSide = 8

    /// Returns `true` only when the image contains visible, varied content (not pure/near-black or flat).
    public static func isUsableThumbnail(_ cgImage: CGImage) -> Bool {
        guard cgImage.width >= minimumDimension, cgImage.height >= minimumDimension else {
            return false
        }
        // Render into a compact sRGB bitmap (opaque background so fully transparent images read as black).
        let renderWidth = min(max(cgImage.width, sampleGridSide), 160)
        let renderHeight = min(max(cgImage.height, sampleGridSide), 90)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: renderWidth,
                  height: renderHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: renderWidth * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return false
        }
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
        guard let rawPtr = ctx.data else { return false }

        let pixels = rawPtr.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = renderWidth * 4
        var lumas: [Double] = []
        lumas.reserveCapacity(sampleGridSide * sampleGridSide)
        var darkCount = 0

        for gy in 0..<sampleGridSide {
            let y = min(renderHeight - 1, ((2 * gy + 1) * renderHeight) / (2 * sampleGridSide))
            let rowOffset = y * bytesPerRow
            for gx in 0..<sampleGridSide {
                let x = min(renderWidth - 1, ((2 * gx + 1) * renderWidth) / (2 * sampleGridSide))
                let pxOffset = rowOffset + x * 4
                let r = Double(pixels[pxOffset])
                let g = Double(pixels[pxOffset + 1])
                let b = Double(pixels[pxOffset + 2])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumas.append(luma)
                if luma < darkLumaThreshold {
                    darkCount += 1
                }
            }
        }

        let count = Double(lumas.count)
        guard count > 0 else { return false }
        let darkRatio = Double(darkCount) / count
        if darkRatio > maxDarkPixelRatio {
            return false
        }
        let mean = lumas.reduce(0, +) / count
        let variance = lumas.reduce(0) { acc, value in
            let diff = value - mean
            return acc + diff * diff
        } / count
        return variance.squareRoot() >= minLumaStdDev
    }

    /// Decodes raw image bytes safely with EXIF transform and a bounded max pixel dimension.
    public static func decodeCGImage(
        from data: Data,
        maxPixelSize: Int = defaultDecodeMaxPixelSize
    ) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Downscales (never upscales) an image preserving aspect ratio within `maxWidth x maxHeight` and encodes PNG.
    public static func encodeResizedPNG(
        _ cgImage: CGImage,
        maxWidth: Int = defaultMaxWidth,
        maxHeight: Int = defaultMaxHeight
    ) -> Data? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0, maxWidth > 0, maxHeight > 0 else { return nil }

        let scale = min(1.0, min(Double(maxWidth) / Double(srcW), Double(maxHeight) / Double(srcH)))
        let targetW = min(maxWidth, max(1, Int((Double(srcW) * scale).rounded())))
        let targetH = min(maxHeight, max(1, Int((Double(srcH) * scale).rounded())))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: targetW,
                  height: targetH,
                  bitsPerComponent: 8,
                  bytesPerRow: targetW * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return nil
        }
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let resized = ctx.makeImage() else { return nil }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, resized, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

/// HTTPS-only, redirect-checked, size-capped poster artwork downloader for streaming history thumbnails.
public enum WebHistoryPosterFetcher {
    public static func fetchImageData(
        from url: URL,
        referer: URL? = nil,
        maxBytes: Int = WebHistoryThumbnailValidator.maxPosterBytes,
        timeoutSeconds: TimeInterval = 10,
        configuration: URLSessionConfiguration = .ephemeral
    ) async -> Data? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              maxBytes > 0 else {
            return nil
        }

        let delegate = PosterDownloadDelegate(maxBytes: maxBytes)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        request.setValue("image/*,*/*;q=0.5", forHTTPHeaderField: "Accept")
        if let referer,
           referer.scheme?.lowercased() == "https",
           let refererHost = referer.host, !refererHost.isEmpty {
            request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }

        return await withTaskCancellationHandler {
            await delegate.start(request: request, on: session)
        } onCancel: {
            delegate.cancel()
        }
    }
}

private final class PosterDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var didFail = false
    private var didFinish = false
    private var continuation: CheckedContinuation<Data?, Never>?
    private var activeTask: URLSessionDataTask?

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func start(request: URLRequest, on session: URLSession) async -> Data? {
        await withCheckedContinuation { continuation in
            let task = session.dataTask(with: request)
            lock.lock()
            if didFail {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation
            self.activeTask = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        didFail = true
        let task = activeTask
        lock.unlock()
        task?.cancel()
    }

    private func reject(task: URLSessionTask) {
        lock.lock()
        didFail = true
        lock.unlock()
        task.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let target = request.url,
              target.scheme?.lowercased() == "https",
              let host = target.host, !host.isEmpty else {
            reject(task: task)
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            reject(task: dataTask)
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            reject(task: dataTask)
            completionHandler(.cancel)
            return
        }
        if let mime = http.mimeType?.lowercased(),
           !mime.hasPrefix("image/"),
           mime != "application/octet-stream",
           mime != "binary/octet-stream" {
            reject(task: dataTask)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if didFail || buffer.count + data.count > maxBytes {
            didFail = true
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        let cont = continuation
        continuation = nil
        activeTask = nil
        let result: Data? = (error == nil && !didFail && !buffer.isEmpty) ? buffer : nil
        lock.unlock()
        cont?.resume(returning: result)
    }
}
