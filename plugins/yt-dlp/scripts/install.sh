#!/usr/bin/env bash
set -euo pipefail

# Note: Linux ($XDG_DATA_HOME/scena/Plugins) and Windows (%LOCALAPPDATA%\Scena\Plugins)
# runtime discovery is handled by apps/linux/internal/state/catalog.go and
# apps/windows/Services/ChannelCatalogService.cs respectively.
# Set SCENA_SUPPORT_DIR to target a custom Scena support directory.
resolve_support_dir() {
    if [[ -n "${SCENA_SUPPORT_DIR:-}" ]]; then
        printf '%s\n' "$SCENA_SUPPORT_DIR"
        return
    fi
    case "$(uname -s)" in
        Darwin)
            printf '%s\n' "$HOME/Library/Application Support/Scena"
            ;;
        Linux)
            printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/scena"
            ;;
        MINGW*|MSYS*|CYGWIN*)
            if [[ -n "${LOCALAPPDATA:-}" ]]; then
                if command -v cygpath >/dev/null 2>&1; then
                    printf '%s\n' "$(cygpath -u "$LOCALAPPDATA")/Scena"
                else
                    printf '%s\n' "$LOCALAPPDATA/Scena"
                fi
            else
                printf '%s\n' "$HOME/AppData/Local/Scena"
            fi
            ;;
        *)
            printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/scena"
            ;;
    esac
}

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
SUPPORT_DIR="$(resolve_support_dir)"
PLUGINS_DIR="$SUPPORT_DIR/Plugins"
DEST_DIR="$PLUGINS_DIR/yt-dlp"
LEGACY_DIR="$PLUGINS_DIR/replay-heatmap"

mkdir -p "$DEST_DIR/bin"
cp "$REPO_DIR/plugin.json" "$DEST_DIR/plugin.json"
cp "$REPO_DIR/bin/scena-ytdlp" "$DEST_DIR/bin/scena-ytdlp"
chmod 755 "$DEST_DIR/bin/scena-ytdlp"

if [[ -d "$LEGACY_DIR" ]]; then
    rm -rf "$LEGACY_DIR"
    echo "Removed superseded plugin: $LEGACY_DIR"
fi

echo "Installed yt-dlp plugin to: $DEST_DIR"
