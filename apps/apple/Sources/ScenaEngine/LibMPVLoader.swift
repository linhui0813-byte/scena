import Darwin
import Foundation

public struct LibMPVAvailability: Sendable, Codable, Equatable {
    public let available: Bool
    public let loadedPath: String?
    public let clientAPIVersion: String?
    public let probedPaths: [String]
    public let reason: String

    public init(
        available: Bool,
        loadedPath: String?,
        clientAPIVersion: String?,
        probedPaths: [String],
        reason: String
    ) {
        self.available = available
        self.loadedPath = loadedPath
        self.clientAPIVersion = clientAPIVersion
        self.probedPaths = probedPaths
        self.reason = reason
    }
}

/// Zero-compile-time-dependency dynamic loader for `libmpv.2.dylib`.
public final class LibMPVLoader: @unchecked Sendable {
    public typealias ClientAPIVersionFn = @convention(c) () -> UInt
    public typealias CreateFn = @convention(c) () -> OpaquePointer?
    public typealias InitializeFn = @convention(c) (OpaquePointer) -> Int32
    public typealias TerminateDestroyFn = @convention(c) (OpaquePointer) -> Void
    public typealias SetPropertyStringFn = @convention(c) (OpaquePointer, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32

    public static func defaultSearchPaths(executableURL: URL? = Bundle.main.executableURL) -> [String] {
        var paths: [String] = []
        if let execDir = executableURL?.deletingLastPathComponent() {
            let bundled = execDir
                .deletingLastPathComponent()
                .appendingPathComponent("Frameworks/libmpv.2.dylib")
                .path
            paths.append(bundled)
        }
        paths.append("/opt/homebrew/lib/libmpv.2.dylib")
        return paths
    }

    public static func probe(searchPaths: [String] = defaultSearchPaths()) -> LibMPVAvailability {
        let fm = FileManager.default
        var failures: [String] = []

        for path in searchPaths {
            guard fm.fileExists(atPath: path) else {
                failures.append("\(path) (missing)")
                continue
            }
            guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else {
                let err = dlerror().map { String(cString: $0) } ?? "dlopen failed"
                failures.append("\(path) (\(err))")
                continue
            }
            defer { dlclose(handle) }

            if let sym = dlsym(handle, "mpv_client_api_version") {
                let fn = unsafeBitCast(sym, to: ClientAPIVersionFn.self)
                let version = fn()
                let major = version >> 16
                let minor = version & 0xFFFF
                return LibMPVAvailability(
                    available: true,
                    loadedPath: path,
                    clientAPIVersion: "\(major).\(minor)",
                    probedPaths: searchPaths,
                    reason: "Loaded dynamically via dlopen"
                )
            }
            failures.append("\(path) (missing mpv_client_api_version symbol)")
        }

        return LibMPVAvailability(
            available: false,
            loadedPath: nil,
            clientAPIVersion: nil,
            probedPaths: searchPaths,
            reason: failures.isEmpty ? "No libmpv paths configured" : failures.joined(separator: "; ")
        )
    }

    private let handle: UnsafeMutableRawPointer
    public let loadedPath: String
    public let clientAPIVersion: String
    public let clientAPIVersionFn: ClientAPIVersionFn
    public let createFn: CreateFn
    public let initializeFn: InitializeFn
    public let terminateDestroyFn: TerminateDestroyFn
    public let setPropertyStringFn: SetPropertyStringFn?

    public static func loadWithAvailability(
        searchPaths: [String] = defaultSearchPaths()
    ) -> (loader: LibMPVLoader?, availability: LibMPVAvailability) {
        let fm = FileManager.default
        var failures: [String] = []

        for path in searchPaths {
            guard fm.fileExists(atPath: path) else {
                failures.append("\(path) (missing)")
                continue
            }
            guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else {
                let err = dlerror().map { String(cString: $0) } ?? "dlopen failed"
                failures.append("\(path) (\(err))")
                continue
            }
            guard
                let symVer = dlsym(handle, "mpv_client_api_version"),
                let symCreate = dlsym(handle, "mpv_create"),
                let symInit = dlsym(handle, "mpv_initialize"),
                let symDestroy = dlsym(handle, "mpv_terminate_destroy")
            else {
                dlclose(handle)
                failures.append("\(path) (missing required mpv symbols)")
                continue
            }

            let verFn = unsafeBitCast(symVer, to: ClientAPIVersionFn.self)
            let rawVersion = verFn()
            let version = "\(rawVersion >> 16).\(rawVersion & 0xFFFF)"
            let propFn = dlsym(handle, "mpv_set_property_string").map {
                unsafeBitCast($0, to: SetPropertyStringFn.self)
            }
            let loader = LibMPVLoader(
                handle: handle,
                loadedPath: path,
                clientAPIVersion: version,
                clientAPIVersionFn: verFn,
                createFn: unsafeBitCast(symCreate, to: CreateFn.self),
                initializeFn: unsafeBitCast(symInit, to: InitializeFn.self),
                terminateDestroyFn: unsafeBitCast(symDestroy, to: TerminateDestroyFn.self),
                setPropertyStringFn: propFn
            )
            let availability = LibMPVAvailability(
                available: true,
                loadedPath: path,
                clientAPIVersion: version,
                probedPaths: searchPaths,
                reason: "Loaded dynamically via dlopen"
            )
            return (loader, availability)
        }

        let availability = LibMPVAvailability(
            available: false,
            loadedPath: nil,
            clientAPIVersion: nil,
            probedPaths: searchPaths,
            reason: failures.isEmpty ? "No libmpv paths configured" : failures.joined(separator: "; ")
        )
        return (nil, availability)
    }

    private init(
        handle: UnsafeMutableRawPointer,
        loadedPath: String,
        clientAPIVersion: String,
        clientAPIVersionFn: @escaping ClientAPIVersionFn,
        createFn: @escaping CreateFn,
        initializeFn: @escaping InitializeFn,
        terminateDestroyFn: @escaping TerminateDestroyFn,
        setPropertyStringFn: SetPropertyStringFn?
    ) {
        self.handle = handle
        self.loadedPath = loadedPath
        self.clientAPIVersion = clientAPIVersion
        self.clientAPIVersionFn = clientAPIVersionFn
        self.createFn = createFn
        self.initializeFn = initializeFn
        self.terminateDestroyFn = terminateDestroyFn
        self.setPropertyStringFn = setPropertyStringFn
    }

    deinit {
        dlclose(handle)
    }
}
