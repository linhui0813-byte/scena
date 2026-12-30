#!/usr/bin/env python3
"""Weekly Scena plugin cover contract & public endpoint health check.

Stdlib-only, HTTPS-only, 10s timeouts, zero cookies/auth, zero anti-bot bypass.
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
MIN_IMAGE_BYTES = 1024
IMDB_MAX_AGE_DAYS = 14
MAX_RETAINED_RUNS = 12
USER_AGENT = "ScenaPluginCoverCheck/1.0 (+https://github.com/xiaolai)"

ANTI_BOT_MARKERS = (
    "captcha",
    "cf-browser-verification",
    "attention required!",
    "just a moment...",
    "robot check",
    "verify you are human",
)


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


def _fetch(url: str, *, referer: str | None = None, accept: str = "*/*", max_bytes: int = 512 * 1024) -> tuple[int, dict[str, str], bytes]:
    parsed = urlparse(url)
    if parsed.scheme.lower() != "https" or not parsed.netloc:
        raise ValueError(f"Non-HTTPS URL refused: {url!r}")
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
    with opener.open(req, timeout=TIMEOUT_SECONDS) as resp:
        status = getattr(resp, "status", 200)
        resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        body = resp.read(max_bytes + 1)
        if len(body) > max_bytes:
            body = body[:max_bytes]
        return status, resp_headers, body


def _is_anti_bot_response(status: int, body: bytes) -> bool:
    if status in (403, 429, 503):
        return True
    sample = body[:8192].decode("utf-8", errors="ignore").lower()
    return any(marker in sample for marker in ANTI_BOT_MARKERS)


def _result(name: str, status: str, detail: str, url: str | None = None) -> dict[str, Any]:
    item: dict[str, Any] = {"name": name, "status": status, "detail": detail}
    if url:
        item["url"] = url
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


def probe_deterministic_image(name: str, slug: str, sample_url: str, *, referer: str | None = None) -> dict[str, Any]:
    expanded, err = _expand_manifest_template(slug, sample_url)
    if err or not expanded:
        return _result(name, "FAIL", err or "Template expansion failed", sample_url)
    return _probe_image_url(name, expanded, referer=referer, deterministic=True)


def _probe_image_url(name: str, url: str, *, referer: str | None = None, deterministic: bool = False) -> dict[str, Any]:
    try:
        status, headers, body = _fetch(url, referer=referer, accept="image/*,*/*;q=0.5", max_bytes=256 * 1024)
    except urllib.error.HTTPError as exc:
        if exc.code in (404, 410) and deterministic:
            return _result(name, "FAIL", f"Deterministic cover returned HTTP {exc.code}", url)
        return _result(name, "WARN", f"Transient/blocked HTTP {exc.code}", url)
    except Exception as exc:  # network/DNS/TLS/timeout
        return _result(name, "WARN", f"Network/timeout error: {exc}", url)

    if _is_anti_bot_response(status, body) and not headers.get("content-type", "").lower().startswith("image/"):
        return _result(name, "WARN", f"Anti-bot or HTTP {status} challenge encountered (not bypassed)", url)
    ctype = headers.get("content-type", "").lower().split(";")[0].strip()
    if status != 200:
        level = "FAIL" if deterministic and status in (404, 410) else "WARN"
        return _result(name, level, f"Unexpected HTTP {status}", url)
    if not ctype.startswith("image/"):
        return _result(name, "FAIL" if deterministic else "WARN", f"Expected image/* content-type, got {ctype or 'none'}", url)
    if len(body) < MIN_IMAGE_BYTES:
        return _result(name, "FAIL" if deterministic else "WARN", f"Image body too small ({len(body)} bytes < {MIN_IMAGE_BYTES})", url)
    return _result(name, "PASS", f"HTTP 200 {ctype}, {len(body)} bytes", url)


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


def probe_metadata_page(name: str, url: str, *, mode: str = "og_image", referer: str | None = None) -> dict[str, Any]:
    try:
        status, headers, body = _fetch(url, referer=referer, accept="text/html,application/xhtml+xml;q=0.9,*/*;q=0.5")
    except urllib.error.HTTPError as exc:
        return _result(name, "WARN", f"HTTP {exc.code} fetching metadata endpoint", url)
    except Exception as exc:
        return _result(name, "WARN", f"Network/timeout error: {exc}", url)

    if _is_anti_bot_response(status, body):
        return _result(name, "WARN", f"Anti-bot/rate-limit response (HTTP {status}; not bypassed)", url)
    if status != 200:
        return _result(name, "WARN", f"Non-200 status HTTP {status}", url)

    page_text = body.decode("utf-8", errors="ignore")
    cover_url = _extract_json_ld_image(page_text) if mode == "json_ld" else _extract_og_image(page_text)
    if not cover_url:
        return _result(name, "WARN", f"No HTTPS {mode} artwork found on public page", url)
    return _probe_image_url(name, cover_url, referer=referer, deterministic=False)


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


def run_checks(*, refresh_imdb: bool) -> dict[str, Any]:
    checks = [
        check_manifests_and_icons(),
        probe_deterministic_image(
            "youtube-url-template",
            "youtube",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        ),
        probe_deterministic_image(
            "kindle-url-template",
            "kindle",
            "https://read.amazon.com/?asin=0596517742",
        ),
        probe_metadata_page(
            "imdb-public-json-ld",
            "https://www.imdb.com/title/tt0133093/",
            mode="json_ld",
        ),
        probe_metadata_page(
            "appletv-public-og-image",
            "https://tv.apple.com/us/show/severance/umc.cmc.1srk2goyh2q2zdxcx605w8vtx",
            mode="og_image",
        ),
        probe_metadata_page(
            "spotify-public-og-image",
            "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
            mode="og_image",
        ),
        probe_metadata_page(
            "bilibili-referer-cover",
            "https://www.bilibili.com/video/BV1GJ411x7h7/",
            mode="og_image",
            referer="https://www.bilibili.com/",
        ),
        check_imdb_db(refresh=refresh_imdb),
    ]

    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    for item in checks:
        counts[item["status"]] = counts.get(item["status"], 0) + 1

    overall = "FAIL" if counts["FAIL"] > 0 else ("WARN" if counts["WARN"] > 0 else "PASS")
    return {
        "generatedAt": dt.datetime.now(tz=dt.timezone.utc).isoformat(),
        "overall": overall,
        "counts": counts,
        "checks": checks,
    }


def render_markdown(report: dict[str, Any]) -> str:
    lines = [
        "# Scena Weekly Plugin Cover Check",
        "",
        f"- Generated: `{report['generatedAt']}`",
        f"- Overall: **{report['overall']}** (PASS: {report['counts']['PASS']}, WARN: {report['counts']['WARN']}, FAIL: {report['counts']['FAIL']})",
        "",
        "| Check | Status | Detail |",
        "| --- | --- | --- |",
    ]
    for item in report["checks"]:
        detail = item["detail"].replace("|", "\\|")
        lines.append(f"| `{item['name']}` | **{item['status']}** | {detail} |")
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


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Weekly Scena plugin cover contract health check.")
    parser.add_argument("--report-dir", type=Path, default=_default_report_dir())
    parser.add_argument("--ci", action="store_true", help="Exit non-zero when any check reports FAIL.")
    parser.add_argument("--json", action="store_true", help="Print JSON report to stdout.")
    parser.add_argument("--refresh-imdb", action="store_true", help="Refresh local IMDb ratings DB if CLI exists.")
    args = parser.parse_args(argv)

    report = run_checks(refresh_imdb=args.refresh_imdb)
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
