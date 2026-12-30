#!/usr/bin/env python3
"""Produce the signed Sparkle ZIP and appcast.xml for a Scena macOS release."""

import argparse
import base64
from email.utils import formatdate
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ACCOUNT = "scena-updates"
RELEASES = "https://github.com/xiaolai/scena/releases"
NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
REQUIRED = {
    "CFBundleIdentifier": "com.scenaplayer.app",
    "LSMinimumSystemVersion": "26.0",
    "SUFeedURL": f"{RELEASES}/latest/download/appcast.xml",
    "SURequireSignedFeed": True,
    "SUVerifyUpdateBeforeExtraction": True,
    "SUAllowsPackageUpdates": False,
    "SUEnableSystemProfiling": False,
}


def run(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def validate_app(app, require_notarized=True):
    if app.name != "Scena.app" or not app.is_dir():
        raise ValueError("expected a signed Scena.app directory")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    if require_notarized:
        run("/usr/bin/xcrun", "stapler", "validate", app)
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    for key, expected in REQUIRED.items():
        value = info.get(key)
        if type(value) is not type(expected) or value != expected:
            raise ValueError(f"unexpected or missing {key} in Scena.app")
    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("expected a stable major.minor.patch version")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("expected a positive integer CFBundleVersion")
    return info


def write_feed(path, info, url, length, signature, digest, notes=None):
    version = info["CFBundleShortVersionString"]
    rss = ET.Element("rss", {"version": "2.0", "xmlns:sparkle": NAMESPACE})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Scena"
    ET.SubElement(channel, "link").text = RELEASES
    ET.SubElement(channel, "description").text = "Scena updates for macOS"
    ET.SubElement(channel, "sparkle:bundleIdentifier").text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Scena {version}"
    if notes:
        ET.SubElement(item, "description", {"sparkle:descriptionFormat": "plain-text"}).text = notes
    ET.SubElement(item, "pubDate").text = formatdate(usegmt=True)
    ET.SubElement(item, "sparkle:version").text = info["CFBundleVersion"]
    ET.SubElement(item, "sparkle:shortVersionString").text = version
    ET.SubElement(item, "sparkle:minimumSystemVersion").text = info["LSMinimumSystemVersion"]
    ET.SubElement(item, "enclosure", {
        "url": url,
        "type": "application/octet-stream",
        "length": str(length),
        "sparkle:edSignature": signature,
        "sha256": digest,
    })
    ET.indent(rss)
    ET.ElementTree(rss).write(path, encoding="utf-8", xml_declaration=True)


def package(app, output, notes=None, require_notarized=True):
    if output == app or app in output.parents:
        raise ValueError("--output must be outside Scena.app")
    info = validate_app(app, require_notarized=require_notarized)
    version = info["CFBundleShortVersionString"]
    tools = Path(run(Path(__file__).resolve().with_name("sparkle-tools.sh"))) / "bin"
    key = run(tools / "generate_keys", "-p", "--account", ACCOUNT)
    if key != info.get("SUPublicEDKey") or len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("the Sparkle account does not match SUPublicEDKey in Scena.app")
    signer = (tools / "sign_update", "--account", ACCOUNT)
    tag = f"v{version}"
    output.mkdir(parents=True, exist_ok=True)
    # Keep an existing feed and archive intact until both new signatures verify.
    with tempfile.TemporaryDirectory(prefix=".scena-appcast-", dir=output) as stage:
        archive = Path(stage) / f"Scena-{version}-macos-arm64.zip"
        feed = Path(stage) / "appcast.xml"
        url = f"{RELEASES}/download/{tag}/{archive.name}"
        run("/usr/bin/ditto", "-c", "-k", "--keepParent", app, archive)
        length = archive.stat().st_size
        if not length:
            raise ValueError("empty ZIP")
        signature = run(*signer, "-p", archive)
        if len(base64.b64decode(signature, validate=True)) != 64:
            raise ValueError("unexpected archive signature from sign_update")
        run(*signer, "--verify", archive, signature)
        sha = hashlib.sha256()
        with archive.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                sha.update(chunk)
        write_feed(feed, info, url, length, signature, sha.hexdigest(), notes)
        run(*signer, "-p", feed)
        run(*signer, "--verify", feed)
        archive.replace(output / archive.name)
        feed.replace(output / feed.name)
        return {
            "tag": tag,
            "archive": archive.name,
            "appcast": feed.name,
            "length": length,
            "sha256": sha.hexdigest(),
            "url": url,
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="path to the signed Scena.app")
    parser.add_argument("--output", required=True, type=Path, help="directory for the ZIP and appcast.xml")
    parser.add_argument("--notes-file", type=Path, help="plain text for in-app release notes")
    notarize_group = parser.add_mutually_exclusive_group()
    notarize_group.add_argument(
        "--require-notarized",
        dest="require_notarized",
        action="store_true",
        default=True,
        help="require a stapled notarization ticket via xcrun stapler validate (default)",
    )
    notarize_group.add_argument(
        "--allow-unnotarized",
        dest="require_notarized",
        action="store_false",
        help="allow packaging an unnotarized Scena.app for local dry-runs",
    )
    args = parser.parse_args()
    try:
        notes = args.notes_file.read_text(encoding="utf-8").strip() if args.notes_file else None
        result = package(args.app.resolve(), args.output.resolve(), notes, require_notarized=args.require_notarized)
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        parser.exit(1, f"sign-appcast: {error}\n")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
