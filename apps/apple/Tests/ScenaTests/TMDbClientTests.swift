import Foundation
import os
import RatingsCore
import Testing

private final class StubTMDbURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    private static let requestCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    static func install(_ handler: @escaping Handler) {
        requestCountLock.withLock { $0 = 0 }
        handlerLock.withLock { $0 = handler }
    }

    static var requestCount: Int {
        requestCountLock.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCountLock.withLock { $0 += 1 }
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("TMDbClient & Keychain SecretStore Tests", .serialized)
struct TMDbClientTests {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubTMDbURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("Supports v3 API key query auth, v4 Bearer auth, caching, and credits/external_ids detail fetch")
    func v3V4AuthAndCaching() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-tmdb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let secrets = InMemorySecretStore(initial: ["api-key": "test-v3-key"])
        let client = TMDbClient(appSupportDir: tmp, secretStore: secrets, session: makeSession())

        let searchJSON = """
        {"results":[{"id":27205,"title":"Inception","original_title":"Inception","release_date":"2010-07-16","overview":"Dreams","poster_path":"/p.jpg","backdrop_path":"/b.jpg","vote_average":8.4}]}
        """
        StubTMDbURLProtocol.install { request in
            let urlStr = request.url?.absoluteString ?? ""
            #expect(urlStr.contains("api_key=test-v3-key"))
            #expect(urlStr.contains("language=zh-CN"))
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(searchJSON.utf8))
        }

        let first = try await client.search(query: "Inception", year: 2010, type: .movie, language: .zhCN)
        #expect(first.count == 1)
        #expect(first[0].id == 27205)
        #expect(StubTMDbURLProtocol.requestCount == 1)

        // Second identical search serves from atomic disk cache (no network hit).
        let second = try await client.search(query: "Inception", year: 2010, type: .movie, language: .zhCN)
        #expect(second == first)
        #expect(StubTMDbURLProtocol.requestCount == 1)
        #expect(client.cacheSizeBytes() > 0)

        // Switch to v4 Bearer JWT token & verify Authorization header instead of api_key query item.
        try secrets.set("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ0ZXN0In0.signature", account: "api-key")
        let detailJSON = """
        {"id":27205,"title":"Inception","original_title":"Inception","release_date":"2010-07-16","runtime":148,"overview":"Dreams","genres":[{"name":"Sci-Fi"}],"credits":{"cast":[{"name":"Leonardo DiCaprio","character":"Cobb"}]},"external_ids":{"imdb_id":"tt1375666"},"poster_path":"/p.jpg","backdrop_path":"/b.jpg","vote_average":8.4,"vote_count":35000}
        """
        StubTMDbURLProtocol.install { request in
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer eyJ") == true)
            #expect(!(request.url?.absoluteString.contains("api_key=") ?? false))
            #expect(request.url?.absoluteString.contains("append_to_response=credits,external_ids") == true)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(detailJSON.utf8))
        }
        let detail = try await client.details(id: 27205, type: .movie, language: .enUS)
        #expect(detail.imdbID == "tt1375666")
        #expect(detail.cast.first?.name == "Leonardo DiCaprio")

        try client.purgeCache()
        #expect(client.cacheSizeBytes() == 0)
    }

    @Test("Handles 401 with invalidKey status (0 retries) and 429 Retry-After capped at 10s (1 retry)")
    func status401And429() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scena-tmdb-err-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let secrets = InMemorySecretStore(initial: ["api-key": "bad-key"])
        let recordedSleeps = OSAllocatedUnfairLock<[Double]>(initialState: [])
        let client = TMDbClient(
            appSupportDir: tmp,
            secretStore: secrets,
            session: makeSession(),
            sleepHandler: { seconds in recordedSleeps.withLock { $0.append(seconds) } }
        )

        StubTMDbURLProtocol.install { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"status_code":7}"#.utf8))
        }
        await #expect(throws: TMDbError.invalidKey) {
            _ = try await client.search(query: "Dune", type: .movie, language: .enUS)
        }
        #expect(client.status == .invalidKey)
        #expect(StubTMDbURLProtocol.requestCount == 1)

        // Reset key & simulate 429 with Retry-After: 99 -> capped at 10s, succeeds on retry #1.
        try secrets.set("ok-key", account: "api-key")
        client.resetStatusAfterKeyChange()
        let attempt = OSAllocatedUnfairLock<Int>(initialState: 0)
        StubTMDbURLProtocol.install { request in
            let count = attempt.withLock { n -> Int in
                n += 1
                return n
            }
            if count == 1 {
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: ["Retry-After": "99"]
                )!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"results":[]}"#.utf8))
        }

        let results = try await client.search(query: "RetryMovie", type: .movie, language: .enUS)
        #expect(results.isEmpty)
        #expect(StubTMDbURLProtocol.requestCount == 2)
        #expect(recordedSleeps.withLock { $0 } == [10.0])
    }
}
