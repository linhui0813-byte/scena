import Foundation

/// Read-only page metadata extractor for `.webChannel` ratings lookup.
/// Extracts up to 8 `<script type="application/ld+json">` blocks (<= 16 KB each),
/// `og:*`, `meta[name="title"]`, `document.title`, `location.href`,
/// `navigator.mediaSession.metadata`, and read-only DOM modal/player fields.
/// Zero DOM mutations, zero injected CSS/HTML, capped at <= 64 KB serialized JSON.
enum WebChannelMediaIdentityJS {
    static let maxPayloadBytes = 64 * 1024
    static let maxBlockBytes = 16 * 1024
    static let maxBlocks = 8

    static func extractionScript() -> String {
        """
        (() => {
            const norm = s => (typeof s === 'string' ? s.replace(/\\s+/g, ' ').trim() : '');
            const utf8Len = s => {
                try { return new TextEncoder().encode(s).length; }
                catch (e) { return s.length * 2; }
            };
            const blocks = [];
            try {
                const nodes = document.querySelectorAll('script[type="application/ld+json"]');
                for (let i = 0; i < nodes.length && blocks.length < \(maxBlocks); i++) {
                    const txt = (nodes[i].textContent || '').trim();
                    if (!txt) continue;
                    if (utf8Len(txt) <= \(maxBlockBytes)) {
                        blocks.push(txt);
                    }
                }
            } catch (e) {}

            const readMeta = selector => {
                try {
                    const el = document.querySelector(selector);
                    return el ? norm(el.getAttribute('content') || '').slice(0, 512) : '';
                } catch (e) { return ''; }
            };

            const readDomTitle = () => {
                const selectors = [
                    '[data-uia="video-title"] h4',
                    '[data-uia="video-title"]',
                    '.previewModal--player-titleTreatment-logo[alt]',
                    '[data-uia="previewModal--player-titleTreatment-logo"]',
                    '.previewModal--wrapper .title-logo[alt]',
                    '.previewModal--section-header strong',
                    'h1[data-uia="title-info-title"]',
                    '[data-automation-id="title"]',
                    'h1'
                ];
                const ignored = new Set([
                    'netflix',
                    'home',
                    'browse',
                    'sign in',
                    'prime video',
                    'amazon prime video'
                ]);
                for (const sel of selectors) {
                    try {
                        const nodes = document.querySelectorAll(sel);
                        for (let i = 0; i < nodes.length && i < 6; i++) {
                            const el = nodes[i];
                            let raw = '';
                            if (el.tagName && el.tagName.toUpperCase() === 'IMG') {
                                raw = el.getAttribute('alt') || '';
                            } else if (sel === '[data-uia="video-title"]') {
                                const heading = el.querySelector && el.querySelector('h4, h3, h2, h1');
                                raw = heading ? (heading.textContent || '') : (el.textContent || '');
                            } else {
                                const nestedImg = el.querySelector && el.querySelector('img[alt]');
                                raw = el.getAttribute('alt')
                                    || (nestedImg ? (nestedImg.getAttribute('alt') || '') : '')
                                    || (el.textContent || '');
                            }
                            const txt = norm(raw).slice(0, 256);
                            if (!txt || ignored.has(txt.toLowerCase())) continue;
                            return txt;
                        }
                    } catch (e) {}
                }
                return '';
            };

            const readDomYear = () => {
                const selectors = [
                    '.previewModal--detailsMetadata .year',
                    '[data-uia="item-year"]',
                    '[data-automation-id="release-year-badge"]'
                ];
                for (const sel of selectors) {
                    try {
                        const nodes = document.querySelectorAll(sel);
                        for (let i = 0; i < nodes.length && i < 6; i++) {
                            const txt = norm(nodes[i].textContent || '');
                            const m = txt.match(/\\b((?:18|19|20)\\d{2})\\b/);
                            if (m) {
                                const year = parseInt(m[1], 10);
                                if (year >= 1888 && year <= 2035) return year;
                            }
                        }
                    } catch (e) {}
                }
                return null;
            };

            const readDomMediaTypeHint = () => {
                const textSelectors = [
                    '.previewModal--detailsMetadata .duration',
                    '[data-uia="item-seasons"]'
                ];
                const tvRe = /(?:seasons?|episodes?|limited series|季|集)/i;
                for (const sel of textSelectors) {
                    try {
                        const nodes = document.querySelectorAll(sel);
                        for (let i = 0; i < nodes.length && i < 8; i++) {
                            if (tvRe.test(norm(nodes[i].textContent || ''))) {
                                return 'tv';
                            }
                        }
                    } catch (e) {}
                }
                const epRe = /\\b(?:S\\d+|E\\d+|Ep\\.)/i;
                try {
                    const spans = document.querySelectorAll('[data-uia="video-title"] span');
                    for (let i = 0; i < spans.length && i < 8; i++) {
                        if (epRe.test(norm(spans[i].textContent || ''))) {
                            return 'tv';
                        }
                    }
                } catch (e) {}
                const exactTvRe = /^(?:\\d+\\s*(?:seasons?|episodes?|季|集)|limited series|miniseries|tv series|tv show)$/i;
                try {
                    const matched = document.querySelectorAll('main, [role="main"], article, [data-uia*="title"], [data-uia*="hero"]');
                    const roots = matched.length > 0 ? matched : (document.body ? [document.body] : []);
                    let inspected = 0;
                    for (let r = 0; r < roots.length && inspected < 80; r++) {
                        const nodes = roots[r].querySelectorAll ? roots[r].querySelectorAll('span, li, p, div') : [];
                        for (let i = 0; i < nodes.length && i < 400 && inspected < 80; i++) {
                            const el = nodes[i];
                            const txt = norm(el.textContent || '');
                            if (!txt || txt.length > 40) continue;
                            let hasLongChild = false;
                            if (el.children) {
                                for (let j = 0; j < el.children.length; j++) {
                                    if (norm(el.children[j].textContent || '').length > 40) {
                                        hasLongChild = true;
                                        break;
                                    }
                                }
                            }
                            if (hasLongChild) continue;
                            inspected++;
                            if (exactTvRe.test(txt)) {
                                return 'tv';
                            }
                        }
                    }
                } catch (e) {}
                return '';
            };

            const readDomWatchProviders = () => {
                const selectors = [
                    '[data-testid*="watch-option"]',
                    'a[aria-label*="Watch on"]',
                    'a[href*="offsite"]'
                ];
                const deniedSubstrings = [
                    'watchlist', 'added by', 'sign in', 'create account',
                    'see all', 'more options', 'add to list', 'episodes', 'trailer'
                ];
                const deniedHref = /(?:watchlist|registration\\/signin|ap\\/signin|\\blogin\\b)/i;
                const ignored = new Set([
                    'watch options', 'more watch options', 'watch now', 'rate'
                ]);
                const classifyOffer = txt => {
                    const lower = txt.toLowerCase();
                    if (/\\bfree\\b|\\bads\\b/.test(lower)) return 'free';
                    if (/\\brent\\b/.test(lower)) return 'rent';
                    if (/\\bbuy\\b|\\bpurchase\\b/.test(lower)) return 'buy';
                    return 'subscription';
                };
                const seen = new Set();
                const out = [];
                for (const sel of selectors) {
                    try {
                        const nodes = document.querySelectorAll(sel);
                        for (let i = 0; i < nodes.length && i < 20 && out.length < 20; i++) {
                            const el = nodes[i];
                            if (el.closest && el.closest('[data-testid*="tm-box-wl"], [data-testid*="watchlist"]')) continue;
                            const anchor = (el.tagName && el.tagName.toUpperCase() === 'A')
                                ? el
                                : (el.querySelector ? el.querySelector('a[href]') : null);
                            const rawHref = anchor ? (anchor.getAttribute('href') || '').trim() : '';
                            if (rawHref && deniedHref.test(rawHref)) continue;
                            const img = el.querySelector ? el.querySelector('img[alt]') : null;
                            const aria = norm(el.getAttribute('aria-label') || (anchor ? anchor.getAttribute('aria-label') : '') || '');
                            const strippedAria = aria.replace(/^watch on\\s+/i, '').trim();
                            const rawText = (el.textContent || '');
                            const candidate = ((img && img.getAttribute('alt')) || strippedAria || rawText);
                            if (/[\\r\\n]/.test(candidate)) continue;
                            let name = norm(candidate).replace(/^(watch on|stream on|rent on|buy on)\\s+/i, '').trim();
                            const lowerName = name.toLowerCase();
                            if (!name || name.length > 48 || ignored.has(lowerName)) continue;
                            if (deniedSubstrings.some(s => lowerName.includes(s)) || /\\brate\\b/.test(lowerName)) continue;
                            const offer = classifyOffer(aria + ' ' + norm(rawText));
                            const href = rawHref.slice(0, 512);
                            const key = lowerName + '|' + offer;
                            if (seen.has(key)) continue;
                            seen.add(key);
                            out.push({ name, offer, href });
                        }
                    } catch (e) {}
                }
                return out;
            };

            const ms = navigator.mediaSession && navigator.mediaSession.metadata;
            const payload = {
                jsonLDBlocks: blocks,
                ogTitle: readMeta('meta[property="og:title"]'),
                ogType: readMeta('meta[property="og:type"]'),
                ogImage: readMeta('meta[property="og:image"]'),
                metaTitle: readMeta('meta[name="title"]'),
                documentTitle: norm(document.title || '').slice(0, 512),
                href: norm(location.href || '').slice(0, 2048),
                mediaSessionTitle: ms ? norm(ms.title || '').slice(0, 256) : '',
                mediaSessionArtist: ms ? norm(ms.artist || '').slice(0, 256) : '',
                domTitle: readDomTitle(),
                domYear: readDomYear(),
                domMediaTypeHint: readDomMediaTypeHint(),
                domWatchProviders: readDomWatchProviders()
            };

            let encoded = JSON.stringify(payload);
            while (utf8Len(encoded) > \(maxPayloadBytes) && payload.jsonLDBlocks.length > 0) {
                payload.jsonLDBlocks.pop();
                encoded = JSON.stringify(payload);
            }
            if (utf8Len(encoded) > \(maxPayloadBytes)) {
                payload.domWatchProviders = [];
                encoded = JSON.stringify(payload);
            }
            if (utf8Len(encoded) > \(maxPayloadBytes)) {
                return JSON.stringify({
                    jsonLDBlocks: [],
                    ogTitle: payload.ogTitle.slice(0, 256),
                    ogType: payload.ogType.slice(0, 64),
                    ogImage: '',
                    metaTitle: payload.metaTitle.slice(0, 256),
                    documentTitle: payload.documentTitle.slice(0, 256),
                    href: payload.href.slice(0, 1024),
                    mediaSessionTitle: '',
                    mediaSessionArtist: '',
                    domTitle: payload.domTitle.slice(0, 256),
                    domYear: payload.domYear,
                    domMediaTypeHint: payload.domMediaTypeHint,
                    domWatchProviders: []
                });
            }
            return encoded;
        })();
        """
    }
}
