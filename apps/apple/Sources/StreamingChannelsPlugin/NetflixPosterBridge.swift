import Foundation
import RatingsCore
import ScenaDesignSystem
import WebKit

public protocol NetflixPosterRatingProviding: Sendable {
    func lookup(id: String, title: String, year: Int?, type: String?) async -> NetflixPosterRating?
    func reset() async
}

extension NetflixPosterRatings: NetflixPosterRatingProviding {}

/// The site cannot invoke the handler or replace the script's globals in this content world.
@MainActor
final class NetflixPosterBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let defaultsKey = "netflixPosterRatingsEnabled"
    static let name = "scenaNetflixPosterRatings"
    static let world = WKContentWorld.world(name: "ScenaNetflixPosterRatings")
    static let source: String? = {
        let resources: Bundle
        if Bundle.main.bundleURL.pathExtension == "app" {
            guard let url = Bundle.main.url(forResource: "Scena_StreamingChannelsPlugin", withExtension: "bundle"),
                  let bundle = Bundle(url: url) else { return nil }
            resources = bundle
        } else {
            resources = .module
        }
        guard let url = resources.url(forResource: "NetflixPosterRatings", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    private let provider: any NetflixPosterRatingProviding
    private let allowed: @MainActor (WKWebView) -> Bool
    private var pending: [UUID: Task<Void, Never>] = [:]

    init(provider: any NetflixPosterRatingProviding, allowed: @escaping @MainActor (WKWebView) -> Bool) {
        self.provider = provider
        self.allowed = allowed
    }

    func install(in controller: WKUserContentController) {
        guard let source = Self.source else { return }
        controller.addScriptMessageHandler(self, contentWorld: Self.world, name: Self.name)
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: Self.world))
    }

    func cancel() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }

    func update(_ view: WKWebView, refresh: Bool = false) {
        guard let url = view.url, Self.isNetflix(url) else { return }
        let script: String
        if !allowed(view) {
            cancel()
            script = "window.__scenaNetflixPosterRatings?.dispose()"
        } else if refresh {
            script = "window.__scenaNetflixPosterRatings?.refresh()"
        } else if let source = Self.source {
            script = source
        } else { return }
        view.evaluateJavaScript(script, in: nil, in: Self.world, completionHandler: nil)
    }

    static func isNetflix(_ url: URL) -> Bool {
        url.scheme == "https" && (url.host == "www.netflix.com" || url.host == "netflix.com")
            && (url.port == nil || url.port == 443)
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        let origin = message.frameInfo.securityOrigin
        guard message.name == Self.name, message.frameInfo.isMainFrame, origin.protocol == "https",
              origin.host == "www.netflix.com" || origin.host == "netflix.com",
              origin.port == 0 || origin.port == 443,
              let view = message.webView, allowed(view), let url = view.url, Self.isNetflix(url),
              url.host == origin.host, !url.path.hasPrefix("/watch/"),
              let body = message.body as? [String: Any], let id = body["id"] as? String,
              let title = body["title"] as? String, pending.count < 6 else {
            replyHandler(NSNull(), nil)
            return
        }
        let token = UUID()
        pending[token] = Task { [weak self, weak view, provider] in
            defer { self?.pending[token] = nil }
            guard let result = await provider.lookup(id: id, title: title,
                                                     year: body["year"] as? Int, type: body["type"] as? String),
                  !Task.isCancelled, let view, self?.allowed(view) == true,
                  let current = view.url, Self.isNetflix(current), current.host == url.host,
                  !current.path.hasPrefix("/watch/") else {
                replyHandler(NSNull(), nil)
                return
            }
            let label = ScenaLocalized.netflixPosterRating(score: result.score, votes: result.votes, verified: result.verified)
            replyHandler(["score": result.score, "votes": result.votes, "verified": result.verified, "label": label], nil)
        }
    }
}
