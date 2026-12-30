import Foundation
@testable import ScenaEngine
import Testing

@Suite("Native Xiaoyuzhou Episode Resolver Tests")
struct XiaoyuzhouResolverTests {
    @Test("Matches valid Xiaoyuzhou episode URLs and skips non-episode URLs")
    func episodeURLMatching() {
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/episode/65abc123_-9")!) == "65abc123_-9")
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://xiaoyuzhoufm.com/episode/ep42/")!) == "ep42")
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/episode/abc?s=share")!) == "abc")

        // Non-episode, insecure, extra path segments, or invalid host/id must return nil.
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/podcast/65abc123")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "http://www.xiaoyuzhoufm.com/episode/65abc123")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/episode/")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://www.xiaoyuzhoufm.com/episode/abc/comments")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://evil.example/episode/65abc123")!) == nil)
        #expect(XiaoyuzhouEpisodeResolver.episodeID(from: URL(string: "https://user:pass@www.xiaoyuzhoufm.com/episode/65abc123")!) == nil)
    }

    @Test("Parses og:audio, og:title, og:image in normal and reversed orders with entity decoding")
    func htmlMetaParsing() throws {
        let pageURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/abc123")!
        let normalHTML = """
        <html><head>
          <meta property="og:title" content="Ep. 12 &amp; &quot;Deep&quot; Dive &#39;Live&#39; &#x2022; Studio" />
          <meta property="og:audio" content="https://media.xyzcdn.net/ep12.m4a?a=1&amp;b=2" />
          <meta property="og:image" content="https://image.xyzcdn.net/cover.jpg?x=1&amp;y=2" />
        </head></html>
        """
        let normal = try XiaoyuzhouEpisodeResolver.parseEpisode(html: normalHTML, pageURL: pageURL, episodeID: "abc123")
        #expect(normal.audioURL.absoluteString == "https://media.xyzcdn.net/ep12.m4a?a=1&b=2")
        #expect(normal.title == "Ep. 12 & \"Deep\" Dive 'Live' \u{2022} Studio")
        #expect(normal.artworkURL?.absoluteString == "https://image.xyzcdn.net/cover.jpg?x=1&y=2")

        let reversedHTML = """
        <html><head>
          <meta content='https://media.xyzcdn.net/ep13.mp3' data-rh='true' property='og:audio'>
          <meta content='Reversed &lt;Title&gt;' property='og:title'>
          <meta content='http://insecure.example/cover.jpg' property='og:image'>
        </head></html>
        """
        let reversed = try XiaoyuzhouEpisodeResolver.parseEpisode(html: reversedHTML, pageURL: pageURL, episodeID: "abc123")
        #expect(reversed.audioURL.absoluteString == "https://media.xyzcdn.net/ep13.mp3")
        #expect(reversed.title == "Reversed <Title>")
        #expect(reversed.artworkURL == nil)
    }

    @Test("Rejects non-HTTPS and missing og:audio values")
    func rejectsInvalidAudioURL() {
        let pageURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/abc123")!

        let httpHTML = #"<meta property="og:audio" content="http://media.xyzcdn.net/ep.m4a">"#
        #expect(throws: XiaoyuzhouResolverError.insecureAudioURL("http://media.xyzcdn.net/ep.m4a")) {
            try XiaoyuzhouEpisodeResolver.parseEpisode(html: httpHTML, pageURL: pageURL, episodeID: "abc123")
        }

        let fileHTML = #"<meta property="og:audio" content="file:///etc/passwd">"#
        #expect(throws: XiaoyuzhouResolverError.insecureAudioURL("file:///etc/passwd")) {
            try XiaoyuzhouEpisodeResolver.parseEpisode(html: fileHTML, pageURL: pageURL, episodeID: "abc123")
        }

        let missingHTML = #"<meta property="og:title" content="No Audio">"#
        #expect(throws: XiaoyuzhouResolverError.missingAudioURL) {
            try XiaoyuzhouEpisodeResolver.parseEpisode(html: missingHTML, pageURL: pageURL, episodeID: "abc123")
        }
    }

    @Test("Resolve skips non-episode URLs and enforces HTTPS redirect, HTTP status, and 1 MB caps")
    func networkGuards() async throws {
        let nonEpisode = URL(string: "https://www.xiaoyuzhoufm.com/podcast/show1")!
        let skipped = try await XiaoyuzhouEpisodeResolver.resolve(nonEpisode)
        #expect(skipped == nil)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubXiaoyuzhouURLProtocol.self]

        // 1. Non-HTTPS redirect rejected
        let redirectURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/redirect1")!
        StubXiaoyuzhouURLProtocol.handlers[redirectURL] = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://insecure.example/episode"]
            )!
            return (resp, Data())
        }
        await #expect(throws: XiaoyuzhouResolverError.insecureRedirect("http://insecure.example/episode")) {
            _ = try await XiaoyuzhouEpisodeResolver.resolve(redirectURL, configuration: config)
        }

        // 2. HTTP >= 400 rejected
        let errorURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/http404")!
        StubXiaoyuzhouURLProtocol.handlers[errorURL] = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data())
        }
        await #expect(throws: XiaoyuzhouResolverError.httpError(404)) {
            _ = try await XiaoyuzhouEpisodeResolver.resolve(errorURL, configuration: config)
        }

        // 3. Body > 1 MB rejected
        let hugeURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/huge1")!
        let hugeBytes = Data(repeating: 0x20, count: XiaoyuzhouEpisodeResolver.maxHTMLBytes + 16)
        StubXiaoyuzhouURLProtocol.handlers[hugeURL] = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, hugeBytes)
        }
        await #expect(throws: XiaoyuzhouResolverError.self) {
            _ = try await XiaoyuzhouEpisodeResolver.resolve(hugeURL, configuration: config)
        }

        // 4. Valid end-to-end resolution
        let okURL = URL(string: "https://www.xiaoyuzhoufm.com/episode/ok1")!
        let body = Data("""
        <meta property="og:title" content="Native Episode" />
        <meta property="og:audio" content="https://media.xyzcdn.net/ok1.m4a" />
        <meta property="og:image" content="https://image.xyzcdn.net/ok1.jpg" />
        """.utf8)
        StubXiaoyuzhouURLProtocol.handlers[okURL] = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!
            return (resp, body)
        }
        let resolved = try #require(try await XiaoyuzhouEpisodeResolver.resolve(okURL, configuration: config))
        #expect(resolved.episodeID == "ok1")
        #expect(resolved.title == "Native Episode")
        #expect(resolved.audioURL.absoluteString == "https://media.xyzcdn.net/ok1.m4a")
        #expect(resolved.artworkURL?.absoluteString == "https://image.xyzcdn.net/ok1.jpg")
    }
}

private final class StubXiaoyuzhouURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handlers: [URL: (URLRequest) -> (HTTPURLResponse, Data)] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let handler = Self.handlers[url] else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let (response, data) = handler(request)
        if response.statusCode == 302,
           let loc = response.value(forHTTPHeaderField: "Location"),
           let target = URL(string: loc) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
