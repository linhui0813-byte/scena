#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"

echo "Installing yt-dlp plugin..."
"$SCRIPT_DIR/yt-dlp/scripts/install.sh"

echo "Installing streaming web-channel manifests..."
"$SCRIPT_DIR/streaming/scripts/install.sh" --all

echo "Done. Private plugins and plugins-state.json were preserved."
