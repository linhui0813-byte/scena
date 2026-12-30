# Scena Public Plugins

Developed public extensions bundled inside the Scena repository. Private plugins stay strictly outside this repository.

## Included Plugins

- **`yt-dlp/`** (`com.scenaplayer.plugin.ytdlp`) — External JSON-RPC (`external-stdio`) plugin providing URL stream resolution via `yt-dlp`, chapters, and `.info.json` Most Replayed curve metadata.
- **`streaming/`** (`com.scenaplayer.plugin.*`) — 18 declarative `.webChannel` manifests for international and Chinese domestic streaming services (YouTube, Spotify, Apple TV+, Disney+, Max, Hulu, Paramount+, Crunchyroll, Twitch, Mini4K, Bilibili, iQIYI, Tencent Video, Youku, Mango TV, Douyin, Migu Video, Xigua Video).

## Install All Public Plugins

```bash
./plugins/install-all.sh
```

This installs both `yt-dlp` and all 18 streaming channel manifests into `~/Library/Application Support/Scena/Plugins/` while preserving `plugins-state.json`, `web-channels.json`, and any private/third-party plugins already installed.

## Tests

```bash
python3 -m unittest discover -s plugins/yt-dlp/tests
python3 plugins/streaming/tests/test_manifests.py
```
