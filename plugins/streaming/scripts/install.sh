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
CHANNELS_DIR="$REPO_DIR/channels"
SUPPORT_DIR="$(resolve_support_dir)"
PLUGINS_DIR="$SUPPORT_DIR/Plugins"

INTL_SLUGS=(
    youtube
    spotify
    appletv
    disneyplus
    max
    hulu
    paramountplus
    crunchyroll
    twitch
    mini4k
    imdb
)

CN_SLUGS=(
    bilibili
    iqiyi
    tencent-video
    youku
    mgtv
    douyin
    migu
    xigua
)

AUDIO_SLUGS=(
    apple-music
    apple-podcasts
    audible
    netease-music
    qq-music
    soundcloud
    ximalaya
    youtube-music
)

READING_SLUGS=(
    weread
    kindle
)

ALL_SLUGS=("${INTL_SLUGS[@]}" "${CN_SLUGS[@]}" "${AUDIO_SLUGS[@]}" "${READING_SLUGS[@]}")

usage() {
    cat <<EOF
Usage: ./scripts/install.sh [OPTIONS] [SLUG ...]

Install or manage Scena .webChannel streaming plugins.

Options:
  --all                     Install all ${#ALL_SLUGS[@]} listed channels (default)
  --intl                    Install the ${#INTL_SLUGS[@]} international mainstream channels
  --cn                      Install the ${#CN_SLUGS[@]} Chinese domestic mainstream channels
  --audio                   Install the ${#AUDIO_SLUGS[@]} audio channels
  --reading                 Install the ${#READING_SLUGS[@]} reading channels
  --list                    List available channels and installation status
  --uninstall <slug> [...]  Remove one or more installed channel plugins by slug
  -h, --help                Show this help message
EOF
}

is_known_slug() {
    local target="$1"
    local slug
    for slug in "${ALL_SLUGS[@]}"; do
        if [[ "$slug" == "$target" ]]; then
            return 0
        fi
    done
    return 1
}

list_channels() {
    local slug status
    echo "International Mainstream (${#INTL_SLUGS[@]}):"
    for slug in "${INTL_SLUGS[@]}"; do
        if [[ -f "$PLUGINS_DIR/$slug/plugin.json" ]]; then
            status="installed"
        else
            status="available"
        fi
        printf "  %-16s [%s]\n" "$slug" "$status"
    done
    echo ""
    echo "Chinese Domestic Mainstream (${#CN_SLUGS[@]}):"
    for slug in "${CN_SLUGS[@]}"; do
        if [[ -f "$PLUGINS_DIR/$slug/plugin.json" ]]; then
            status="installed"
        else
            status="available"
        fi
        printf "  %-16s [%s]\n" "$slug" "$status"
    done
    echo ""
    echo "Audio (${#AUDIO_SLUGS[@]}):"
    for slug in "${AUDIO_SLUGS[@]}"; do
        if [[ -f "$PLUGINS_DIR/$slug/plugin.json" ]]; then
            status="installed"
        else
            status="available"
        fi
        printf "  %-16s [%s]\n" "$slug" "$status"
    done
    echo ""
    echo "Reading (${#READING_SLUGS[@]}):"
    for slug in "${READING_SLUGS[@]}"; do
        if [[ -f "$PLUGINS_DIR/$slug/plugin.json" ]]; then
            status="installed"
        else
            status="available"
        fi
        printf "  %-16s [%s]\n" "$slug" "$status"
    done
}

install_slug() {
    local slug="$1"
    if ! is_known_slug "$slug"; then
        echo "Error: unknown channel slug '$slug'" >&2
        exit 1
    fi
    local src_dir="$CHANNELS_DIR/$slug"
    local src="$src_dir/plugin.json"
    if [[ ! -f "$src" ]]; then
        echo "Error: missing manifest $src" >&2
        exit 1
    fi
    local dest_dir="$PLUGINS_DIR/$slug"
    mkdir -p "$dest_dir"
    cp "$src" "$dest_dir/plugin.json"
    local icon_src="$src_dir/icon.svg"
    if [[ -f "$icon_src" ]]; then
        cp "$icon_src" "$dest_dir/icon.svg"
    fi
    local asset
    local old_nullglob
    old_nullglob="$(shopt -p nullglob || true)"
    shopt -s nullglob
    for asset in "$src_dir"/*.js "$src_dir"/*.css; do
        if [[ -f "$asset" ]]; then
            cp "$asset" "$dest_dir/"
        fi
    done
    eval "$old_nullglob"
    echo "Installed $slug -> $dest_dir/plugin.json"
}

uninstall_slug() {
    local slug="$1"
    if ! is_known_slug "$slug"; then
        echo "Error: refusing to uninstall unknown slug '$slug'" >&2
        exit 1
    fi
    local dest_dir="$PLUGINS_DIR/$slug"
    if [[ -d "$dest_dir" ]]; then
        rm -rf "$dest_dir"
        echo "Uninstalled $slug ($dest_dir)"
    else
        echo "Not installed: $slug"
    fi
}

if [[ $# -eq 0 ]]; then
    set -- --all
fi

SELECTED=()
UNINSTALL_MODE=0
INSTALL_MODE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --all)
            INSTALL_MODE=1
            SELECTED+=("${ALL_SLUGS[@]}")
            shift
            ;;
        --intl)
            INSTALL_MODE=1
            SELECTED+=("${INTL_SLUGS[@]}")
            shift
            ;;
        --cn)
            INSTALL_MODE=1
            SELECTED+=("${CN_SLUGS[@]}")
            shift
            ;;
        --audio)
            INSTALL_MODE=1
            SELECTED+=("${AUDIO_SLUGS[@]}")
            shift
            ;;
        --reading)
            INSTALL_MODE=1
            SELECTED+=("${READING_SLUGS[@]}")
            shift
            ;;
        --list)
            list_channels
            exit 0
            ;;
        --uninstall)
            UNINSTALL_MODE=1
            shift
            if [[ $# -eq 0 || "$1" == -* ]]; then
                echo "Error: --uninstall requires at least one channel slug" >&2
                exit 1
            fi
            while [[ $# -gt 0 && "$1" != -* ]]; do
                SELECTED+=("$1")
                shift
            done
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Error: unknown option '$1'" >&2
            usage >&2
            exit 1
            ;;
        *)
            INSTALL_MODE=1
            SELECTED+=("$1")
            shift
            ;;
    esac
done

if [[ "$UNINSTALL_MODE" -eq 1 && "$INSTALL_MODE" -eq 1 ]]; then
    echo "Error: --uninstall cannot be combined with install flags or positional slugs" >&2
    exit 1
fi

if [[ -z "${SCENA_SUPPORT_DIR:-}" && "$(uname -s)" != "Darwin" ]]; then
    echo "Note: installing into '$PLUGINS_DIR'. Ensure your platform Scena build discovers this directory (or set SCENA_SUPPORT_DIR)." >&2
fi

if [[ "$UNINSTALL_MODE" -eq 1 ]]; then
    SEEN_LIST=()
    for slug in "${SELECTED[@]}"; do
        already=0
        for seen in "${SEEN_LIST[@]+"${SEEN_LIST[@]}"}"; do
            if [[ "$seen" == "$slug" ]]; then
                already=1
                break
            fi
        done
        if [[ "$already" -eq 1 ]]; then
            continue
        fi
        uninstall_slug "$slug"
        SEEN_LIST+=("$slug")
    done
    exit 0
fi

mkdir -p "$PLUGINS_DIR"

# Deduplicate while preserving order.
INSTALLED_LIST=()
for slug in "${SELECTED[@]}"; do
    already=0
    for seen in "${INSTALLED_LIST[@]+"${INSTALLED_LIST[@]}"}"; do
        if [[ "$seen" == "$slug" ]]; then
            already=1
            break
        fi
    done
    if [[ "$already" -eq 1 ]]; then
        continue
    fi
    install_slug "$slug"
    INSTALLED_LIST+=("$slug")
done
