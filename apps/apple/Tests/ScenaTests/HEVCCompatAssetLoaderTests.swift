import AVFoundation
import Foundation
import Testing
@testable import ScenaEngine

@Suite("HEVC hev1 -> hvc1 Zero-Copy Compat Loader")
struct HEVCCompatAssetLoaderTests {
    private static func makeBox(_ type: String, payload: [UInt8]) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        var out: [UInt8] = [
            UInt8((size >> 24) & 0xFF),
            UInt8((size >> 16) & 0xFF),
            UInt8((size >> 8) & 0xFF),
            UInt8(size & 0xFF),
        ]
        out.append(contentsOf: type.utf8)
        out.append(contentsOf: payload)
        return out
    }

    private static func makeSyntheticMP4(
        sampleEntryType: String,
        includeHVCC: Bool,
        includeDVCC: Bool = false
    ) -> (data: Data, tagOffset: UInt64) {
        var entryPayload = [UInt8](repeating: 0, count: 78) // VisualSampleEntry fixed fields
        if includeHVCC {
            entryPayload.append(contentsOf: makeBox("hvcC", payload: [1, 2, 3, 4]))
        }
        if includeDVCC {
            entryPayload.append(contentsOf: makeBox("dvcC", payload: [1, 0, 0, 0]))
        }
        let sampleEntry = makeBox(sampleEntryType, payload: entryPayload)

        var stsdPayload: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 1] // version/flags + entry_count=1
        stsdPayload.append(contentsOf: sampleEntry)
        let stsd = makeBox("stsd", payload: stsdPayload)
        let stbl = makeBox("stbl", payload: stsd)
        let minf = makeBox("minf", payload: stbl)
        let mdia = makeBox("mdia", payload: minf)
        let trak = makeBox("trak", payload: mdia)
        let moov = makeBox("moov", payload: trak)
        let ftyp = makeBox("ftyp", payload: Array("isom\0\0\0\0".utf8))

        var all = ftyp
        all.append(contentsOf: moov)
        // Offset of sample entry's 4-byte type inside moov -> trak -> mdia -> minf -> stbl -> stsd(8+8) -> entry(+4)
        let tagOffset = UInt64(ftyp.count + 8 + 8 + 8 + 8 + 8 + 8 + 8 + 4)
        return (Data(all), tagOffset)
    }

    private func writeTempFile(_ data: Data, ext: String = "mp4") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scena-hev1-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sample.\(ext)")
        try data.write(to: url)
        return url
    }

    @Test("Detects hev1 + hvcC sample entry offset and rejects hvc1 or missing hvcC")
    func detectsAndRejectsBoxes() throws {
        let pos = Self.makeSyntheticMP4(sampleEntryType: "hev1", includeHVCC: true)
        let posURL = try writeTempFile(pos.data)
        defer { try? FileManager.default.removeItem(at: posURL.deletingLastPathComponent()) }
        let scan = HEVCCompatBoxScanner.findHEV1PatchOffsets(in: posURL)
        #expect(scan != nil)
        #expect(scan?.fileSize == UInt64(pos.data.count))
        #expect(scan?.patchOffsets == [pos.tagOffset])

        // Already Apple-native hvc1 -> returns nil
        let hvc1 = Self.makeSyntheticMP4(sampleEntryType: "hvc1", includeHVCC: true)
        let hvc1URL = try writeTempFile(hvc1.data)
        defer { try? FileManager.default.removeItem(at: hvc1URL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: hvc1URL) == nil)

        // hev1 missing hvcC -> returns nil (fail safe)
        let noHVCC = Self.makeSyntheticMP4(sampleEntryType: "hev1", includeHVCC: false)
        let noHVCCURL = try writeTempFile(noHVCC.data)
        defer { try? FileManager.default.removeItem(at: noHVCCURL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: noHVCCURL) == nil)

        // Corrupt 0-size and truncated boxes (including boxSize > end) -> returns nil with no trap/hang
        let corrupt = Data([0, 0, 0, 0, 0x6D, 0x6F, 0x6F, 0x76, 0, 0, 0, 1, 0x6D, 0x6F, 0x6F, 0x76])
        let corruptURL = try writeTempFile(corrupt)
        defer { try? FileManager.default.removeItem(at: corruptURL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: corruptURL) == nil)

        // Real truncated box where claimed boxSize (813) exceeds file end (40)
        var trunc = [UInt8](repeating: 0, count: 32)
        trunc[3] = 32; trunc[4] = 0x66; trunc[5] = 0x74; trunc[6] = 0x79; trunc[7] = 0x70 // ftyp(32)
        trunc.append(contentsOf: [0x00, 0x00, 0x03, 0x2D, 0x6D, 0x6F, 0x6F, 0x76]) // moov(813) truncated at 40
        let truncURL = try writeTempFile(Data(trunc))
        defer { try? FileManager.default.removeItem(at: truncURL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: truncURL) == nil)
    }

    @Test("Detects dvhe + hvcC + dvcC -> dvh1 and rejects dvhe missing dvcC or hvcC")
    func detectsAndRejectsDolbyVisionBoxes() throws {
        let pos = Self.makeSyntheticMP4(sampleEntryType: "dvhe", includeHVCC: true, includeDVCC: true)
        let posURL = try writeTempFile(pos.data)
        defer { try? FileManager.default.removeItem(at: posURL.deletingLastPathComponent()) }
        let scan = HEVCCompatBoxScanner.findHEV1PatchOffsets(in: posURL)
        #expect(scan != nil)
        #expect(scan?.patches == [HEVCCompatTagPatch(offset: pos.tagOffset, replacement: .dvh1)])
        #expect(scan?.patchOffsets == [pos.tagOffset])

        // Rewrites dvhe -> dvh1 across split boundaries
        var part1 = Array("XXdv".utf8)
        var part2 = Array("heYY".utf8)
        let patches = [HEVCCompatTagPatch(offset: 2, replacement: .dvh1)]
        HEVCCompatBoxScanner.patchBytesInPlace(&part1, rangeStart: 0, patches: patches)
        HEVCCompatBoxScanner.patchBytesInPlace(&part2, rangeStart: 4, patches: patches)
        #expect(String(bytes: part1 + part2, encoding: .utf8) == "XXdvh1YY")

        // Negative control: dvhe without dvcC -> returns nil
        let noDVCC = Self.makeSyntheticMP4(sampleEntryType: "dvhe", includeHVCC: true, includeDVCC: false)
        let noDVCCURL = try writeTempFile(noDVCC.data)
        defer { try? FileManager.default.removeItem(at: noDVCCURL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: noDVCCURL) == nil)

        // Negative control: dvhe without hvcC -> returns nil
        let noHVCC = Self.makeSyntheticMP4(sampleEntryType: "dvhe", includeHVCC: false, includeDVCC: true)
        let noHVCCURL = try writeTempFile(noHVCC.data)
        defer { try? FileManager.default.removeItem(at: noHVCCURL.deletingLastPathComponent()) }
        #expect(HEVCCompatBoxScanner.findHEV1PatchOffsets(in: noHVCCURL) == nil)
    }

    @Test("Rewrites hev1 -> hvc1 cleanly across split chunk boundaries")
    func patchesSplitBoundaryReads() {
        let full = Array("XXhev1YY".utf8)
        let offsets: [UInt64] = [2]

        // Split right in the middle: ["XXhe", "v1YY"]
        var part1 = Array(full[0..<4])
        var part2 = Array(full[4..<8])
        HEVCCompatBoxScanner.patchBytesInPlace(&part1, rangeStart: 0, patchOffsets: offsets)
        HEVCCompatBoxScanner.patchBytesInPlace(&part2, rangeStart: 4, patchOffsets: offsets)
        #expect(String(bytes: part1 + part2, encoding: .utf8) == "XXhvc1YY")

        // Single-byte reads across tag
        var rebuilt: [UInt8] = []
        for idx in 0..<full.count {
            var b = [full[idx]]
            HEVCCompatBoxScanner.patchBytesInPlace(&b, rangeStart: UInt64(idx), patchOffsets: offsets)
            rebuilt.append(b[0])
        }
        #expect(String(bytes: rebuilt, encoding: .utf8) == "XXhvc1YY")
    }

    @Test("End-to-end AVAssetImageGenerator decodes FFmpeg-muxed hev1 HEVC MP4")
    func decodesRealHEV1MP4IfFFmpegPresent() async throws {
        let ffmpegCandidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let ffmpeg = ffmpegCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scena-hev1-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("clip.mp4")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = [
            "-y", "-v", "error",
            "-f", "lavfi", "-i", "color=c=blue:s=320x180:r=24:d=0.5",
            "-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-tag:v", "hev1",
            "-movflags", "+faststart",
            outURL.path,
        ]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let rawAsset = AVURLAsset(url: outURL)
        let rawPlayable = (try? await rawAsset.load(.isPlayable)) ?? true
        #expect(rawPlayable == false)

        let compatAsset = ScenaAVAssetFactory.makeAsset(url: outURL)
        let compatPlayable = try await compatAsset.load(.isPlayable)
        #expect(compatPlayable == true)

        let gen = AVAssetImageGenerator(asset: compatAsset)
        let (img, _) = try await gen.image(at: CMTime(seconds: 0.1, preferredTimescale: 600))
        #expect(img.width == 320)
        #expect(img.height == 180)
    }
}
