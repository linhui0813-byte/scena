import Foundation

public enum WebChannelCatalog {
    public static let netflixID = "com.scenaplayer.plugin.netflix"
    public static let primeVideoID = "com.scenaplayer.plugin.primevideo"

    public static let netflix = WebChannelDescriptor(
        id: netflixID,
        name: "Netflix",
        systemImage: "film.stack",
        homeURL: "https://www.netflix.com/browse",
        allowedHosts: [
            "netflix.com",
            "nflxvideo.net",
            "nflxext.com",
            "nflximg.net",
            "nflxso.net"
        ],
        authHosts: [
            "netflix.com",
            "help.netflix.com",
            "account.netflix.com"
        ],
        historyPatterns: ["/watch/"],
        recentlyEnjoyed: WebChannelRecentlyEnjoyedConfig(
            mediaKind: .movieOrTV,
            coverAspect: .poster,
            drmProtected: true,
            coverStrategies: [.jsonLD, .ogImage, .catalogEnrich],
            domSelectors: WebChannelDOMSelectors(
                title: ["[data-uia=\"video-title\"] h4", "[data-uia=\"video-title\"]"],
                subtitle: ["[data-uia=\"video-title\"] span"],
                coverImage: []
            ),
            enrichment: .imdb
        )
    )

    public static let primeVideoRegions: [WebChannelRegionPreset] = [
        WebChannelRegionPreset(
            id: "global",
            label: "Global (primevideo.com)",
            homeURL: "https://www.primevideo.com/",
            allowedHosts: ["primevideo.com"]
        ),
        WebChannelRegionPreset(
            id: "us",
            label: "United States (amazon.com)",
            homeURL: "https://www.amazon.com/gp/video",
            allowedHosts: ["amazon.com"]
        ),
        WebChannelRegionPreset(
            id: "jp",
            label: "Japan (amazon.co.jp)",
            homeURL: "https://www.amazon.co.jp/gp/video",
            allowedHosts: ["amazon.co.jp"]
        ),
        WebChannelRegionPreset(
            id: "uk",
            label: "United Kingdom (amazon.co.uk)",
            homeURL: "https://www.amazon.co.uk/gp/video",
            allowedHosts: ["amazon.co.uk"]
        ),
        WebChannelRegionPreset(
            id: "de",
            label: "Germany (amazon.de)",
            homeURL: "https://www.amazon.de/gp/video",
            allowedHosts: ["amazon.de"]
        )
    ]

    public static let primeVideo = WebChannelDescriptor(
        id: primeVideoID,
        name: "Prime Video",
        systemImage: "tv",
        homeURL: "https://www.primevideo.com/",
        allowedHosts: [
            "primevideo.com",
            "amazonvideo.com",
            "media-amazon.com",
            "ssl-images-amazon.com",
            "aiv-cdn.net",
            "aiv-delivery.net"
        ],
        authHosts: [
            "signin.amazon.com",
            "ap.amazon.com",
            "na.account.amazon.com",
            "eu.account.amazon.com",
            "fe.account.amazon.com",
            "signin.amazon.co.jp",
            "ap.amazon.co.jp",
            "signin.amazon.co.uk",
            "ap.amazon.co.uk",
            "signin.amazon.de",
            "ap.amazon.de",
            "signin.amazon.ca",
            "ap.amazon.ca",
            "signin.amazon.com.au",
            "ap.amazon.com.au"
        ],
        regionPresets: primeVideoRegions,
        defaultRegionID: "global",
        historyPatterns: ["/detail/", "/gp/video/detail/"],
        recentlyEnjoyed: WebChannelRecentlyEnjoyedConfig(
            mediaKind: .movieOrTV,
            coverAspect: .poster,
            drmProtected: true,
            coverStrategies: [.jsonLD, .ogImage, .catalogEnrich],
            domSelectors: WebChannelDOMSelectors(
                title: [".atvwebplayersdk-title-text"],
                subtitle: [],
                coverImage: []
            ),
            enrichment: .imdb
        )
    )
}
