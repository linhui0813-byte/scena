import Foundation
@testable import RatingsCore
@testable import StreamingChannelsPlugin
import Testing
import WebChannelCore
import WebKit

private actor FixturePosters: NetflixPosterRatingProviding {
    private(set) var ids: [String] = []
    func reset() { ids.removeAll() }

    func lookup(id: String, title: String, year: Int?, type: String?) async -> NetflixPosterRating? {
        ids.append(id)
        switch (id, title) {
        case ("123", "Arrival"): return .init(score: 8.1, votes: 825_300, verified: true)
        case ("456", "疑犯追踪"): return .init(score: 8.5, votes: 1_900_000, verified: false)
        default: return nil
        }
    }
}

@MainActor
@Suite("Netflix poster ratings", .serialized)
struct NetflixPosterTests {
    @Test("Metadata is tied to the card ID and distinguishes release year from platform dates")
    func sameTitle() throws {
        let schema = #"""
        <ul><li class="year">2010</li><li>13+</li></ul>
        <script type="application/ld+json">
        {"@type":"Movie","name":"Inception","dateCreated":"2026-01-01","url":"https://www.netflix.com/title/123"}
        </script>
        """#
        let movie = try #require(NetflixPosterMetadata.parse(schema, id: "123"))
        #expect(movie.title == "Inception" && movie.type == "movie" && movie.year == 2010)
        #expect(NetflixPosterMetadata.parse(schema, id: "999") == nil)
        #expect(NetflixPosterMetadata.parse(schema.replacingOccurrences(of: ".com/", with: ".com.example/"), id: "123") == nil)
        let series = schema.replacingOccurrences(of: "Movie", with: "TVSeries")
        #expect(NetflixPosterMetadata.parse(series, id: "123")?.year == nil)
    }

    @Test("Opt-in persists, targets Netflix only, respects Secret mode and survives theme rebuilds")
    func configuration() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let prefs = WebChannelPreferencesStore(fileURL: file)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        func pool() -> WebChannelSessionPool {
            WebChannelSessionPool(preferencesStore: prefs, observeSystemLifecycle: false,
                                  userDefaults: defaults, posterRatings: FixturePosters())
        }
        func blank(_ pool: WebChannelSessionPool, _ id: String) -> WKWebView {
            let channel = WebChannelDescriptor(id: id, name: "Fixture", homeURL: "about:blank", allowedHosts: [])
            pool.state(for: channel).currentURL = URL(string: "about:blank")
            return pool.webView(for: channel)
        }
        let source = try #require(NetflixPosterBridge.source)
        func scripts(_ view: WKWebView) -> [WKUserScript] {
            view.configuration.userContentController.userScripts.filter { $0.source == source }
        }
        let first = pool()
        defer { first.releaseAllSessions() }
        let netflix = blank(first, WebChannelCatalog.netflixID)
        let prime = blank(first, WebChannelCatalog.primeVideoID)
        #expect(!first.netflixPosterRatingsEnabled && scripts(netflix).isEmpty)
        first.netflixPosterRatingsEnabled = true
        first.refreshDarkThemeScripts()
        let installed = scripts(netflix)
        try #require(installed.count == 1)
        #expect(installed[0].isForMainFrameOnly && installed[0].injectionTime == .atDocumentEnd)
        #expect(scripts(prime).isEmpty)
        let next = pool()
        defer { next.releaseAllSessions() }
        #expect(next.netflixPosterRatingsEnabled)
        next.isChannelSecretProvider = { _ in true }
        #expect(scripts(blank(next, WebChannelCatalog.netflixID)).isEmpty)
        first.netflixPosterRatingsEnabled = false
        #expect(scripts(netflix).isEmpty)
        #expect(!pool().netflixPosterRatingsEnabled)
    }

    private func wait(_ view: WKWebView, _ condition: String, at location: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while true {
            let result = try await view.callAsyncJavaScript("""
                const badges = document.querySelectorAll('.scena-netflix-poster-rating');
                const badge = badges[0];
                return Boolean(\(condition));
                """, contentWorld: .page)
            if result as? Bool == true { return }
            try #require(ContinuousClock.now < deadline, "Timed out waiting for \(condition)", sourceLocation: location)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("Isolated WebKit badges follow reused posters, skip distant rows and leave playback alone")
    func liveToggle() async throws {
        let id = UUID()
        let suite = id.uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let prefs = WebChannelPreferencesStore(fileURL: path)
        let resolver = FixturePosters()
        let pool = WebChannelSessionPool(preferencesStore: prefs, observeSystemLifecycle: false,
                                         userDefaults: defaults, posterRatings: resolver)
        defer {
            pool.releaseAllSessions()
            WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: path)
        }
        let channel = WebChannelDescriptor(id: WebChannelCatalog.netflixID, name: "Fixture", homeURL: "about:blank",
                                           allowedHosts: ["netflix.com"], isolatedDataStoreID: id)
        try #require(prefs.setUseIsolatedProfile(true, for: channel.id))
        let view = pool.webView(for: channel)
        view.frame = CGRect(x: 0, y: 0, width: 1024, height: 576)
        let html = """
            <!doctype html><meta charset="UTF-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <style>.boxart-container {width:220px;height:124px}</style>
            <div class="title-card-container"><div class="title-card">
              <a href="/watch/123" aria-label="Arrival"><div class="boxart-container"></div></a>
            </div></div>
            <div class="title-card" style="margin-top:4000px">
              <a href="/watch/999" aria-label="Offscreen"><div class="boxart-container"></div></a>
            </div>
            """
        view.loadHTMLString(html, baseURL: URL(string: "https://www.netflix.com/browse"))
        try await wait(view, "document.readyState === 'complete' && document.querySelector('a')")
        pool.netflixPosterRatingsEnabled = true
        try await wait(view, "badges.length === 1 && badge.dataset.verified === 'true' && badge.textContent.includes('825.3K')")
        #expect(await resolver.ids == ["123"])
        try await wait(view, """
            !window.__scenaNetflixPosterRatings && !window.webkit?.messageHandlers?.scenaNetflixPosterRatings &&
            badge.getAttribute('aria-label').includes('IMDb') && badge.closest('a').pathname === '/watch/123'
            """)
        pool.refreshDarkThemeScripts()
        _ = try await view.callAsyncJavaScript("""
            const a = document.querySelector('a');
            a.href = '/title/456'; a.setAttribute('aria-label', '疑犯追踪');
            """, contentWorld: .page)
        try await wait(view, "badges.length === 1 && badge.dataset.verified === 'false' && badge.textContent.includes('1.9M')")
        #expect(await resolver.ids == ["123", "456"])
        await pool.refreshNetflixPosterRatings()
        try await wait(view, "badge?.textContent.includes('1.9M')")
        try #require(prefs.setSecret(true, for: channel.id))
        pool.releaseSessionIfStoreChanged(for: channel)
        try await wait(view, "badges.length === 0")
        try #require(prefs.setSecret(false, for: channel.id))
        pool.releaseSessionIfStoreChanged(for: channel)
        try await wait(view, "badges.length === 1")
        pool.markChannelInactive(channel.id)
        try await wait(view, "badges.length === 0")
        pool.markChannelActive(channel.id)
        try await wait(view, "badges.length === 1")
        _ = try await view.callAsyncJavaScript("history.pushState({}, '', '/watch/456')", contentWorld: .page)
        try await wait(view, "badges.length === 0")
        _ = try await view.callAsyncJavaScript("history.pushState({}, '', '/browse')", contentWorld: .page)
        try await wait(view, "badges.length === 1")
        pool.netflixPosterRatingsEnabled = false
        try await wait(view, "badges.length === 0")
        pool.netflixPosterRatingsEnabled = true
        try await wait(view, "badges.length === 1")
        _ = try await view.callAsyncJavaScript("""
            document.body.innerHTML = `
                <div data-videoid="123">
                  <div data-uia="standard-card" aria-label="Arrival"><div class="boxart-container"></div></div>
                </div>
                <a href="/browse?jbv=456" aria-label="疑犯追踪" style="display:block;width:220px;height:124px">
                  <img alt="Season 1">
                </a>
                <a href="/browse?jbv=123" aria-label="Arrival">More info</a>`;
            """, contentWorld: .page)
        try await wait(view, "badges.length === 2 && badge.dataset.verified === 'true'")
        _ = try await view.callAsyncJavaScript("document.querySelector('[data-videoid]').dataset.videoid = '987'",
                                              contentWorld: .page)
        try await wait(view, "badges.length === 1 && badge.dataset.verified === 'false'")
    }
}
