import CSpinaKernel
import Darwin
import Foundation
import SpinaGenerated

public struct ScenaCoreError: Error, LocalizedError, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        "[\(code)] \(message)"
    }
}

private typealias FnAbiVersion = @convention(c) () -> UInt32
private typealias FnOpen = @convention(c) (
    UnsafePointer<UInt8>?,
    Int,
    UnsafeMutablePointer<OpaquePointer?>,
    UnsafeMutablePointer<SpinaBuf>
) -> Int32
private typealias FnDispatch = @convention(c) (
    OpaquePointer?,
    UnsafePointer<UInt8>?,
    Int,
    UnsafeMutablePointer<SpinaBuf>
) -> Int32
private typealias FnSnapshot = @convention(c) (
    OpaquePointer?,
    UnsafeMutablePointer<SpinaBuf>
) -> Int32
private typealias FnPollEffects = @convention(c) (
    OpaquePointer?,
    UInt32,
    UnsafeMutablePointer<SpinaBuf>
) -> Int32
private typealias FnClose = @convention(c) (OpaquePointer?) -> Void
private typealias FnBufFree = @convention(c) (SpinaBuf) -> Void

private final class LoadedCoreLibrary: @unchecked Sendable {
    let dlHandle: UnsafeMutableRawPointer
    let loadedPath: String
    let abiVersion: FnAbiVersion
    let open: FnOpen
    let dispatch: FnDispatch
    let snapshot: FnSnapshot
    let pollEffects: FnPollEffects
    let close: FnClose
    let bufFree: FnBufFree

    static let loadResult: Result<LoadedCoreLibrary, ScenaCoreError> = load()

    private init(
        dlHandle: UnsafeMutableRawPointer,
        loadedPath: String,
        abiVersion: FnAbiVersion,
        open: FnOpen,
        dispatch: FnDispatch,
        snapshot: FnSnapshot,
        pollEffects: FnPollEffects,
        close: FnClose,
        bufFree: FnBufFree
    ) {
        self.dlHandle = dlHandle
        self.loadedPath = loadedPath
        self.abiVersion = abiVersion
        self.open = open
        self.dispatch = dispatch
        self.snapshot = snapshot
        self.pollEffects = pollEffects
        self.close = close
        self.bufFree = bufFree
    }

    private static func candidatePaths() -> [String] {
        var paths: [String] = []
        #if DEBUG
        if let envPath = ProcessInfo.processInfo.environment["SCENA_CORE_DYLIB"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return [envPath]
        }
        #endif
        if let fwURL = Bundle.main.privateFrameworksURL?.appendingPathComponent("libscena_core.dylib") {
            paths.append(fwURL.path)
        }
        if let execURL = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let execDir = execURL.deletingLastPathComponent()
            paths.append(execDir.appendingPathComponent("../Frameworks/libscena_core.dylib").standardizedFileURL.path)
            paths.append(execDir.appendingPathComponent("libscena_core.dylib").path)
        }
        #if DEBUG
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            paths.append(dir.appendingPathComponent("core/target/release/libscena_core.dylib").path)
            paths.append(dir.appendingPathComponent("core/target/debug/libscena_core.dylib").path)
            paths.append(dir.appendingPathComponent("generated/artifacts/macos.dylib").path)
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        #endif
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    private static func loadSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
        guard let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    private static func load() -> Result<LoadedCoreLibrary, ScenaCoreError> {
        let candidates = candidatePaths()
        let fm = FileManager.default
        var errors: [String] = []

        for path in candidates {
            guard fm.fileExists(atPath: path) else { continue }
            guard let dl = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
                let detail = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
                errors.append("\(path): \(detail)")
                continue
            }
            let required = Set(SpinaKernelBridge.symbols)
            guard required.contains("spina_kernel_abi_version"),
                  let abiFn: FnAbiVersion = loadSymbol(dl, "spina_kernel_abi_version"),
                  required.contains("spina_kernel_open"),
                  let openFn: FnOpen = loadSymbol(dl, "spina_kernel_open"),
                  required.contains("spina_kernel_dispatch"),
                  let dispatchFn: FnDispatch = loadSymbol(dl, "spina_kernel_dispatch"),
                  required.contains("spina_kernel_snapshot"),
                  let snapshotFn: FnSnapshot = loadSymbol(dl, "spina_kernel_snapshot"),
                  required.contains("spina_kernel_poll_effects"),
                  let pollFn: FnPollEffects = loadSymbol(dl, "spina_kernel_poll_effects"),
                  required.contains("spina_kernel_close"),
                  let closeFn: FnClose = loadSymbol(dl, "spina_kernel_close"),
                  required.contains("spina_buf_free"),
                  let freeFn: FnBufFree = loadSymbol(dl, "spina_buf_free") else {
                dlclose(dl)
                errors.append("\(path): missing required spina_kernel_* symbol")
                continue
            }
            let actualVersion = abiFn()
            guard SpinaKernelBridge.verifyAbiVersion(actualVersion) else {
                dlclose(dl)
                errors.append("\(path): ABI version mismatch (expected \(ScenaCoreBridge.expectedAbiVersion), got \(actualVersion))")
                continue
            }
            return .success(
                LoadedCoreLibrary(
                    dlHandle: dl,
                    loadedPath: path,
                    abiVersion: abiFn,
                    open: openFn,
                    dispatch: dispatchFn,
                    snapshot: snapshotFn,
                    pollEffects: pollFn,
                    close: closeFn,
                    bufFree: freeFn
                )
            )
        }

        let summary = errors.isEmpty
            ? "libscena_core.dylib not found (searched \(candidates.count) paths). Run 'cargo build --release --manifest-path core/Cargo.toml' (or './scripts/test.sh') before running Swift tests."
            : errors.joined(separator: "; ")
        return .failure(ScenaCoreError(code: "coreLibraryUnavailable", message: summary))
    }
}

/// Thread-safe Swift bridge over the 7-symbol Spina `cabi-bytes` Rust core (`libscena_core.dylib`).
public final class ScenaCoreBridge: @unchecked Sendable {
    public static let expectedAbiVersion: UInt32 = SpinaKernelBridge.expectedAbiVersion

    private let lib: LoadedCoreLibrary
    private let handle: OpaquePointer

    public var libraryPath: String { lib.loadedPath }

    private static let sharedResult: Result<ScenaCoreBridge, ScenaCoreError> = {
        LoadedCoreLibrary.loadResult.flatMap { lib in
            do {
                return .success(try ScenaCoreBridge(lib: lib))
            } catch let err as ScenaCoreError {
                return .failure(err)
            } catch {
                return .failure(ScenaCoreError(code: "coreOpenFailed", message: error.localizedDescription))
            }
        }
    }()

    public static var shared: ScenaCoreBridge? {
        try? sharedResult.get()
    }

    public static func requireShared() throws -> ScenaCoreBridge {
        try sharedResult.get()
    }

    public convenience init() throws {
        let lib = try LoadedCoreLibrary.loadResult.get()
        try self.init(lib: lib)
    }

    private init(lib: LoadedCoreLibrary) throws {
        self.lib = lib
        var outHandle: OpaquePointer?
        var outBuf = SpinaBuf(ptr: nil, len: 0, cap: 0)
        let rc = lib.open(nil, 0, &outHandle, &outBuf)
        defer {
            if outBuf.ptr != nil && outBuf.cap > 0 {
                lib.bufFree(outBuf)
            }
        }
        guard rc == 0, let opened = outHandle else {
            let msg: String
            if let ptr = outBuf.ptr, outBuf.len > 0 {
                msg = String(decoding: Data(bytes: ptr, count: outBuf.len), as: UTF8.self)
            } else {
                msg = "spina_kernel_open returned status \(rc)"
            }
            throw ScenaCoreError(code: "coreOpenFailed", message: msg)
        }
        self.handle = opened
    }

    deinit {
        lib.close(handle)
    }

    public func dispatch(op: String, payload: [String: Any] = [:]) throws -> [String: Any] {
        let envelope: [String: Any] = ["op": op, "payload": payload]
        guard JSONSerialization.isValidJSONObject(envelope) else {
            throw ScenaCoreError(code: "invalidPayload", message: "Non-JSON-serializable payload for \(op).")
        }
        let cmdData = try JSONSerialization.data(withJSONObject: envelope, options: [])
        var outBuf = SpinaBuf(ptr: nil, len: 0, cap: 0)
        let rc: Int32 = cmdData.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return lib.dispatch(handle, ptr, raw.count, &outBuf)
        }
        defer {
            if outBuf.ptr != nil && outBuf.cap > 0 {
                lib.bufFree(outBuf)
            }
        }
        let responseData: Data
        if let ptr = outBuf.ptr, outBuf.len > 0 {
            responseData = Data(bytes: ptr, count: outBuf.len)
        } else {
            throw ScenaCoreError(code: "emptyResponse", message: "Core returned empty response for \(op) (status \(rc)).")
        }
        guard let obj = try JSONSerialization.jsonObject(with: responseData, options: []) as? [String: Any] else {
            throw ScenaCoreError(code: "invalidResponse", message: "Core returned non-object JSON for \(op).")
        }
        if let ok = obj["ok"] as? Bool, ok, rc == 0 {
            return (obj["data"] as? [String: Any]) ?? [:]
        }
        let code = (obj["code"] as? String) ?? "coreError"
        let message = (obj["message"] as? String) ?? "op \(op) failed with status \(rc)"
        throw ScenaCoreError(code: code, message: message)
    }
}
