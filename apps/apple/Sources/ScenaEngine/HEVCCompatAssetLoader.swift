import AVFoundation
import Darwin
import Foundation
import ObjectiveC

/// Target FourCC replacement for zero-copy ISO BMFF sample-entry rewriting.
public enum HEVCCompatReplacement: Equatable, Sendable {
    case hvc1
    case dvh1

    public var bytes: (UInt8, UInt8, UInt8, UInt8) {
        switch self {
        case .hvc1: return (0x68, 0x76, 0x63, 0x31) // "hvc1"
        case .dvh1: return (0x64, 0x76, 0x68, 0x31) // "dvh1"
        }
    }

    public var fourCC: String {
        switch self {
        case .hvc1: return "hvc1"
        case .dvh1: return "dvh1"
        }
    }
}

/// Single 4-byte sample-entry FourCC patch within an ISO BMFF file.
public struct HEVCCompatTagPatch: Equatable, Sendable {
    public let offset: UInt64
    public let replacement: HEVCCompatReplacement

    public init(offset: UInt64, replacement: HEVCCompatReplacement) {
        self.offset = offset
        self.replacement = replacement
    }
}

/// Result of scanning an ISO BMFF (MP4 / M4V / MOV) file for `hev1` (`hvcC`) or `dvhe`
/// (`hvcC` + `dvcC`) sample entries eligible for zero-copy AVFoundation tag rewriting.
public struct HEVCCompatScanResult: Equatable, Sendable {
    public let fileSize: UInt64
    public let patches: [HEVCCompatTagPatch]

    public var patchOffsets: [UInt64] {
        patches.map(\.offset)
    }

    public init(fileSize: UInt64, patches: [HEVCCompatTagPatch]) {
        self.fileSize = fileSize
        self.patches = patches
    }

    public init(fileSize: UInt64, patchOffsets: [UInt64]) {
        self.fileSize = fileSize
        self.patches = patchOffsets.map { HEVCCompatTagPatch(offset: $0, replacement: .hvc1) }
    }
}

/// Pure read-only ISO BMFF box scanner that locates 4-byte `hev1` and `dvhe` FourCC offsets
/// eligible for zero-copy in-memory rewriting to `hvc1` / `dvh1` for AVFoundation compatibility.
public enum HEVCCompatBoxScanner {
    public static let supportedExtensions: Set<String> = ["mp4", "m4v", "mov"]
    private static let containerTypes: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]
    private static let maxDepth = 12
    private static let maxIterations = 4096
    private static let maxStsdEntries = 64
    private static let maxSampleEntryChildren = 64
    private static let visualSampleEntryFixedBytes: UInt64 = 78

    /// Returns `nil` when the URL is non-local, unsupported, unreadable, or contains
    /// no `hev1` (`hvcC`) or `dvhe` (`hvcC` + `dvcC`) video sample entries.
    public static func findHEV1PatchOffsets(in url: URL) -> HEVCCompatScanResult? {
        guard url.isFileURL, supportedExtensions.contains(url.pathExtension.lowercased()) else {
            return nil
        }
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 16 else {
            return nil
        }
        let fileSize = UInt64(st.st_size)
        var patches: [HEVCCompatTagPatch] = []
        var iterations = 0
        scanBoxes(fd: fd, start: 0, end: fileSize, depth: 0, iterations: &iterations, patches: &patches)
        guard !patches.isEmpty else { return nil }
        patches.sort { $0.offset < $1.offset }
        return HEVCCompatScanResult(fileSize: fileSize, patches: patches)
    }

    /// Rewrites any bytes inside `buffer` (representing file range `[rangeStart, rangeStart + buffer.count)`)
    /// that overlap any 4-byte offset in `patches` to its target FourCC (`"hvc1"` or `"dvh1"`).
    public static func patchBytesInPlace(
        _ buffer: inout [UInt8],
        rangeStart: UInt64,
        patches: [HEVCCompatTagPatch]
    ) {
        let rangeEnd = rangeStart &+ UInt64(buffer.count)
        guard rangeEnd >= rangeStart else { return }

        for patch in patches {
            let pOff = patch.offset
            if pOff >= rangeEnd { break }
            let pEnd = pOff &+ 4
            guard pEnd > pOff, pEnd > rangeStart else { continue }
            let tag = patch.replacement.bytes
            let overlapStart = max(rangeStart, pOff)
            let overlapEnd = min(rangeEnd, pEnd)
            for absPos in overlapStart..<overlapEnd {
                let bufIdx = Int(absPos - rangeStart)
                let tagIdx = Int(absPos - pOff)
                let replacement: UInt8
                switch tagIdx {
                case 0: replacement = tag.0
                case 1: replacement = tag.1
                case 2: replacement = tag.2
                default: replacement = tag.3
                }
                buffer[bufIdx] = replacement
            }
        }
    }

    /// Back-compatible overload rewriting all given offsets to ASCII `"hvc1"`.
    public static func patchBytesInPlace(
        _ buffer: inout [UInt8],
        rangeStart: UInt64,
        patchOffsets: [UInt64]
    ) {
        patchBytesInPlace(
            &buffer,
            rangeStart: rangeStart,
            patches: patchOffsets.map { HEVCCompatTagPatch(offset: $0, replacement: .hvc1) }
        )
    }

    fileprivate static func preadExact(fd: Int32, offset: UInt64, count: Int) -> [UInt8]? {
        guard count >= 0, offset <= UInt64(Int64.max) else { return nil }
        if count == 0 { return [] }
        var buf = [UInt8](repeating: 0, count: count)
        var total = 0
        while total < count {
            let n = buf.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.pread(fd, base.advanced(by: total), count - total, off_t(offset) + off_t(total))
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            total += n
        }
        if total == count { return buf }
        if total == 0 { return nil }
        return Array(buf.prefix(total))
    }

    private static func u32BE(_ b: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) |
        (UInt32(b[i + 1]) << 16) |
        (UInt32(b[i + 2]) << 8) |
        UInt32(b[i + 3])
    }

    private static func u64BE(_ b: [UInt8], _ i: Int) -> UInt64 {
        (UInt64(u32BE(b, i)) << 32) | UInt64(u32BE(b, i + 4))
    }

    private static func fourCC(_ b: [UInt8], _ i: Int) -> String {
        String(bytes: b[i..<(i + 4)], encoding: .isoLatin1) ?? ""
    }

    private static func scanBoxes(
        fd: Int32,
        start: UInt64,
        end: UInt64,
        depth: Int,
        iterations: inout Int,
        patches: inout [HEVCCompatTagPatch]
    ) {
        guard depth < maxDepth else { return }
        var pos = start
        while pos + 8 <= end {
            iterations += 1
            guard iterations <= maxIterations else { return }
            let toRead = Int(min(UInt64(16), end - pos))
            guard let hdr = preadExact(fd: fd, offset: pos, count: toRead), hdr.count >= 8 else {
                return
            }
            let size32 = UInt64(u32BE(hdr, 0))
            let type = fourCC(hdr, 4)
            let boxSize: UInt64
            let headerLen: UInt64
            if size32 == 1 {
                guard hdr.count >= 16 else { return }
                boxSize = u64BE(hdr, 8)
                headerLen = 16
            } else if size32 == 0 {
                boxSize = end - pos
                headerLen = 8
            } else {
                boxSize = size32
                headerLen = 8
            }
            guard boxSize >= headerLen, boxSize <= end - pos else { return }
            let payloadStart = pos + headerLen
            let boxEnd = pos + boxSize

            if containerTypes.contains(type) {
                scanBoxes(fd: fd, start: payloadStart, end: boxEnd, depth: depth + 1, iterations: &iterations, patches: &patches)
            } else if type == "stsd" {
                scanStsd(fd: fd, start: payloadStart, end: boxEnd, iterations: &iterations, patches: &patches)
            }

            if boxEnd <= pos { return }
            pos = boxEnd
        }
    }

    private static func scanStsd(
        fd: Int32,
        start: UInt64,
        end: UInt64,
        iterations: inout Int,
        patches: inout [HEVCCompatTagPatch]
    ) {
        guard start + 8 <= end, let stsdHdr = preadExact(fd: fd, offset: start, count: 8), stsdHdr.count == 8 else {
            return
        }
        let entryCount = Int(min(UInt64(u32BE(stsdHdr, 4)), UInt64(maxStsdEntries)))
        var epos = start + 8
        for _ in 0..<entryCount {
            iterations += 1
            guard iterations <= maxIterations, epos + 8 <= end else { return }
            guard let eh = preadExact(fd: fd, offset: epos, count: 8), eh.count == 8 else { return }
            let esize = UInt64(u32BE(eh, 0))
            let etype = fourCC(eh, 4)
            guard esize >= 8, esize <= end - epos else { return }
            let entryEnd = epos + esize
            let childStart = epos + 8 + visualSampleEntryFixedBytes
            if etype == "hev1", childStart < entryEnd {
                let flags = sampleEntryChildFlags(fd: fd, start: childStart, end: entryEnd, needDVCC: false, iterations: &iterations)
                if flags.hasHVCC {
                    patches.append(HEVCCompatTagPatch(offset: epos + 4, replacement: .hvc1))
                }
            } else if etype == "dvhe", childStart < entryEnd {
                let flags = sampleEntryChildFlags(fd: fd, start: childStart, end: entryEnd, needDVCC: true, iterations: &iterations)
                if flags.hasHVCC && flags.hasDVCC {
                    patches.append(HEVCCompatTagPatch(offset: epos + 4, replacement: .dvh1))
                }
            }
            epos = entryEnd
        }
    }

    private static func sampleEntryChildFlags(
        fd: Int32,
        start: UInt64,
        end: UInt64,
        needDVCC: Bool,
        iterations: inout Int
    ) -> (hasHVCC: Bool, hasDVCC: Bool) {
        var pos = start
        var count = 0
        var hasHVCC = false
        var hasDVCC = false
        while pos + 8 <= end && count < maxSampleEntryChildren {
            iterations += 1
            count += 1
            guard iterations <= maxIterations else { return (hasHVCC, hasDVCC) }
            let toRead = Int(min(UInt64(16), end - pos))
            guard let hdr = preadExact(fd: fd, offset: pos, count: toRead), hdr.count >= 8 else {
                return (hasHVCC, hasDVCC)
            }
            let size32 = UInt64(u32BE(hdr, 0))
            let type = fourCC(hdr, 4)
            let boxSize: UInt64
            let headerLen: UInt64
            if size32 == 1 {
                guard hdr.count >= 16 else { return (hasHVCC, hasDVCC) }
                boxSize = u64BE(hdr, 8)
                headerLen = 16
            } else if size32 == 0 {
                boxSize = end - pos
                headerLen = 8
            } else {
                boxSize = size32
                headerLen = 8
            }
            guard boxSize >= headerLen, boxSize <= end - pos else { return (hasHVCC, hasDVCC) }
            if type == "hvcC" {
                hasHVCC = true
                if !needDVCC || hasDVCC { return (hasHVCC, hasDVCC) }
            } else if type == "dvcC" {
                hasDVCC = true
                if hasHVCC { return (hasHVCC, hasDVCC) }
            }
            pos += boxSize
        }
        return (hasHVCC, hasDVCC)
    }
}

/// Zero-copy `AVAssetResourceLoaderDelegate` that streams a local MP4/M4V/MOV in 512 KB chunks
/// via `pread` and rewrites only `hev1` -> `hvc1` and `dvhe` -> `dvh1` FourCC bytes in memory.
private final class HEVCCompatResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let chunkSize = 512 * 1024

    private let fd: Int32
    private let fileSize: UInt64
    private let patches: [HEVCCompatTagPatch]
    private let contentType: String

    init?(url: URL, scan: HEVCCompatScanResult) {
        let opened = Darwin.open(url.path, O_RDONLY)
        guard opened >= 0 else { return nil }
        self.fd = opened
        self.fileSize = scan.fileSize
        self.patches = scan.patches
        self.contentType = url.pathExtension.lowercased() == "mov"
            ? "com.apple.quicktime-movie"
            : "public.mpeg-4"
        super.init()
    }

    deinit {
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = Int64(fileSize)
            info.isByteRangeAccessSupported = true
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            if !loadingRequest.isCancelled {
                loadingRequest.finishLoading()
            }
            return true
        }

        let startOffset = UInt64(max(0, dataRequest.currentOffset))
        guard startOffset < fileSize else {
            if !loadingRequest.isCancelled {
                loadingRequest.finishLoading()
            }
            return true
        }

        let remainingTotal: UInt64
        if dataRequest.requestsAllDataToEndOfResource {
            remainingTotal = fileSize - startOffset
        } else {
            let requested = UInt64(max(0, dataRequest.requestedLength))
            remainingTotal = min(requested, fileSize - startOffset)
        }

        var cursor = startOffset
        var remaining = remainingTotal
        var scratch = [UInt8](repeating: 0, count: Int(min(UInt64(Self.chunkSize), max(1, remainingTotal))))

        while remaining > 0 {
            if loadingRequest.isCancelled {
                return true
            }
            let want = Int(min(UInt64(Self.chunkSize), remaining))
            if scratch.count < want {
                scratch = [UInt8](repeating: 0, count: want)
            }
            var got = 0
            while got < want {
                if loadingRequest.isCancelled {
                    return true
                }
                let n = scratch.withUnsafeMutableBytes { raw -> ssize_t in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.pread(fd, base.advanced(by: got), want - got, off_t(cursor) + off_t(got))
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    if !loadingRequest.isCancelled {
                        loadingRequest.finishLoading(with: err)
                    }
                    return true
                }
                if n == 0 {
                    break
                }
                got += n
            }

            if got == 0 {
                break
            }

            var chunk = got == scratch.count ? scratch : Array(scratch.prefix(got))
            HEVCCompatBoxScanner.patchBytesInPlace(&chunk, rangeStart: cursor, patches: patches)
            dataRequest.respond(with: Data(chunk))
            cursor += UInt64(got)
            remaining -= UInt64(got)
            if got < want {
                break
            }
        }

        if !loadingRequest.isCancelled {
            loadingRequest.finishLoading()
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        // Chunk loop polls loadingRequest.isCancelled before each read and exits promptly.
    }
}

/// Shared `AVURLAsset` factory that transparently enables zero-copy `hev1` -> `hvc1` and
/// `dvhe` -> `dvh1` compatibility for local FFmpeg-muxed HEVC / Dolby Vision MP4/M4V/MOV files.
public enum ScenaAVAssetFactory {
    private nonisolated(unsafe) static var loaderAssocKey: UInt8 = 0
    private static let loaderQueue = DispatchQueue(label: "com.scenaplayer.hev1-loader", qos: .userInitiated)

    public static func makeAsset(url: URL, httpHeaders: [String: String]? = nil) -> AVURLAsset {
        if let httpHeaders, !httpHeaders.isEmpty, !url.isFileURL {
            return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": httpHeaders])
        }
        if url.isFileURL,
           let scan = HEVCCompatBoxScanner.findHEV1PatchOffsets(in: url),
           let loader = HEVCCompatResourceLoader(url: url, scan: scan) {
            let safeName = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "video.mp4"
            let compatURL = URL(string: "scena-hev1://local/\(UUID().uuidString)/\(safeName)")!
            let asset = AVURLAsset(url: compatURL)
            asset.resourceLoader.setDelegate(loader, queue: loaderQueue)
            objc_setAssociatedObject(asset, &loaderAssocKey, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return asset
        }
        return AVURLAsset(url: url)
    }
}
