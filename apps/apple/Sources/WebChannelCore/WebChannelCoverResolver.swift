import Foundation
import RatingsCore

/// Pure, testable cover URL template, referer, and snapshot-policy resolver for streaming channels.
public enum WebChannelCoverResolver {
    public static let fairPlayDRMCinemaHosts: Set<String> = [
        "netflix.com",
        "primevideo.com",
        "tv.apple.com",
        "disneyplus.com",
        "hulu.com",
        "max.com",
        "hbomax.com",
        "paramountplus.com"
    ]

    private static let captureAllowedCharacters = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "/?#%&"))

    private static func resolveViaCore(
        descriptor: WebChannelDescriptor?,
        url: URL,
        policy: WebChannelCoverRefererPolicy = .none,
        selectedRegionID: String? = nil,
        templates: [WebChannelCoverURLTemplate] = []
    ) -> [String: Any]? {
        guard let bridge = ScenaCoreBridge.shared else { return nil }
        var payload: [String: Any] = [
            "url": url.absoluteString,
            "policy": policy.rawValue
        ]
        if let descriptor,
           let descData = try? JSONEncoder().encode(descriptor),
           let descObj = try? JSONSerialization.jsonObject(with: descData, options: []) as? [String: Any] {
            payload["descriptor"] = descObj
        }
        if let selectedRegionID { payload["selectedRegionID"] = selectedRegionID }
        if !templates.isEmpty {
            payload["templates"] = templates.map { ["urlRegex": $0.urlRegex, "template": $0.template] }
        }
        return try? bridge.dispatch(op: "webchannel.resolve_cover", payload: payload)
    }

    /// Returns `true` for known FairPlay/Widevine DRM cinema hosts where `WKWebView.takeSnapshot`
    /// captures gray checkerboards or solid-black frames instead of video content.
    public static func isKnownDRMHost(_ url: URL) -> Bool {
        if let res = resolveViaCore(descriptor: nil, url: url),
           let isDRM = res["isKnownDRMHost"] as? Bool {
            return isDRM
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return fairPlayDRMCinemaHosts.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    /// Checks whether a live `WKWebView.takeSnapshot` capture is allowed for the descriptor/URL pair.
    /// When `descriptor` is provided, its `resolvedRecentlyEnjoyed` contract is authoritative;
    /// `isKnownDRMHost` is used only as a fallback when `descriptor` is `nil`.
    public static func allowsWebViewSnapshot(for descriptor: WebChannelDescriptor?, url: URL) -> Bool {
        if let res = resolveViaCore(descriptor: descriptor, url: url),
           let allowed = res["allowsWebViewSnapshot"] as? Bool {
            return allowed
        }
        if isKnownDRMHost(url) {
            return false
        }
        guard let descriptor else {
            return true
        }
        let config = descriptor.resolvedRecentlyEnjoyed
        return !config.drmProtected && config.coverStrategies.contains(.snapshot)
    }

    /// Computes the origin `Referer` URL (`scheme://host/`) when `policy == .channelOrigin`.
    public static func refererURL(
        for descriptor: WebChannelDescriptor,
        policy: WebChannelCoverRefererPolicy,
        selectedRegionID: String? = nil
    ) -> URL? {
        guard policy == .channelOrigin else { return nil }
        if let home = descriptor.effectiveHomeURL(selectedRegionID: selectedRegionID),
           let res = resolveViaCore(descriptor: descriptor, url: home, policy: policy, selectedRegionID: selectedRegionID) {
            guard let refStr = res["refererURL"] as? String else { return nil }
            return URL(string: refStr)
        }
        guard let home = descriptor.effectiveHomeURL(selectedRegionID: selectedRegionID),
              var components = URLComponents(url: home, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.path = "/"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Evaluates declarative `coverURLTemplates` in order against an HTTPS `pageURL`.
    /// Captures are percent-encoded safely (stripping `/`, `?`, `#`, `%`, `&`) before expanding `$1`..`$9`.
    public static func resolveTemplateCoverURL(
        for pageURL: URL,
        templates: [WebChannelCoverURLTemplate]
    ) -> URL? {
        guard pageURL.scheme?.lowercased() == "https", !templates.isEmpty else {
            return nil
        }
        if let res = resolveViaCore(descriptor: nil, url: pageURL, templates: templates) {
            guard let tplStr = res["templateCoverURL"] as? String else { return nil }
            return URL(string: tplStr)
        }
        let rawURL = pageURL.absoluteString
        let fullRange = NSRange(rawURL.startIndex..<rawURL.endIndex, in: rawURL)

        for entry in templates {
            let pattern = entry.urlRegex.trimmingCharacters(in: .whitespacesAndNewlines)
            let template = entry.template.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty,
                  pattern.count <= WebChannelDescriptor.maxHistoryRegexLength,
                  !WebChannelDescriptor.hasCatastrophicQuantifier(pattern),
                  template.hasPrefix("https://"),
                  let regex = try? NSRegularExpression(pattern: pattern, options: []),
                  let match = regex.firstMatch(in: rawURL, options: [], range: fullRange) else {
                continue
            }
            let afterScheme = template.dropFirst("https://".count)
            let authority = afterScheme.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard !authority.isEmpty, !authority.contains("$") else {
                continue
            }

            if let expanded = expandTemplate(template, in: rawURL, match: match),
               let validated = WebChannelNavigationPolicy.validatedHTTPSURL(expanded) {
                return validated
            }
        }
        return nil
    }

    private static func expandTemplate(_ template: String, in source: String, match: NSTextCheckingResult) -> String? {
        let chars = Array(template)
        var result = ""
        result.reserveCapacity(template.count + 16)
        var i = 0
        while i < chars.count {
            if chars[i] == "$" {
                guard i + 1 < chars.count else { return nil }
                let digitChar = chars[i + 1]
                guard digitChar >= "1" && digitChar <= "9",
                      let groupIndex = Int(String(digitChar)) else {
                    return nil
                }
                if i + 2 < chars.count && chars[i + 2].isNumber {
                    return nil
                }
                guard groupIndex < match.numberOfRanges else { return nil }
                let range = match.range(at: groupIndex)
                guard range.location != NSNotFound,
                      let swiftRange = Range(range, in: source) else {
                    return nil
                }
                let captured = String(source[swiftRange])
                guard !captured.isEmpty, captured != ".", captured != "..", !captured.contains("..") else {
                    return nil
                }
                guard let encoded = captured.addingPercentEncoding(withAllowedCharacters: captureAllowedCharacters) else {
                    return nil
                }
                result.append(encoded)
                i += 2
                continue
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }
}
