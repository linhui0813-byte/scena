import Foundation

final class StreamingFileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let maxBytes: Int64
    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var response: HTTPURLResponse?
    private var bytesReceived: Int64 = 0
    private var overflowError: Error?
    private var finished = false
    private var continuation: CheckedContinuation<(HTTPURLResponse, Int64), Error>?

    init(destinationURL: URL, maxBytes: Int64) {
        self.destinationURL = destinationURL
        self.maxBytes = maxBytes
    }

    func download(request: URLRequest, session: URLSession) async throws -> (HTTPURLResponse, Int64) {
        let delegateSession = URLSession(configuration: session.configuration, delegate: self, delegateQueue: nil)
        defer { delegateSession.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { cont in
            lock.withLock { self.continuation = cont }
            let task = delegateSession.dataTask(with: request)
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finish(with: .failure(RatingsError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > maxBytes {
            lock.withLock { overflowError = RatingsError.compressedTooLarge(http.expectedContentLength) }
            completionHandler(.cancel)
            return
        }
        lock.withLock { self.response = http }
        if http.statusCode == 200 {
            FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
            let handle = try? FileHandle(forWritingTo: destinationURL)
            if handle == nil {
                finish(with: .failure(RatingsError.corruptData("Cannot create temporary download file.")))
                completionHandler(.cancel)
                return
            }
            lock.withLock { self.fileHandle = handle }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow: Error? = lock.withLock {
            guard response?.statusCode == 200 else { return nil }
            bytesReceived += Int64(data.count)
            if bytesReceived > maxBytes {
                overflowError = RatingsError.compressedTooLarge(bytesReceived)
                return overflowError
            }
            do {
                try fileHandle?.write(contentsOf: data)
            } catch {
                overflowError = error
                return error
            }
            return nil
        }
        if overflow != nil {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (handle, resp, total, storedOverflow) = lock.withLock { () -> (FileHandle?, HTTPURLResponse?, Int64, Error?) in
            let h = fileHandle
            fileHandle = nil
            return (h, response, bytesReceived, overflowError)
        }
        try? handle?.close()
        if let storedOverflow {
            finish(with: .failure(storedOverflow))
            return
        }
        if let error {
            finish(with: .failure(error))
            return
        }
        guard let resp else {
            finish(with: .failure(RatingsError.invalidResponse))
            return
        }
        finish(with: .success((resp, total)))
    }

    private func finish(with result: Result<(HTTPURLResponse, Int64), Error>) {
        let cont = lock.withLock { () -> CheckedContinuation<(HTTPURLResponse, Int64), Error>? in
            guard !finished else { return nil }
            finished = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(with: result)
    }
}

enum IMDbRatingsImporter {
    static func buildDatabaseFromGzip(
        gzURL: URL,
        outputSQLiteURL: URL,
        metadata: IMDbRatingsDatabase.BuildMetadata,
        minRowFloor: Int
    ) throws -> Int {
        let bridge: ScenaCoreBridge
        do {
            bridge = try ScenaCoreBridge.requireShared()
        } catch {
            throw RatingsError.sqliteError(error.localizedDescription)
        }
        let formatter = ISO8601DateFormatter()
        var payload: [String: Any] = [
            "gzPath": gzURL.path,
            "outputPath": outputSQLiteURL.path,
            "importedAt": formatter.string(from: metadata.importedAt),
            "minRows": minRowFloor
        ]
        if let runDate = metadata.runDate { payload["runDate"] = runDate }
        if let etag = metadata.etag { payload["etag"] = etag }
        if let lastMod = metadata.lastModified { payload["lastModified"] = lastMod }

        do {
            let data = try bridge.dispatch(op: "ratings_imdb.import_gzip", payload: payload)
            return (data["rowCount"] as? NSNumber)?.intValue ?? 0
        } catch let err as ScenaCoreError {
            throw mapCoreError(err)
        }
    }

    private static func mapCoreError(_ err: ScenaCoreError) -> RatingsError {
        switch err.code {
        case "compressedTooLarge":
            return .compressedTooLarge(Int64(err.message) ?? 0)
        case "inflatedTooLarge":
            return .inflatedTooLarge(Int64(err.message) ?? 0)
        case "lineTooLong":
            return .lineTooLong(Int(err.message) ?? 0)
        case "tooManyRows":
            return .tooManyRows(Int(err.message) ?? 0)
        case "invalidHeader":
            return .invalidHeader(err.message)
        case "corruptData":
            return .corruptData(err.message)
        case "rowFloorNotMet":
            let parts = err.message.split(separator: ":")
            let actual = parts.first.flatMap { Int($0) } ?? 0
            let required = parts.dropFirst().first.flatMap { Int($0) } ?? 0
            return .rowFloorNotMet(actual: actual, required: required)
        case "integrityCheckFailed":
            return .integrityCheckFailed(err.message)
        default:
            return .sqliteError(err.message)
        }
    }
}
