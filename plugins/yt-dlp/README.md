# scena-plugin-ytdlp

A standalone, zero-dependency external stdio plugin for **Scena** that integrates `.info.json` metadata sidecars and `yt-dlp` URL resolution for everyday platforms such as YouTube, Vimeo, Bilibili, and Twitch.

## Features

- **Source Metadata (`Source`):** Displays channel/uploader, formatted upload date, video resolution, and a clickable webpage link (validated `http`/`https` only).
- **Chapters (`Chapters`):** Turns `chapters` entries from `.info.json` sidecars or `url.resolve` responses into clickable seekable timestamps.
- **Most Replayed (`Most Replayed` + HUD curve):** Renders a normalized `timelineCurve` overlay above the scrubber and groups distinct peaks chronologically, clamping exaggerated intro spikes (`> 1.35×` remaining max) for readability.
- **Direct URL Streaming (`urlResolver`):** Resolves `http`/`https` watch URLs in Scena's **Open URL…** (`⌘U`) sheet or CLI (`scena https://...`) via your locally installed `yt-dlp` binary, forwarding `User-Agent` / `Referer` headers and reusing resolved chapters, metadata, and curves without re-inspecting.

## Requirements

- **Scena** (macOS 26+)
- **Python 3** (standard library only — no `pip` dependencies)
- Optional for `Open URL…` streaming: [`yt-dlp`](https://github.com/yt-dlp/yt-dlp)
  ```bash
  brew install yt-dlp
  ```
  Local `.info.json` sidecar inspection works offline even when `yt-dlp` is not installed.

## Install

```bash
./scripts/install.sh
```

This installs `plugin.json` and `bin/scena-ytdlp` into:

```text
~/Library/Application Support/Scena/Plugins/yt-dlp/
```

If an older `replay-heatmap` plugin directory exists in the same folder, `install.sh` removes it to avoid duplicate timeline overlays.

Verify discovery in Scena:

```bash
scena --plugins --json
```

## Protocol

Implements JSON-RPC 2.0 over `stdin`/`stdout`:

- **`media.inspect`** — Reads only the exact sibling `<video-stem>.info.json` file (no parent-directory scanning, no network requests). Returns `{}` when no sidecar or supported metadata is present.
- **`url.resolve`** — Validates `http`/`https` URLs, invokes `yt-dlp --no-playlist --dump-json` with `shell=False` and no browser cookies by default, and returns `streamURL`, `title`, `duration`, sanitized `httpHeaders`, `overlay`, and grouped `inspector` sections.

## Privacy & Security

- Zero bundled third-party Python packages.
- Strict `http`/`https` URL validation and CR/LF header sanitization.
- No browser cookie extraction or bot-check bypassing by default.
- Never scans directories outside the exact sibling `<video-stem>.info.json` sidecar.

## Testing

```bash
python3 -m unittest discover -s tests -v
```

## License

[MIT](LICENSE)
