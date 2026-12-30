import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import ScenaEngine

@Suite("LibMPV Universal Codec Backend & ABI")
struct LibMPVBackendTests {
    private static func findFFmpeg() -> String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    private static func runFFmpeg(_ ffmpeg: String, args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-y", "-v", "error"] + args
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
    }

    private static func countNonBlackPixels(in image: CGImage) -> Int {
        let w = image.width
        let h = image.height
        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var nonBlack = 0
        var i = 0
        while i + 3 < rgba.count {
            if rgba[i] > 16 || rgba[i + 1] > 16 || rgba[i + 2] > 16 {
                nonBlack += 1
            }
            i += 4
        }
        return nonBlack
    }

    @Test("ABI struct sizes and offsets match libmpv 2.x C headers on 64-bit Darwin")
    func abiLayoutMatchesHeaders() {
        #expect(MemoryLayout<MPVEvent>.stride == 24)
        #expect(MemoryLayout<MPVEvent>.offset(of: \.eventID) == 0)
        #expect(MemoryLayout<MPVEvent>.offset(of: \.error) == 4)
        #expect(MemoryLayout<MPVEvent>.offset(of: \.replyUserdata) == 8)
        #expect(MemoryLayout<MPVEvent>.offset(of: \.data) == 16)

        #expect(MemoryLayout<MPVEventProperty>.stride == 24)
        #expect(MemoryLayout<MPVEventProperty>.offset(of: \.name) == 0)
        #expect(MemoryLayout<MPVEventProperty>.offset(of: \.format) == 8)
        #expect(MemoryLayout<MPVEventProperty>.offset(of: \.data) == 16)

        #expect(MemoryLayout<MPVEventEndFile>.stride == 32)
        #expect(MemoryLayout<MPVEventEndFile>.offset(of: \.reason) == 0)
        #expect(MemoryLayout<MPVEventEndFile>.offset(of: \.error) == 4)
        #expect(MemoryLayout<MPVEventEndFile>.offset(of: \.playlistEntryID) == 8)
        #expect(MemoryLayout<MPVEventEndFile>.offset(of: \.playlistInsertID) == 16)
        #expect(MemoryLayout<MPVEventEndFile>.offset(of: \.playlistInsertNumEntries) == 24)

        #expect(MemoryLayout<MPVRenderParam>.stride == 16)
        #expect(MemoryLayout<MPVRenderParam>.offset(of: \.type) == 0)
        #expect(MemoryLayout<MPVRenderParam>.offset(of: \.data) == 8)

        #expect(MemoryLayout<MPVOpenGLInitParams>.stride == 16)
        #expect(MemoryLayout<MPVOpenGLInitParams>.offset(of: \.getProcAddress) == 0)
        #expect(MemoryLayout<MPVOpenGLInitParams>.offset(of: \.getProcAddressCtx) == 8)

        #expect(MemoryLayout<MPVOpenGLFBO>.stride == 16)
        #expect(MemoryLayout<MPVOpenGLFBO>.offset(of: \.fbo) == 0)
        #expect(MemoryLayout<MPVOpenGLFBO>.offset(of: \.w) == 4)
        #expect(MemoryLayout<MPVOpenGLFBO>.offset(of: \.h) == 8)
        #expect(MemoryLayout<MPVOpenGLFBO>.offset(of: \.internalFormat) == 12)
    }

    @Test("loadfile args handle mpv <0.38 and >=0.38 API versions, and DSP filter builds lavfi cleanly")
    func helpersAndDSPFilter() {
        #expect(LibMPVBackend.loadFileCommandArgs(apiVersion: (2 << 16) | 6, target: "/a.mkv", startAt: 0) == ["loadfile", "/a.mkv", "replace"])
        #expect(LibMPVBackend.loadFileCommandArgs(apiVersion: (2 << 16) | 6, target: "/a.mkv", startAt: 12.5) == ["loadfile", "/a.mkv", "replace", "-1", "start=12.500"])
        #expect(LibMPVBackend.loadFileCommandArgs(apiVersion: (2 << 16) | 2, target: "/a.mkv", startAt: 12.5) == ["loadfile", "/a.mkv", "replace", "start=12.500"])

        var dsp = AudioDSPSettings(volume: 1.5, delayMs: 150, eqEnabled: true, eqPreset: .lateNight)
        dsp.eqBandsDB = AudioEQPreset.lateNight.gainsDB
        let af = LibMPVBackend.buildLavfiFilter(for: dsp)
        #expect(af.hasPrefix("lavfi=["))
        #expect(af.contains("equalizer="))
        #expect(af.contains("acompressor="))

        let flat = AudioDSPSettings(volume: 1.0, delayMs: 0, eqEnabled: false, eqPreset: .flat)
        #expect(LibMPVBackend.buildLavfiFilter(for: flat) == "")
    }

    @Test("defaultSearchPaths honors SCENA_LIBMPV_DYLIB and includes Homebrew and /usr/local")
    func searchPathsIncludeEnvOverride() {
        let paths = LibMPVLoader.defaultSearchPaths(
            executableURL: URL(fileURLWithPath: "/Applications/Scena.app/Contents/MacOS/scena"),
            environment: ["SCENA_LIBMPV_DYLIB": "/custom/libmpv.2.dylib"]
        )
        #expect(paths.first == "/custom/libmpv.2.dylib")
        #expect(paths.contains("/Applications/Scena.app/Contents/Frameworks/libmpv.2.dylib"))
        #expect(paths.contains("/opt/homebrew/lib/libmpv.2.dylib"))
        #expect(paths.contains("/usr/local/lib/libmpv.2.dylib"))
    }

    @Test("End-to-end libmpv loads MKV (HEVC+AAC) and WebM (VP9+Opus) and renders non-black SW frames")
    @MainActor
    func loadsAndRendersMKVAndWebM() async throws {
        guard LibMPVLoader.probe().available, let ffmpeg = Self.findFFmpeg() else {
            return
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scena-mpv-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mkvURL = dir.appendingPathComponent("test.mkv")
        let webmURL = dir.appendingPathComponent("test.webm")

        try Self.runFFmpeg(ffmpeg, args: [
            "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=1.5",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1.5",
            "-c:v", "libx265", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-shortest",
            mkvURL.path
        ])
        try Self.runFFmpeg(ffmpeg, args: [
            "-f", "lavfi", "-i", "testsrc=size=320x180:rate=24:duration=1.5",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1.5",
            "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-pix_fmt", "yuv420p",
            "-c:a", "libopus", "-shortest",
            webmURL.path
        ])

        final class Capture: MediaEngineDelegate {
            var duration: Double = 0
            var tracks: [MediaTrack] = []
            var error: String?
            func engineDidUpdateTime(_ time: Double) {}
            func engineDidUpdateDuration(_ duration: Double) { self.duration = duration }
            func engineDidUpdatePlaying(_ isPlaying: Bool) {}
            func engineDidUpdateMetadata(info: MediaInfo, tracks: [MediaTrack]) {
                self.tracks = tracks
                if info.duration > 0 { self.duration = info.duration }
            }
            func engineDidReachEnd() {}
            func engineDidEncounterError(_ message: String) { self.error = message }
        }

        for mediaURL in [mkvURL, webmURL] {
            let backend = LibMPVBackend()
            let capture = Capture()
            backend.delegate = capture
            backend.load(url: mediaURL, autoPlay: false, rate: 1.0, volume: 0.5, isMuted: true)

            var rendered: CGImage?
            for _ in 0..<40 {
                backend.drainEvents()
                if rendered == nil {
                    if let img = backend.renderSoftwareFrame(width: 320, height: 180),
                       Self.countNonBlackPixels(in: img) > 5000 {
                        rendered = img
                    }
                }
                if capture.duration > 0.5 && !capture.tracks.isEmpty && rendered != nil {
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }

            #expect(capture.error == nil)
            #expect(capture.duration > 0.5)
            #expect(capture.tracks.contains(where: { $0.kind == .video }))
            #expect(capture.tracks.contains(where: { $0.kind == .audio }))
            #expect(rendered != nil)
            #expect(backend.activeRenderBackend == .software)
            #expect(backend.isRenderReady)
            backend.stop()
            #expect(!backend.isRenderReady)
        }
    }

    @Test("PlaybackSession auto-falls back AVFoundation -> libmpv on VP9-in-MP4 and survives rapid teardown")
    @MainActor
    func autoFallbackVP9InMP4AndRapidTeardown() async throws {
        guard LibMPVLoader.probe().available, let ffmpeg = Self.findFFmpeg() else {
            return
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scena-vp9-mp4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vp9MP4 = dir.appendingPathComponent("vp9.mp4")
        try Self.runFFmpeg(ffmpeg, args: [
            "-f", "lavfi", "-i", "smptebars=size=320x180:rate=24:duration=1.5",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=1.5",
            "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-shortest", "-movflags", "+faststart",
            vp9MP4.path
        ])

        let rawAsset = AVURLAsset(url: vp9MP4)
        let rawVideoTracks = (try? await rawAsset.load(.tracks))?.filter { $0.mediaType == .video } ?? []
        let vp9PlayableBeforeOpen: Bool
        if let vt = rawVideoTracks.first {
            vp9PlayableBeforeOpen = (try? await vt.load(.isPlayable)) ?? false
        } else {
            vp9PlayableBeforeOpen = false
        }

        let session = PlaybackSession()
        session.open(url: vp9MP4, autoPlay: false)

        if !vp9PlayableBeforeOpen {
            var fellBack = false
            for _ in 0..<50 {
                session.mpvBackend.drainEvents()
                if session.activeBackendKind == .libmpv && session.duration > 0.5 {
                    fellBack = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(fellBack)
            #expect(session.activeBackendKind == .libmpv)
            #expect(session.statusError == nil)
        } else {
            // Earlier libmpv VideoToolbox decode in the same process registers macOS supplemental VP9 decoding.
            // Verify healthy native playback AND deterministically exercise the fallback state machine.
            for _ in 0..<30 {
                if session.duration > 0.5 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(session.statusError == nil)
            #expect(session.duration > 0.5)
            session.engineDidDetectUndecodableVideo(codec: "VP9")
            var switched = false
            for _ in 0..<50 {
                session.mpvBackend.drainEvents()
                if session.activeBackendKind == .libmpv && session.duration > 0.5 {
                    switched = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(switched)
            #expect(session.activeBackendKind == .libmpv)
            #expect(session.statusError == nil)
        }

        // Rapid open -> switch -> close cycles must not crash or hang.
        let mkv = dir.appendingPathComponent("rapid.mkv")
        try Self.runFFmpeg(ffmpeg, args: [
            "-f", "lavfi", "-i", "color=c=red:s=160x90:r=15:d=0.5",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            mkv.path
        ])
        for _ in 0..<5 {
            session.open(url: mkv, autoPlay: true)
            _ = session.mpvBackend.renderSoftwareFrame(width: 160, height: 90)
            session.open(url: vp9MP4, autoPlay: false)
            session.close()
        }
        #expect(session.currentURL == nil)
        #expect(!session.mpvBackend.isRenderReady)
    }

    @Test("PlaybackSession reports brew install mpv when fallback is triggered without libmpv")
    @MainActor
    func fallbackReportsMissingLibMPVActionably() {
        let session = PlaybackSession(mpvSearchPaths: ["/nonexistent/libmpv.2.dylib"])
        session.open(url: URL(fileURLWithPath: "/tmp/unplayable.mp4"), autoPlay: false)
        session.engineDidDetectUndecodableVideo(codec: "VP9")
        #expect(session.activeBackendKind == .avFoundation)
        #expect(session.statusError?.contains("VP9") == true)
        #expect(session.statusError?.contains("brew install mpv") == true)
        session.close()
    }
}
