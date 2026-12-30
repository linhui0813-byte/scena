#!/usr/bin/env python3
"""Weekly Scena plugin cover contract & public endpoint health check.

Dynamically discovers and probes all channel manifests under
`plugins/streaming/channels/*/plugin.json`, classifying each endpoint as
`ok`, `auth-gated`, `geo-blocked`, `bot-challenged`, or `error`.

Stdlib-only, HTTPS-only, polite per-host timeouts/delays, zero cookies/auth,
zero anti-bot bypass.
"""
from __future__ import annotations

import argparse
import datetime as dt
import html
import json
import os
import re
import shutil
import sqlite3
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any
from urllib.parse import quote, urlparse

REPO_ROOT = Path(__file__).resolve().parent.parent
MANIFEST_TEST = REPO_ROOT / "plugins" / "streaming" / "tests" / "test_manifests.py"
CHANNELS_DIR = REPO_ROOT / "plugins" / "streaming" / "channels"
DEFAULT_SCENA_CLI = Path.home() / ".local" / "bin" / "scena"


def _support_dir() -> Path:
    override = os.environ.get("SCENA_SUPPORT_DIR", "").strip()
    if override:
        return Path(override)
    return Path.home() / "Library" / "Application Support" / "Scena"


def _default_report_dir() -> Path:
    return _support_dir() / "reports"


def _default_imdb_db() -> Path:
    return _support_dir() / "ratings" / "imdb_ratings.sqlite"


TIMEOUT_SECONDS = 10
DEFAULT_PER_HOST_DELAY = 0.25
MIN_IMAGE_BYTES = 1024
IMDB_MAX_AGE_DAYS = 14
MAX_RETAINED_RUNS = 12
USER_AGENT = "ScenaPluginCoverCheck/1.0 (+https://github.com/xiaolai)"

VALID_CLASSIFICATIONS = ("ok", "auth-gated", "geo-blocked", "bot-challenged", "error")

ANTI_BOT_MARKERS = (
    "captcha",
    "cf-browser-verification",
    "attention required!",
    "just a moment...",
    "robot check",
    "verify you are human",
    "px-captcha",
    "datadome",
)

GEO_BLOCK_MARKERS = (
    "not available in your country",
    "not available in your region",
    "not currently available in your area",
    "service is not available in your area",
    "geo-restricted",
    "georestricted",
    "region locked",
    "region-locked",
    "only available in the us",
    "only available in the united states",
    "outside the united states",
    "抱歉，该视频仅限",
    "地区限制",
    "暂时无法在您所在地区",
    "您所在的地区无法播放",
)

AUTH_PATH_PREFIXES = (
    "/login",
    "/signin",
    "/sign-in",
    "/log-in",
    "/ap/signin",
    "/account/login",
    "/auth",
    "/oauth",
    "/sso",
)

AUTH_BODY_MARKERS = (
    "sign in to continue",
    "log in to continue",
    "please sign in",
    "please log in",
    "login required",
    "member login",
    "请先登录",
    "登录后观看",
)

# Optional curated public sample URLs for deterministic cover templates and rich metadata pages.
# All other channels are discovered dynamically and probed via their manifest's homeURL.
CURATED_PROBES: dict[str, dict[str, Any]] = {
    "youtube": {
        "name": "youtube-url-template",
        "kind": "deterministic_template",
        "sample_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
    },
    "kindle": {
        "name": "kindle-url-template",
        "kind": "deterministic_template",
        "sample_url": "https://read.amazon.com/?asin=0596517742",
    },
    "imdb": {
        "name": "imdb-public-json-ld",
        "kind": "metadata_page",
        "sample_url": "https://www.imdb.com/title/tt0133093/",
        "mode": "json_ld",
    },
    "appletv": {
        "name": "appletv-public-og-image",
        "kind": "metadata_page",
        "sample_url": "https://tv.apple.com/us/show/severance/umc.cmc.1srk2goyh2q2zdxcx605w8vtx",
        "mode": "og_image",
    },
    "spotify": {
        "name": "spotify-public-og-image",
        "kind": "metadata_page",
        "sample_url": "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
        "mode": "og_image",
    },
    "bilibili": {
        "name": "bilibili-referer-cover",
        "kind": "metadata_page",
        "sample_url": "https://www.bilibili.com/video/BV1GJ411x7h7/",
        "mode": "og_image",
        "referer": "https://www.bilibili.com/",
    },
}


class _HostRateLimiter:
    """Enforces a polite minimum spacing between consecutive requests to the same host."""

    def __init__(self, delay_seconds: float = DEFAULT_PER_HOST_DELAY) -> None:
        self.delay_seconds = max(0.0, delay_seconds)
        self._last_hit: dict[str, float] = {}

    def wait(self, url: str) -> None:
        if self.delay_seconds <= 0:
            return
        host = (urlparse(url).hostname or "").lower()
        if not host:
            return
        now = time.monotonic()
        last = self._last_hit.get(host)
        if last is not None:
            remaining = self.delay_seconds - (now - last)
            if remaining > 0:
                time.sleep(remaining)
        self._last_hit[host] = time.monotonic()


class _HTTPSOnlyRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        parsed = urlparse(newurl)
        if parsed.scheme.lower() != "https" or not parsed.netloc:
            raise urllib.error.URLError(f"Refused non-HTTPS redirect to {newurl!r}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _build_opener() -> urllib.request.OpenerDirector:
    ctx = ssl.create_default_context()
    return urllib.request.build_opener(
        urllib.request.HTTPSHandler(context=ctx),
        _HTTPSOnlyRedirectHandler(),
    )


def _fetch(
    url: str,
    *,
    referer: str | None = None,
    accept: str = "*/*",
    max_bytes: int = 512 * 1024,
    timeout: float = TIMEOUT_SECONDS,
    limiter: _HostRateLimiter | None = None,
) -> tuple[int, dict[str, str], bytes, str]:
    parsed = urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.netloc:
        raise ValueError(f"Non-HTTPS URL refused: {url!r}")
    if limiter is not None:
        limiter.wait(url)
    headers = {
        "User-Agent": USER_AGENT,
        "Accept": accept,
    }
    if referer:
        ref_parsed = urlparse(referer)
        if ref_parsed.scheme.lower() == "https" and ref_parsed.netloc:
            headers["Referer"] = referer
    req = urllib.request.Request(url, headers=headers, method="GET")
    opener = _build_opener()
    with opener.open(req, timeout=timeout) as resp:
        status = getattr(resp, "status", 200)
        resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        final_url = resp.geturl() or url
        body = resp.read(max_bytes + 1)
        if len(body) > max_bytes:
            body = body[:max_bytes]
        return status, resp_headers, body, final_url


def _host_matches_pattern(hostname: str, pattern: str) -> bool:
    host = hostname.strip().lower().rstrip(".")
    pat = pattern.strip().lower().rstrip(".")
    if not host or not pat:
        return False
    if pat.startswith("*."):
        suffix = pat[2:]
        return host == suffix or host.endswith("." + suffix)
    return host == pat


def _is_anti_bot_response(status: int, body: bytes, headers: dict[str, str] | None = None) -> bool:
    hdrs = headers or {}
    if hdrs.get("cf-mitigated", "").lower() == "challenge":
        return True
    sample = body[:16384].decode("utf-8", errors="ignore").lower()
    if any(marker in sample for marker in ANTI_BOT_MARKERS):
        return True
    return status in (429, 503)


def _is_geo_blocked_response(status: int, body: bytes) -> bool:
    if status == 451:
        return True
    sample = body[:16384].decode("utf-8", errors="ignore").lower()
    return any(marker in sample for marker in GEO_BLOCK_MARKERS)


def _is_auth_gated_response(
    status: int,
    body: bytes,
    *,
    final_url: str = "",
    initial_url: str = "",
    auth_hosts: list[str] | None = None,
) -> bool:
    if status == 401:
        return True
    if final_url:
        parsed_final = urlparse(final_url)
        final_host = (parsed_final.hostname or "").lower()
        final_path = (parsed_final.path or "").lower()
        initial_host = (urlparse(initial_url).hostname or "").lower() if initial_url else ""
        if auth_hosts and final_host and final_host != initial_host:
            if any(_host_matches_pattern(final_host, pat) for pat in auth_hosts):
                return True
        if final_url != initial_url and any(final_path.startswith(pref) for pref in AUTH_PATH_PREFIXES):
            return True
    sample = body[:16384].decode("utf-8", errors="ignore").lower()
    if status == 403 and any(marker in sample for marker in AUTH_BODY_MARKERS):
        return True
    if status == 200 and any(marker in sample for marker in AUTH_BODY_MARKERS):
        if "<input" in sample and "password" in sample:
            return True
    return False


def classify_http_response(
    status: int,
    headers: dict[str, str],
    body: bytes,
    *,
    initial_url: str = "",
    final_url: str = "",
    auth_hosts: list[str] | None = None,
) -> tuple[str, str]:
    """Classify an HTTP response into ok, auth-gated, geo-blocked, bot-challenged, or error."""
    if _is_geo_blocked_response(status, body):
        return "geo-blocked", f"Geo-restricted response (HTTP {status})"
    if _is_anti_bot_response(status, body, headers):
        return "bot-challenged", f"Anti-bot/rate-limit challenge encountered (HTTP {status}; not bypassed)"
    if _is_auth_gated_response(
        status,
        body,
        final_url=final_url,
        initial_url=initial_url,
        auth_hosts=auth_hosts,
    ):
        if final_url and final_url != initial_url:
            return "auth-gated", f"Redirected to sign-in/auth host (HTTP {status})"
        return "auth-gated", f"Sign-in or authentication required (HTTP {status})"
    if status == 403:
        return "bot-challenged", "Access denied/challenge (HTTP 403; not bypassed)"
    if 200 <= status < 300:
        return "ok", f"HTTP {status}"
    return "error", f"HTTP {status}"


def _result(
    name: str,
    status: str,
    detail: str,
    url: str | None = None,
    *,
    channel: str | None = None,
    classification: str | None = None,
    final_url: str | None = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {"name": name, "status": status, "detail": detail}
    if channel:
        item["channel"] = channel
    if classification:
        item["classification"] = classification
    if url:
        item["url"] = url
    if final_url and final_url != url:
        item["finalUrl"] = final_url
    return item


def _substitute_template(template: str, match: re.Match[str]) -> tuple[str | None, str | None]:
    error: list[str] = []

    def _replace(tok: re.Match[str]) -> str:
        raw = tok.group(1)
        if not ("1" <= raw <= "9") or len(raw) != 1:
            error.append(f"Unsupported placeholder ${raw}")
            return tok.group(0)
        idx = int(raw)
        if idx > len(match.groups()) or match.group(idx) is None:
            error.append(f"Template group ${idx} missing")
            return tok.group(0)
        return quote(match.group(idx), safe="")

    expanded = re.sub(r"\$([0-9]+)", _replace, template)
    if error:
        return None, error[0]
    return expanded, None


def _expand_manifest_template(slug: str, sample_url: str) -> tuple[str | None, str | None]:
    manifest_path = CHANNELS_DIR / slug / "plugin.json"
    if not manifest_path.is_file():
        return None, f"Missing manifest {manifest_path}"
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return None, f"Manifest root is not a JSON object: {manifest_path}"
        templates = data.get("webChannel", {}).get("recentlyEnjoyed", {}).get("coverURLTemplates", [])
        if not isinstance(templates, list) or not templates:
            return None, f"{slug} manifest declares no coverURLTemplates"
        for entry in templates:
            if not isinstance(entry, dict):
                return None, f"Invalid coverURLTemplate entry in {slug}"
            regex = entry.get("urlRegex", "")
            template = entry.get("template", "")
            if not isinstance(regex, str) or not isinstance(template, str):
                return None, f"Non-string coverURLTemplate field in {slug}"
            match = re.search(regex, sample_url)
            if not match:
                continue
            expanded, err = _substitute_template(template, match)
            if err or expanded is None:
                return None, f"{err} for {slug}"
            parsed = urlparse(expanded)
            if parsed.scheme.lower() != "https" or not parsed.netloc:
                return None, f"Expanded template URL is not valid HTTPS: {expanded}"
            return expanded, None
    except (OSError, json.JSONDecodeError, KeyError, TypeError, AttributeError, re.error) as exc:
        return None, f"Failed to load {slug} coverURLTemplates: {exc}"
    return None, f"No coverURLTemplate matched sample URL for {slug}: {sample_url}"


def discover_channel_manifests(channels_dir: Path = CHANNELS_DIR) -> list[tuple[str, dict[str, Any]]]:
    """Discover all channel manifests under `channels_dir/*/plugin.json` sorted by slug."""
    discovered: list[tuple[str, dict[str, Any]]] = []
    if not channels_dir.is_dir():
        return discovered
    for child in sorted(channels_dir.iterdir()):
        if not child.is_dir():
            continue
        manifest_path = child / "plugin.json"
        if not manifest_path.is_file():
            continue
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            discovered.append((child.name, data))
    return discovered


def _resolve_scena_cli() -> Path | None:
    if DEFAULT_SCENA_CLI.is_file():
        return DEFAULT_SCENA_CLI
    found = shutil.which("scena")
    return Path(found) if found else None


def check_manifests_and_icons() -> dict[str, Any]:
    if not MANIFEST_TEST.is_file():
        return _result("manifests", "FAIL", f"Missing {MANIFEST_TEST}")
    proc = subprocess.run(
        [sys.executable, str(MANIFEST_TEST)],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0:
        tail = (proc.stderr or proc.stdout).strip().splitlines()[-1:] or ["test_manifests failed"]
        return _result("manifests", "FAIL", f"test_manifests.py exited {proc.returncode}: {tail[0]}")
    manifest_count = 0
    missing_icons = []
    if CHANNELS_DIR.is_dir():
        for child in sorted(CHANNELS_DIR.iterdir()):
            if child.is_dir():
                if (child / "plugin.json").is_file():
                    manifest_count += 1
                if not (child / "icon.svg").is_file():
                    missing_icons.append(child.name)
    if missing_icons:
        return _result("manifests", "FAIL", f"Missing icon.svg for: {', '.join(missing_icons)}")
    return _result("manifests", "PASS", f"All {manifest_count} manifests and icon.svg assets validated")


def _status_for_classification(classification: str, *, deterministic: bool = False) -> str:
    if classification == "ok":
        return "PASS"
    if classification == "error" and deterministic:
        return "FAIL"
    return "WARN"


def probe_deterministic_image(
    name: str,
    slug: str,
    sample_url: str,
    *,
    referer: str | None = None,
    timeout: float = TIMEOUT_SECONDS,
    limiter: _HostRateLimiter | None = None,
) -> dict[str, Any]:
    expanded, err = _expand_manifest_template(slug, sample_url)
    if err or not expanded:
        return _result(
            name,
            "FAIL",
            err or "Template expansion failed",
            sample_url,
            channel=slug,
            classification="error",
        )
    return _probe_image_url(
        name,
        expanded,
        referer=referer,
        deterministic=True,
        channel=slug,
        timeout=timeout,
        limiter=limiter,
    )


def _probe_image_url(
    name: str,
    url: str,
    *,
    referer: str | None = None,
    deterministic: bool = False,
    channel: str | None = None,
    timeout: float = TIMEOUT_SECONDS,
    limiter: _HostRateLimiter | None = None,
) -> dict[str, Any]:
    try:
        status, headers, body, final_url = _fetch(
            url,
            referer=referer,
            accept="image/*,*/*;q=0.5",
            max_bytes=256 * 1024,
            timeout=timeout,
            limiter=limiter,
        )
    except urllib.error.HTTPError as exc:
        err_body = exc.read(8192) if hasattr(exc, "read") else b""
        if exc.code in (404, 410) and deterministic:
            return _result(
                name,
                "FAIL",
                f"Deterministic cover returned HTTP {exc.code}",
                url,
                channel=channel,
                classification="error",
            )
        err_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        classification, reason = classify_http_response(
            exc.code,
            err_headers,
            err_body,
            initial_url=url,
            final_url=exc.geturl() or url,
        )
        return _result(
            name,
            _status_for_classification(classification, deterministic=deterministic),
            reason,
            url,
            channel=channel,
            classification=classification,
            final_url=exc.geturl() or url,
        )
    except Exception as exc:  # network/DNS/TLS/timeout
        return _result(
            name,
            "WARN",
            f"Network/timeout error: {exc}",
            url,
            channel=channel,
            classification="error",
        )

    ctype = headers.get("content-type", "").lower().split(";")[0].strip()
    if not ctype.startswith("image/"):
        classification, reason = classify_http_response(
            status,
            headers,
            body,
            initial_url=url,
            final_url=final_url,
        )
        if classification == "ok":
            classification = "error"
            reason = f"Expected image/* content-type, got {ctype or 'none'}"
        return _result(
            name,
            _status_for_classification(classification, deterministic=deterministic),
            reason,
            url,
            channel=channel,
            classification=classification,
            final_url=final_url,
        )
    if status != 200:
        level = "FAIL" if deterministic and status in (404, 410) else "WARN"
        return _result(
            name,
            level,
            f"Unexpected HTTP {status}",
            url,
            channel=channel,
            classification="error",
            final_url=final_url,
        )
    if len(body) < MIN_IMAGE_BYTES:
        return _result(
            name,
            "FAIL" if deterministic else "WARN",
            f"Image body too small ({len(body)} bytes < {MIN_IMAGE_BYTES})",
            url,
            channel=channel,
            classification="error",
            final_url=final_url,
        )
    return _result(
        name,
        "PASS",
        f"HTTP 200 {ctype}, {len(body)} bytes",
        url,
        channel=channel,
        classification="ok",
        final_url=final_url,
    )


def _extract_og_image(page_html: str) -> str | None:
    patterns = (
        r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']',
        r'<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']',
        r'<meta[^>]+name=["\']twitter:image["\'][^>]+content=["\']([^"\']+)["\']',
    )
    for pat in patterns:
        match = re.search(pat, page_html, re.IGNORECASE)
        if match:
            candidate = html.unescape(match.group(1)).strip()
            if urlparse(candidate).scheme.lower() == "https":
                return candidate
    return None


def _extract_image_url(val: Any) -> str | None:
    if isinstance(val, str) and urlparse(val).scheme.lower() == "https":
        return val
    if isinstance(val, dict):
        url = val.get("url")
        if isinstance(url, str) and urlparse(url).scheme.lower() == "https":
            return url
    if isinstance(val, list):
        for item in val:
            found = _extract_image_url(item)
            if found:
                return found
    return None


def _extract_json_ld_image(page_html: str) -> str | None:
    for match in re.finditer(
        r'<script[^>]+type=["\']application/ld\+json["\'][^>]*>(.*?)</script>',
        page_html,
        re.IGNORECASE | re.DOTALL,
    ):
        raw = match.group(1).strip()
        if not raw:
            continue
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            continue
        queue: list[Any] = [payload]
        while queue:
            node = queue.pop(0)
            if isinstance(node, dict):
                for key in ("image", "thumbnailUrl"):
                    candidate = _extract_image_url(node.get(key))
                    if candidate:
                        return candidate
                if isinstance(node.get("@graph"), list):
                    queue.extend(node["@graph"])
            elif isinstance(node, list):
                queue.extend(node)
    return None


def probe_metadata_page(
    name: str,
    url: str,
    *,
    mode: str = "og_image",
    referer: str | None = None,
    channel: str | None = None,
    auth_hosts: list[str] | None = None,
    allow_page_ok: bool = False,
    timeout: float = TIMEOUT_SECONDS,
    limiter: _HostRateLimiter | None = None,
) -> dict[str, Any]:
    try:
        status, headers, body, final_url = _fetch(
            url,
            referer=referer,
            accept="text/html,application/xhtml+xml;q=0.9,*/*;q=0.5",
            timeout=timeout,
            limiter=limiter,
        )
    except urllib.error.HTTPError as exc:
        err_body = exc.read(16384) if hasattr(exc, "read") else b""
        err_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        final_u = exc.geturl() or url
        classification, reason = classify_http_response(
            exc.code,
            err_headers,
            err_body,
            initial_url=url,
            final_url=final_u,
            auth_hosts=auth_hosts,
        )
        return _result(
            name,
            _status_for_classification(classification),
            reason,
            url,
            channel=channel,
            classification=classification,
            final_url=final_u,
        )
    except Exception as exc:
        return _result(
            name,
            "WARN",
            f"Network/timeout error: {exc}",
            url,
            channel=channel,
            classification="error",
        )

    classification, reason = classify_http_response(
        status,
        headers,
        body,
        initial_url=url,
        final_url=final_url,
        auth_hosts=auth_hosts,
    )
    if classification != "ok":
        return _result(
            name,
            _status_for_classification(classification),
            reason,
            url,
            channel=channel,
            classification=classification,
            final_url=final_url,
        )

    page_text = body.decode("utf-8", errors="ignore")
    cover_url = _extract_json_ld_image(page_text) if mode == "json_ld" else _extract_og_image(page_text)
    if not cover_url and mode == "auto":
        cover_url = _extract_json_ld_image(page_text)
    if cover_url:
        img_result = _probe_image_url(
            name,
            cover_url,
            referer=referer,
            deterministic=False,
            channel=channel,
            timeout=timeout,
            limiter=limiter,
        )
        if allow_page_ok and img_result.get("classification") != "ok":
            return _result(
                name,
                "PASS",
                f"HTTP {status} reachable (cover probe {img_result['classification']}: {img_result['detail']})",
                url,
                channel=channel,
                classification="ok",
                final_url=final_url,
            )
        return img_result
    if allow_page_ok:
        return _result(
            name,
            "PASS",
            f"HTTP {status} public channel page reachable (no homepage cover metadata)",
            url,
            channel=channel,
            classification="ok",
            final_url=final_url,
        )
    return _result(
        name,
        "WARN",
        f"No HTTPS {mode} artwork found on public page",
        url,
        channel=channel,
        classification="error",
        final_url=final_url,
    )


def probe_channel_manifest(
    slug: str,
    manifest: dict[str, Any],
    *,
    timeout: float = TIMEOUT_SECONDS,
    limiter: _HostRateLimiter | None = None,
) -> dict[str, Any]:
    wc = manifest.get("webChannel")
    if not isinstance(wc, dict):
        return _result(slug, "FAIL", f"{slug} manifest missing webChannel object", channel=slug, classification="error")
    home_url = wc.get("homeURL", "")
    auth_hosts = wc.get("authHosts", []) if isinstance(wc.get("authHosts"), list) else []
    re_cfg = wc.get("recentlyEnjoyed", {}) if isinstance(wc.get("recentlyEnjoyed"), dict) else {}
    referer_policy = re_cfg.get("refererPolicy", "none")
    referer: str | None = None
    if referer_policy == "channelOrigin" and isinstance(home_url, str) and home_url.startswith("https://"):
        parsed_home = urlparse(home_url)
        if parsed_home.netloc:
            referer = f"https://{parsed_home.netloc}/"

    curated = CURATED_PROBES.get(slug)
    if curated is not None:
        if curated["kind"] == "deterministic_template":
            return probe_deterministic_image(
                curated["name"],
                slug,
                curated["sample_url"],
                referer=curated.get("referer") or referer,
                timeout=timeout,
                limiter=limiter,
            )
        return probe_metadata_page(
            curated["name"],
            curated["sample_url"],
            mode=curated.get("mode", "og_image"),
            referer=curated.get("referer") or referer,
            channel=slug,
            auth_hosts=auth_hosts,
            allow_page_ok=False,
            timeout=timeout,
            limiter=limiter,
        )

    if not isinstance(home_url, str) or urlparse(home_url).scheme.lower() != "https":
        return _result(slug, "FAIL", f"{slug} manifest has invalid homeURL: {home_url!r}", channel=slug, classification="error")
    return probe_metadata_page(
        f"{slug}-home",
        home_url,
        mode="auto",
        referer=referer,
        channel=slug,
        auth_hosts=auth_hosts,
        allow_page_ok=True,
        timeout=timeout,
        limiter=limiter,
    )


def check_imdb_db(*, refresh: bool, db_path: Path | None = None) -> dict[str, Any]:
    imdb_db = db_path if db_path is not None else _default_imdb_db()
    scena_cli = _resolve_scena_cli() if refresh else None
    if refresh and scena_cli is not None:
        try:
            proc = subprocess.run(
                [str(scena_cli), "--refresh-imdb-ratings"],
                capture_output=True,
                text=True,
                timeout=120,
            )
            if proc.returncode != 0:
                return _result("imdb-ratings-db", "WARN", f"Refresh exited {proc.returncode}: {(proc.stderr or proc.stdout).strip()[:160]}")
        except Exception as exc:
            return _result("imdb-ratings-db", "WARN", f"Refresh failed: {exc}")

    if not imdb_db.is_file():
        return _result("imdb-ratings-db", "WARN", f"Local DB missing at {imdb_db}")
    stat_info = imdb_db.stat()
    if stat_info.st_size <= 0:
        return _result("imdb-ratings-db", "FAIL", f"Local DB is empty (0 bytes): {imdb_db}")

    row_count: int | None = None
    try:
        ro_uri = f"file:{quote(str(imdb_db.resolve()), safe='/:')}?mode=ro"
        with sqlite3.connect(ro_uri, uri=True, timeout=5.0) as conn:
            check_row = conn.execute("PRAGMA quick_check;").fetchone()
            if not check_row or check_row[0] != "ok":
                return _result(
                    "imdb-ratings-db",
                    "FAIL",
                    f"Local DB integrity check failed: {check_row[0] if check_row else 'no result'}",
                )
            sample = conn.execute("SELECT 1 FROM imdb_ratings LIMIT 1;").fetchone()
            if sample is None:
                return _result("imdb-ratings-db", "FAIL", "Local DB imdb_ratings table is empty")
            meta_row = conn.execute("SELECT value FROM meta WHERE key = 'row_count';").fetchone()
            if meta_row is not None:
                try:
                    row_count = int(meta_row[0])
                except (TypeError, ValueError):
                    row_count = None
                if row_count is not None and row_count <= 0:
                    return _result("imdb-ratings-db", "FAIL", f"Local DB meta row_count is {row_count}")
    except sqlite3.Error as exc:
        return _result("imdb-ratings-db", "FAIL", f"Local DB SQLite error: {exc}")

    mtime = dt.datetime.fromtimestamp(stat_info.st_mtime, tz=dt.timezone.utc)
    age_days = (dt.datetime.now(tz=dt.timezone.utc) - mtime).total_seconds() / 86400.0
    size_mb = stat_info.st_size / (1024 * 1024)
    count_note = f"{row_count} rows, " if row_count is not None else ""
    if age_days > IMDB_MAX_AGE_DAYS:
        return _result(
            "imdb-ratings-db",
            "WARN",
            f"Local DB valid ({count_note}{size_mb:.1f} MiB) but {age_days:.1f} days old (> {IMDB_MAX_AGE_DAYS}d)",
        )
    return _result(
        "imdb-ratings-db",
        "PASS",
        f"Local DB healthy ({count_note}{size_mb:.1f} MiB, {age_days:.1f} days old)",
    )


def run_checks(
    *,
    refresh_imdb: bool,
    channels_filter: list[str] | None = None,
    timeout: float = TIMEOUT_SECONDS,
    per_host_delay: float = DEFAULT_PER_HOST_DELAY,
) -> dict[str, Any]:
    all_manifests = discover_channel_manifests(CHANNELS_DIR)
    by_slug = {slug: manifest for slug, manifest in all_manifests}

    if channels_filter is not None:
        unknown = [slug for slug in channels_filter if slug not in by_slug]
        if unknown:
            raise ValueError(f"Unknown channel slug(s): {', '.join(unknown)}")
        selected = [(slug, by_slug[slug]) for slug in channels_filter]
    else:
        selected = all_manifests

    limiter = _HostRateLimiter(delay_seconds=per_host_delay)
    checks: list[dict[str, Any]] = [check_manifests_and_icons()]
    for slug, manifest in selected:
        checks.append(probe_channel_manifest(slug, manifest, timeout=timeout, limiter=limiter))
    checks.append(check_imdb_db(refresh=refresh_imdb))

    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    classification_counts = {key: 0 for key in VALID_CLASSIFICATIONS}
    for item in checks:
        counts[item["status"]] = counts.get(item["status"], 0) + 1
        cls = item.get("classification")
        if cls in classification_counts:
            classification_counts[cls] += 1

    overall = "FAIL" if counts["FAIL"] > 0 else ("WARN" if counts["WARN"] > 0 else "PASS")
    return {
        "generatedAt": dt.datetime.now(tz=dt.timezone.utc).isoformat(),
        "overall": overall,
        "channelCount": len(selected),
        "discoveredManifestCount": len(all_manifests),
        "counts": counts,
        "classificationCounts": classification_counts,
        "checks": checks,
    }


def render_markdown(report: dict[str, Any]) -> str:
    cls_counts = report.get("classificationCounts", {})
    cls_summary = ", ".join(f"{k}: {cls_counts.get(k, 0)}" for k in VALID_CLASSIFICATIONS)
    lines = [
        "# Scena Weekly Plugin Cover Check",
        "",
        f"- Generated: `{report['generatedAt']}`",
        f"- Overall: **{report['overall']}** (PASS: {report['counts']['PASS']}, WARN: {report['counts']['WARN']}, FAIL: {report['counts']['FAIL']})",
        f"- Channels probed: {report.get('channelCount', 0)} / {report.get('discoveredManifestCount', 0)} ({cls_summary})",
        "",
        "| Check | Status | Classification | Detail |",
        "| --- | --- | --- | --- |",
    ]
    for item in report["checks"]:
        detail = item["detail"].replace("|", "\\|")
        cls = item.get("classification") or "-"
        lines.append(f"| `{item['name']}` | **{item['status']}** | `{cls}` | {detail} |")
    lines.append("")
    return "\n".join(lines)


def write_reports(report: dict[str, Any], report_dir: Path) -> tuple[Path, Path]:
    report_dir.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now(tz=dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    json_payload = json.dumps(report, indent=2, ensure_ascii=False) + "\n"
    md_payload = render_markdown(report)

    ts_json = report_dir / f"plugin-cover-check-{stamp}.json"
    ts_md = report_dir / f"plugin-cover-check-{stamp}.md"
    latest_json = report_dir / "latest.json"
    latest_md = report_dir / "latest.md"

    ts_json.write_text(json_payload, encoding="utf-8")
    ts_md.write_text(md_payload, encoding="utf-8")
    latest_json.write_text(json_payload, encoding="utf-8")
    latest_md.write_text(md_payload, encoding="utf-8")

    for ext in ("json", "md"):
        old_files = sorted(report_dir.glob(f"plugin-cover-check-*.{ext}"), reverse=True)
        for stale in old_files[MAX_RETAINED_RUNS:]:
            try:
                stale.unlink()
            except OSError:
                pass
    return latest_json, latest_md


def _parse_channels_csv(raw: str | None) -> list[str] | None:
    if raw is None:
        return None
    slugs = [part.strip() for part in raw.split(",") if part.strip()]
    if not slugs:
        raise ValueError("--channels must contain at least one channel slug")
    # Preserve order while deduplicating.
    return list(dict.fromkeys(slugs))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Weekly Scena plugin cover contract health check.")
    parser.add_argument("--report-dir", type=Path, default=_default_report_dir())
    parser.add_argument("--ci", action="store_true", help="Exit non-zero when any check reports FAIL.")
    parser.add_argument("--json", action="store_true", help="Print JSON report to stdout.")
    parser.add_argument("--refresh-imdb", action="store_true", help="Refresh local IMDb ratings DB if CLI exists.")
    parser.add_argument("--channels", type=str, default=None, help="Comma-separated channel slugs to probe (default: all discovered manifests).")
    parser.add_argument("--timeout", type=float, default=TIMEOUT_SECONDS, help="Per-request timeout in seconds (default: 10).")
    parser.add_argument("--per-host-delay", type=float, default=DEFAULT_PER_HOST_DELAY, help="Polite minimum delay between requests to the same host (default: 0.25s).")
    args = parser.parse_args(argv)

    try:
        channels_filter = _parse_channels_csv(args.channels)
        report = run_checks(
            refresh_imdb=args.refresh_imdb,
            channels_filter=channels_filter,
            timeout=args.timeout,
            per_host_delay=args.per_host_delay,
        )
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    latest_json, latest_md = write_reports(report, args.report_dir)

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render_markdown(report))
        print(f"Reports written to: {latest_json} and {latest_md}")

    if args.ci and report["counts"]["FAIL"] > 0:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
