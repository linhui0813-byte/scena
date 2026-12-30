#!/usr/bin/env python3
import json
import re
import subprocess
import unittest
from pathlib import Path
from urllib.parse import urlparse

REPO_ROOT = Path(__file__).resolve().parent.parent
CHANNELS_DIR = REPO_ROOT / "channels"

EXPECTED_SLUGS = {
    "youtube",
    "spotify",
    "appletv",
    "disneyplus",
    "max",
    "hulu",
    "paramountplus",
    "crunchyroll",
    "twitch",
    "mini4k",
    "imdb",
    "bilibili",
    "iqiyi",
    "tencent-video",
    "youku",
    "mgtv",
    "douyin",
    "migu",
    "xigua",
    "apple-music",
    "apple-podcasts",
    "audible",
    "netease-music",
    "qq-music",
    "soundcloud",
    "ximalaya",
    "youtube-music",
    "weread",
    "kindle",
}

REVERSE_DNS_RE = re.compile(r"^[a-z0-9-]+(\.[a-z0-9-]+){2,}$")
SEMVER_RE = re.compile(r"^\d+\.\d+\.\d+$")
SF_SYMBOL_RE = re.compile(r"^[A-Za-z0-9]+(\.[A-Za-z0-9]+)*$")
HOST_LABEL_RE = re.compile(r"^[a-z0-9-]+(\.[a-z0-9-]+)+$")

VALID_MEDIA_KINDS = {"movie_or_tv", "video", "music", "podcast", "audiobook", "book"}
VALID_COVER_ASPECTS = {"landscape", "poster", "square"}
VALID_COVER_STRATEGIES = {
    "mediaSession",
    "urlTemplate",
    "jsonLD",
    "ogImage",
    "domSelector",
    "catalogEnrich",
    "snapshot",
}
VALID_REFERER_POLICIES = {"none", "channelOrigin"}
VALID_ENRICHMENTS = {"imdb", "book", "none"}
PLACEHOLDER_RE = re.compile(r"\$([^1-9]|[1-9][0-9]|$)")


def has_catastrophic_quantifier(pattern: str) -> bool:
    i = 0
    in_char_class = False
    group_has_quantifier: list[bool] = []
    n = len(pattern)

    def parse_quantifier(start: int) -> tuple[bool, int]:
        if start >= n:
            return (False, start)
        ch = pattern[start]
        if ch in "+*":
            return (True, start + 1)
        if ch == "{":
            j = start + 1
            min_s = ""
            max_s = ""
            saw_comma = False
            while j < n and pattern[j] != "}":
                c = pattern[j]
                if c == "," and not saw_comma:
                    saw_comma = True
                elif c.isdigit():
                    if saw_comma:
                        max_s += c
                    else:
                        min_s += c
                else:
                    return (False, start)
                j += 1
            if j >= n or pattern[j] != "}" or not min_s:
                return (False, start)
            if saw_comma:
                return (True if not max_s else int(max_s) >= 2, j + 1)
            return (int(min_s) >= 2, j + 1)
        return (False, start)

    while i < n:
        ch = pattern[i]
        if ch == "\\":
            i += 2
            continue
        if in_char_class:
            if ch == "]":
                in_char_class = False
            i += 1
            continue
        if ch == "[":
            in_char_class = True
            i += 1
            continue
        if ch == "(":
            group_has_quantifier.append(False)
            i += 1
            continue
        if ch == ")":
            inner_q = group_has_quantifier.pop() if group_has_quantifier else False
            is_rep, next_i = parse_quantifier(i + 1)
            if is_rep:
                if inner_q:
                    return True
                if group_has_quantifier:
                    group_has_quantifier[-1] = True
                i = next_i
                continue
            if inner_q and group_has_quantifier:
                group_has_quantifier[-1] = True
            i += 1
            continue
        is_rep, next_i = parse_quantifier(i)
        if is_rep:
            if group_has_quantifier:
                group_has_quantifier[-1] = True
            i = next_i
            continue
        i += 1
    return False


def validate_host_pattern(raw: object) -> str | None:
    if not isinstance(raw, str):
        return None
    trimmed = raw.strip().lower()
    if not trimmed:
        return None
    if any(ch.isspace() for ch in trimmed):
        return None
    if "://" in trimmed or "/" in trimmed or ":" in trimmed or "?" in trimmed or "#" in trimmed:
        return None
    if trimmed.startswith("*."):
        trimmed = trimmed[2:]
    if "*" in trimmed:
        return None
    if not HOST_LABEL_RE.match(trimmed):
        return None
    return trimmed


class StreamingManifestTests(unittest.TestCase):
    def test_expected_channel_count_and_slugs(self) -> None:
        dirs = {p.name for p in CHANNELS_DIR.iterdir() if p.is_dir()}
        self.assertEqual(dirs, EXPECTED_SLUGS)
        self.assertEqual(len(dirs), len(EXPECTED_SLUGS))

    def test_install_script_slug_parity_and_help_expansion(self) -> None:
        install_sh = REPO_ROOT / "scripts" / "install.sh"
        text = install_sh.read_text(encoding="utf-8")
        collected: list[str] = []
        for var in ("INTL_SLUGS", "CN_SLUGS", "AUDIO_SLUGS", "READING_SLUGS"):
            match = re.search(rf"{var}=\(([^)]+)\)", text, re.MULTILINE)
            self.assertIsNotNone(match, f"Missing {var} array in install.sh")
            collected.extend(match.group(1).split())
        self.assertEqual(len(collected), len(set(collected)), "Duplicate slugs in install.sh")
        self.assertEqual(set(collected), EXPECTED_SLUGS)

        help_proc = subprocess.run(
            ["bash", str(install_sh), "--help"],
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertNotIn("${#", help_proc.stdout)
        self.assertIn(f"all {len(EXPECTED_SLUGS)} listed channels", help_proc.stdout)

    def test_all_manifests_comply_with_webchannel_spec(self) -> None:
        seen_ids: set[str] = set()

        for slug in sorted(EXPECTED_SLUGS):
            manifest_path = CHANNELS_DIR / slug / "plugin.json"
            self.assertTrue(manifest_path.is_file(), f"Missing {manifest_path}")

            data = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertIsInstance(data, dict)

            plugin_id = data.get("id")
            self.assertIsInstance(plugin_id, str)
            self.assertRegex(plugin_id, REVERSE_DNS_RE, f"Invalid reverse-DNS id in {slug}")
            self.assertNotIn(plugin_id, seen_ids, f"Duplicate plugin id {plugin_id}")
            seen_ids.add(plugin_id)

            name = data.get("name")
            self.assertIsInstance(name, str)
            self.assertTrue(name.strip(), f"Empty name in {slug}")

            version = data.get("version")
            self.assertIsInstance(version, str)
            self.assertRegex(version, SEMVER_RE, f"Invalid semver in {slug}")
            self.assertEqual(version, "1.0.0")

            summary = data.get("summary")
            self.assertIsInstance(summary, str)
            self.assertTrue(summary.strip(), f"Empty summary in {slug}")

            author = data.get("author")
            self.assertEqual(author, "Scena Community")

            capabilities = data.get("capabilities")
            self.assertIsInstance(capabilities, list)
            self.assertIn("webChannel", capabilities)

            permissions = data.get("permissions")
            self.assertEqual(permissions, ["network.outbound"])

            wc = data.get("webChannel")
            self.assertIsInstance(wc, dict, f"Missing webChannel object in {slug}")

            system_image = wc.get("systemImage")
            self.assertIsInstance(system_image, str)
            self.assertRegex(system_image, SF_SYMBOL_RE, f"Invalid systemImage in {slug}")

            home_url = wc.get("homeURL")
            self.assertIsInstance(home_url, str)
            parsed = urlparse(home_url)
            self.assertEqual(parsed.scheme, "https", f"homeURL must be https:// in {slug}")
            self.assertTrue(parsed.netloc and "." in parsed.netloc, f"Invalid homeURL host in {slug}")

            allowed_hosts = wc.get("allowedHosts")
            self.assertIsInstance(allowed_hosts, list)
            self.assertGreater(len(allowed_hosts), 0, f"Empty allowedHosts in {slug}")
            for host in allowed_hosts:
                self.assertIsNotNone(
                    validate_host_pattern(host),
                    f"Invalid allowedHosts entry {host!r} in {slug}",
                )

            auth_hosts = wc.get("authHosts")
            self.assertIsInstance(auth_hosts, list)
            self.assertGreater(len(auth_hosts), 0, f"Empty authHosts in {slug}")
            for host in auth_hosts:
                self.assertIsNotNone(
                    validate_host_pattern(host),
                    f"Invalid authHosts entry {host!r} in {slug}",
                )

            history_patterns = wc.get("historyPatterns")
            self.assertIsInstance(history_patterns, list)
            self.assertGreater(len(history_patterns), 0, f"Empty historyPatterns in {slug}")
            self.assertLessEqual(len(history_patterns), 16, f"Too many historyPatterns in {slug}")
            for pattern in history_patterns:
                self.assertIsInstance(pattern, str)
                trimmed = pattern.strip()
                self.assertTrue(trimmed, f"Empty historyPattern in {slug}")
                self.assertLessEqual(len(trimmed), 256, f"Pattern too long in {slug}")
                if trimmed.startswith("/"):
                    self.assertNotIn("..", trimmed, f"'..' not allowed in path prefix in {slug}")
                    self.assertFalse(
                        any(ch.isspace() for ch in trimmed),
                        f"Whitespace not allowed in path prefix in {slug}",
                    )
                else:
                    self.assertLessEqual(len(trimmed), 200, f"Regex exceeds 200 chars in {slug}")
                    try:
                        re.compile(trimmed, re.IGNORECASE)
                    except re.error as exc:
                        self.fail(f"Invalid regex {trimmed!r} in {slug}: {exc}")

            self._validate_recently_enjoyed(slug, wc)
            self._validate_dark_theme(slug, wc)

            icon_path = CHANNELS_DIR / slug / "icon.svg"
            self.assertTrue(icon_path.is_file(), f"Missing icon.svg in {slug}")

    def _validate_dark_theme(self, slug: str, wc: dict) -> None:
        dark = wc.get("darkTheme")
        if dark is None:
            return
        self.assertIsInstance(dark, dict, f"darkTheme must be object in {slug}")
        scheme = dark.get("colorScheme")
        if scheme is not None:
            self.assertIn(scheme, {"dark", "auto"}, f"Invalid darkTheme.colorScheme in {slug}")
        cookies = dark.get("cookies", [])
        self.assertIsInstance(cookies, list, f"darkTheme.cookies must be list in {slug}")
        self.assertLessEqual(len(cookies), 4, f"Too many darkTheme.cookies in {slug}")
        for entry in cookies:
            self.assertIsInstance(entry, dict)
            self.assertRegex(entry.get("name", ""), r"^[A-Za-z0-9_.-]{1,64}$")
            self.assertRegex(entry.get("value", ""), r"^[A-Za-z0-9_=&:.-]{1,128}$")
            sep = entry.get("mergeSeparator")
            if sep is not None:
                self.assertIsInstance(sep, str)
                self.assertLessEqual(len(sep), 2)
                self.assertNotIn(";", sep)
            skips = entry.get("skipIfContains", [])
            self.assertIsInstance(skips, list)
            for token in skips:
                self.assertIsInstance(token, str)
                self.assertTrue(token.strip())
        storage = dark.get("localStorage", {})
        self.assertIsInstance(storage, dict, f"darkTheme.localStorage must be object in {slug}")
        self.assertLessEqual(len(storage), 4, f"Too many darkTheme.localStorage entries in {slug}")
        for k, v in storage.items():
            self.assertIsInstance(k, str)
            self.assertIsInstance(v, str)
            self.assertTrue(k.strip())
            self.assertLessEqual(len(k), 128)
            self.assertLessEqual(len(v), 128)

    def _validate_recently_enjoyed(self, slug: str, wc: dict) -> None:
        re_cfg = wc.get("recentlyEnjoyed")
        self.assertIsInstance(re_cfg, dict, f"Missing recentlyEnjoyed contract in {slug}")

        for req in ("mediaKind", "coverAspect", "drmProtected", "coverStrategies"):
            self.assertIn(req, re_cfg, f"Missing recentlyEnjoyed.{req} in {slug}")

        self.assertIn(re_cfg["mediaKind"], VALID_MEDIA_KINDS, f"Invalid mediaKind in {slug}")
        self.assertIn(re_cfg["coverAspect"], VALID_COVER_ASPECTS, f"Invalid coverAspect in {slug}")
        self.assertIsInstance(re_cfg["drmProtected"], bool, f"drmProtected must be bool in {slug}")

        strategies = re_cfg["coverStrategies"]
        self.assertIsInstance(strategies, list, f"coverStrategies must be list in {slug}")
        self.assertGreater(len(strategies), 0, f"Empty coverStrategies in {slug}")
        self.assertLessEqual(len(strategies), 8, f"Too many coverStrategies in {slug}")
        self.assertEqual(len(strategies), len(set(strategies)), f"Duplicate coverStrategies in {slug}")
        for strat in strategies:
            self.assertIn(strat, VALID_COVER_STRATEGIES, f"Invalid coverStrategy {strat!r} in {slug}")

        if re_cfg["drmProtected"]:
            self.assertNotIn(
                "snapshot",
                strategies,
                f"DRM-protected channel {slug} must not include snapshot strategy",
            )

        if "refererPolicy" in re_cfg:
            self.assertIn(re_cfg["refererPolicy"], VALID_REFERER_POLICIES, f"Invalid refererPolicy in {slug}")
        if "enrichment" in re_cfg:
            self.assertIn(re_cfg["enrichment"], VALID_ENRICHMENTS, f"Invalid enrichment in {slug}")
        if "carryCoverAcrossRoutes" in re_cfg:
            self.assertIsInstance(re_cfg["carryCoverAcrossRoutes"], bool, f"carryCoverAcrossRoutes must be bool in {slug}")

        templates = re_cfg.get("coverURLTemplates", [])
        self.assertIsInstance(templates, list, f"coverURLTemplates must be list in {slug}")
        self.assertLessEqual(len(templates), 4, f"Too many coverURLTemplates in {slug}")
        for tpl in templates:
            self.assertIsInstance(tpl, dict, f"coverURLTemplate entry must be object in {slug}")
            regex_raw = tpl.get("urlRegex")
            template_raw = tpl.get("template")
            self.assertIsInstance(regex_raw, str)
            self.assertTrue(regex_raw.strip(), f"Empty urlRegex in {slug}")
            self.assertLessEqual(len(regex_raw), 200, f"urlRegex exceeds 200 chars in {slug}")
            self.assertFalse(has_catastrophic_quantifier(regex_raw), f"Unsafe nested quantifier in {slug}: {regex_raw}")
            try:
                re.compile(regex_raw)
            except re.error as exc:
                self.fail(f"Invalid coverURLTemplates.urlRegex in {slug}: {exc}")

            self.assertIsInstance(template_raw, str)
            self.assertTrue(template_raw.startswith("https://"), f"template must start with https:// in {slug}")
            self.assertIsNone(PLACEHOLDER_RE.search(template_raw), f"Invalid placeholder in {slug}: {template_raw}")
            authority = template_raw[len("https://"):].split("/", 1)[0]
            self.assertTrue(authority and "$" not in authority, f"Invalid template host in {slug}: {template_raw}")
            dummy = re.sub(r"\$[1-9]", "TOKEN12345", template_raw)
            parsed = urlparse(dummy)
            self.assertEqual(parsed.scheme, "https", f"Invalid template URL scheme in {slug}")
            self.assertTrue(parsed.netloc and "." in parsed.netloc, f"Invalid template host in {slug}")

        dom = re_cfg.get("domSelectors", {})
        self.assertIsInstance(dom, dict, f"domSelectors must be object in {slug}")
        for key in ("title", "subtitle", "coverImage"):
            items = dom.get(key, [])
            self.assertIsInstance(items, list, f"domSelectors.{key} must be list in {slug}")
            self.assertLessEqual(len(items), 8, f"domSelectors.{key} exceeds 8 entries in {slug}")
            for sel in items:
                self.assertIsInstance(sel, str)
                trimmed = sel.strip()
                self.assertTrue(trimmed, f"Empty selector in {slug}.domSelectors.{key}")
                self.assertLessEqual(len(trimmed), 160, f"Selector too long in {slug}.domSelectors.{key}")
                self.assertFalse(any(ord(ch) < 32 or ord(ch) == 127 for ch in trimmed), f"Control char in selector in {slug}")

        if "domSelector" in strategies:
            cover_selectors = dom.get("coverImage")
            self.assertIsInstance(
                cover_selectors,
                list,
                f"{slug} uses 'domSelector' coverStrategy but domSelectors.coverImage is not a list",
            )
            self.assertTrue(
                len(cover_selectors) > 0 and all(isinstance(sel, str) and sel.strip() for sel in cover_selectors),
                f"{slug} uses 'domSelector' coverStrategy but domSelectors.coverImage is empty",
            )

    def test_no_multi_tenant_cdn_or_broad_parent_apexes(self) -> None:
        forbidden_cdns = {
            "cloudfront.net",
            "akamaized.net",
            "myqcloud.com",
            "amazonaws.com",
            "fastly.net",
            "akamaihd.net",
        }
        narrowed_parents = {
            "imdb": {"amazon.com"},
            "audible": {"amazon.com", "amazon.co.jp", "amazon.co.uk", "amazon.de"},
            "kindle": {"amazon.com", "amazon.co.jp", "amazon.co.uk", "amazon.de"},
            "apple-music": {"apple.com"},
            "apple-podcasts": {"apple.com"},
            "appletv": {"apple.com"},
            "qq-music": {"qq.com"},
            "tencent-video": {"qq.com"},
            "weread": {"qq.com"},
            "youtube-music": {"youtube.com"},
        }
        for slug in sorted(EXPECTED_SLUGS):
            data = json.loads((CHANNELS_DIR / slug / "plugin.json").read_text(encoding="utf-8"))
            wc = data["webChannel"]
            all_allowed = list(wc.get("allowedHosts", []))
            for preset in wc.get("regionPresets", []):
                all_allowed.extend(preset.get("allowedHosts", []))
            for host in all_allowed:
                norm = validate_host_pattern(host)
                self.assertNotIn(norm, forbidden_cdns, f"Public CDN apex {norm!r} forbidden in {slug}")
                for banned in narrowed_parents.get(slug, set()):
                    self.assertNotEqual(norm, banned, f"Overly broad apex {banned!r} still in {slug}.allowedHosts")

    def test_required_auth_hosts_and_crunchyroll_drm(self) -> None:
        required_auth = {
            "hulu": {"registerdisney.go.com"},
            "audible": {"signin.amazon.ca", "ap.amazon.ca", "signin.amazon.com.au", "ap.amazon.com.au"},
            "kindle": {"signin.amazon.ca", "ap.amazon.ca", "signin.amazon.com.au", "ap.amazon.com.au"},
            "youku": {"auth.alipay.com", "login.taobao.com", "open.weixin.qq.com", "graph.qq.com"},
            "migu": {"cmpassport.com", "open.weixin.qq.com", "graph.qq.com"},
            "bilibili": {"open.weixin.qq.com", "graph.qq.com"},
            "iqiyi": {"open.weixin.qq.com", "graph.qq.com"},
            "mgtv": {"open.weixin.qq.com", "graph.qq.com"},
            "netease-music": {"reg.163.com", "open.weixin.qq.com", "graph.qq.com"},
            "ximalaya": {"open.weixin.qq.com", "graph.qq.com"},
            "douyin": {"sso.douyin.com", "open.weixin.qq.com", "graph.qq.com"},
            "xigua": {"sso.douyin.com", "open.weixin.qq.com", "graph.qq.com"},
            "max": {"auth.hbomax.com", "auth.wbd.com"},
            "crunchyroll": {"id.sonyentertainmentnetwork.com", "auth.api.sonyentertainmentnetwork.com"},
            "paramountplus": {"id.paramount.com"},
        }
        for slug, expected in required_auth.items():
            data = json.loads((CHANNELS_DIR / slug / "plugin.json").read_text(encoding="utf-8"))
            auth_hosts = set(data["webChannel"]["authHosts"])
            for host in expected:
                self.assertIn(host, auth_hosts, f"Missing authHost {host!r} in {slug}")

        # Ensure overly broad retail/media apexes never sneak back into authHosts.
        forbidden_auth = {
            "hulu": {"go.com"},
            "imdb": {"amazon.com", "www.amazon.com"},
            "audible": {
                "amazon.com", "www.amazon.com", "amazon.co.jp", "www.amazon.co.jp",
                "amazon.co.uk", "www.amazon.co.uk", "amazon.de", "www.amazon.de",
                "amazon.ca", "www.amazon.ca", "amazon.com.au", "www.amazon.com.au",
            },
            "kindle": {
                "amazon.com", "www.amazon.com", "amazon.co.jp", "www.amazon.co.jp",
                "amazon.co.uk", "www.amazon.co.uk", "amazon.de", "www.amazon.de",
                "amazon.ca", "www.amazon.ca", "amazon.com.au", "www.amazon.com.au",
            },
        }
        for slug, banned_hosts in forbidden_auth.items():
            data = json.loads((CHANNELS_DIR / slug / "plugin.json").read_text(encoding="utf-8"))
            auth_hosts = set(data["webChannel"]["authHosts"])
            for host in banned_hosts:
                self.assertNotIn(host, auth_hosts, f"Overly broad authHost {host!r} still in {slug}")

        crunchy = json.loads((CHANNELS_DIR / "crunchyroll" / "plugin.json").read_text(encoding="utf-8"))
        crunchy_re = crunchy["webChannel"]["recentlyEnjoyed"]
        self.assertTrue(crunchy_re["drmProtected"])
        self.assertNotIn("snapshot", crunchy_re["coverStrategies"])

    def test_history_patterns_avoid_lookarounds_and_match_routes(self) -> None:
        """Checks patterns with Python re.search and rejects lookaround syntax (not full Rust regex compilation)."""
        lookaround_re = re.compile(r"\(\?(?:=|!|<=|<!)")
        twitch_non_channel = {
            "directory", "downloads", "jobs", "products", "search", "settings", "subscriptions",
            "inventory", "drops", "wallet", "turbo", "videos", "popout", "friends", "messages",
            "following", "browse", "login", "signup", "terms", "privacy", "security", "store",
            "teams", "moderator", "dashboard", "creatorcamp", "clip", "clips", "about", "press",
            "blog", "help", "support", "safety", "cookies", "payments", "prime",
        }
        soundcloud_non_content = {
            "discover", "you", "search", "settings", "pages", "charts", "stations", "upload", "stream",
            "feed", "messages", "notifications", "pro", "people", "tags", "popular", "jobs",
            "mobile", "apps", "terms-of-use", "imprint",
        }

        def matches(slug: str, raw_url: str) -> bool:
            data = json.loads((CHANNELS_DIR / slug / "plugin.json").read_text(encoding="utf-8"))
            patterns = data["webChannel"]["historyPatterns"]
            parsed = urlparse(raw_url)
            host = (parsed.hostname or "").lower()
            path = parsed.path or "/"
            query = parsed.query
            if path == "/" and parsed.fragment.startswith("/"):
                if "?" in parsed.fragment:
                    path, query = parsed.fragment.split("?", 1)
                else:
                    path, query = parsed.fragment, ""
            parts = [p for p in path.lower().strip("/").split("/") if p]
            if slug == "twitch" and host != "clips.twitch.tv" and len(parts) == 1 and parts[0] in twitch_non_channel:
                return False
            if slug == "soundcloud" and parts and parts[0] in soundcloud_non_content:
                return False
            lower_path = path.lower()
            target = f"{path}?{query}" if query else path
            for pat in patterns:
                if pat.startswith("/"):
                    lp = pat.lower()
                    ends_delim = lp.endswith(("/", "_", "-"))
                    start = 0
                    while True:
                        idx = lower_path.find(lp, start)
                        if idx == -1:
                            break
                        if ends_delim:
                            return True
                        end = idx + len(lp)
                        if end >= len(lower_path) or lower_path[end] in "/?#&":
                            return True
                        if lp == "/title/tt" and lower_path[end].isdigit():
                            return True
                        start = idx + 1
                else:
                    self.assertIsNone(
                        lookaround_re.search(pat),
                        f"Lookaround syntax rejected (unsupported by Rust regex) in {slug}: {pat!r}",
                    )
                    self.assertFalse(has_catastrophic_quantifier(pat), f"Unsafe quantifier in {slug}: {pat!r}")
                    if re.search(pat, target, re.IGNORECASE):
                        return True
            return False

        for slug in sorted(EXPECTED_SLUGS):
            data = json.loads((CHANNELS_DIR / slug / "plugin.json").read_text(encoding="utf-8"))
            for pat in data["webChannel"]["historyPatterns"]:
                if not pat.startswith("/"):
                    self.assertIsNone(lookaround_re.search(pat), f"Lookaround in {slug}: {pat!r}")

        positive_cases = [
            ("apple-music", "https://music.apple.com/us/album/midnights/1649434004?i=1649434008"),
            ("apple-podcasts", "https://podcasts.apple.com/us/podcast/acquired/id1050462261?i=100001"),
            ("appletv", "https://tv.apple.com/us/show/severance/umc.cmc.1srk2goyh2q2zdxcx605w8vtx"),
            ("qq-music", "https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV"),
            ("netease-music", "https://music.163.com/#/song?id=186016"),
            ("netease-music", "https://music.163.com/#/playlist?id=3778678"),
            ("netease-music", "https://music.163.com/#/album/?id=32311"),
            ("audible", "https://www.audible.com/webplayer?asin=B002V5D7RU"),
            ("youtube-music", "https://music.youtube.com/playlist?list=PL12345_abc"),
            ("disneyplus", "https://www.disneyplus.com/en-gb/play/12345678-abcd"),
            ("crunchyroll", "https://www.crunchyroll.com/es/watch/G6NQ5DWZ6/episode-1"),
            ("twitch", "https://www.twitch.tv/videos/123456789"),
            ("twitch", "https://www.twitch.tv/shroud/clip/PrettyClip"),
            ("twitch", "https://www.twitch.tv/shroud"),
            ("soundcloud", "https://soundcloud.com/artist/sets/album"),
            ("soundcloud", "https://soundcloud.com/artist/track-name"),
            ("soundcloud", "https://soundcloud.com/tracks/12345"),
            ("douyin", "https://www.douyin.com/video/7123456789"),
            ("douyin", "https://www.douyin.com/note/7123456789"),
            ("douyin", "https://live.douyin.com/12345678"),
        ]
        for slug, url in positive_cases:
            self.assertTrue(matches(slug, url), f"Expected {slug} to match {url}")

        negative_cases = [
            ("disneyplus", "https://www.disneyplus.com/display/123"),
            ("apple-music", "https://music.apple.com/us/myalbum/123"),
            ("crunchyroll", "https://www.crunchyroll.com/es/watching/123"),
            ("imdb", "https://www.imdb.com/de/title/ttfoo/"),
            ("twitch", "https://www.twitch.tv/directory"),
            ("twitch", "https://www.twitch.tv/search"),
            ("twitch", "https://www.twitch.tv/settings"),
            ("soundcloud", "https://soundcloud.com/discover/sets"),
            ("soundcloud", "https://soundcloud.com/you/likes"),
            ("soundcloud", "https://soundcloud.com/you/sets"),
            ("soundcloud", "https://soundcloud.com/search/sounds"),
        ]
        for slug, url in negative_cases:
            self.assertFalse(matches(slug, url), f"Expected {slug} NOT to match {url}")

    def test_install_script_multi_slug_uninstall_and_support_dir_override(self) -> None:
        import os
        import tempfile

        install_sh = REPO_ROOT / "scripts" / "install.sh"
        with tempfile.TemporaryDirectory() as tmp:
            support_dir = Path(tmp) / "Scena Support"
            env = dict(os.environ)
            env["SCENA_SUPPORT_DIR"] = str(support_dir)
            subprocess.run(["bash", str(install_sh), "youtube", "bilibili", "hulu"], check=True, env=env, capture_output=True)
            plugins = support_dir / "Plugins"
            self.assertTrue((plugins / "youtube" / "plugin.json").is_file())
            self.assertTrue((plugins / "bilibili" / "plugin.json").is_file())
            self.assertTrue((plugins / "hulu" / "plugin.json").is_file())

            # Mixing positional install slug with --uninstall MUST fail loudly and remove nothing.
            conflict = subprocess.run(
                ["bash", str(install_sh), "youtube", "--uninstall", "hulu"],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(conflict.returncode, 0)
            self.assertTrue((plugins / "youtube" / "plugin.json").is_file())
            self.assertTrue((plugins / "hulu" / "plugin.json").is_file())

            subprocess.run(["bash", str(install_sh), "--uninstall", "youtube", "bilibili"], check=True, env=env, capture_output=True)
            self.assertFalse((plugins / "youtube").exists())
            self.assertFalse((plugins / "bilibili").exists())
            self.assertTrue((plugins / "hulu" / "plugin.json").is_file())

            # Verify optional .js/.css assets are copied cleanly with quoted globs.
            import shutil

            stage = Path(tmp) / "stage"
            (stage / "scripts").mkdir(parents=True)
            (stage / "channels" / "youtube").mkdir(parents=True)
            shutil.copy2(install_sh, stage / "scripts" / "install.sh")
            shutil.copy2(CHANNELS_DIR / "youtube" / "plugin.json", stage / "channels" / "youtube" / "plugin.json")
            shutil.copy2(CHANNELS_DIR / "youtube" / "icon.svg", stage / "channels" / "youtube" / "icon.svg")
            (stage / "channels" / "youtube" / "user script.js").write_text("// ok\n", encoding="utf-8")
            (stage / "channels" / "youtube" / "custom theme.css").write_text("/* ok */\n", encoding="utf-8")
            subprocess.run(["bash", str(stage / "scripts" / "install.sh"), "youtube"], check=True, env=env, capture_output=True)
            self.assertTrue((plugins / "youtube" / "user script.js").is_file())
            self.assertTrue((plugins / "youtube" / "custom theme.css").is_file())

    def test_clean_public_zero(self) -> None:
        forbidden_tokens = [
            "porn" + "hub",
            "heat" + "map",
            "hot" + "spot",
        ]
        pattern = re.compile("|".join(forbidden_tokens), re.IGNORECASE)

        for path in REPO_ROOT.rglob("*"):
            if ".git" in path.parts or "__pycache__" in path.parts or not path.is_file():
                continue
            content = path.read_text(encoding="utf-8", errors="ignore")
            match = pattern.search(content)
            self.assertIsNone(
                match,
                f"CLEAN_PUBLIC_ZERO violation in {path.relative_to(REPO_ROOT)}: matched {match.group(0) if match else ''!r}",
            )


if __name__ == "__main__":
    unittest.main(verbosity=2)
