# scena-plugins-streaming

Standardized community `.webChannel` streaming plugin pack for **Scena** (macOS 26+).

Each channel is a declarative `plugin.json` manifest that Scena mounts automatically under **Streaming** in its native isolated `WKWebView` stage — with zero changes to Scena core.

## Included Channels (18)

### International Mainstream (10)
- `youtube` — YouTube
- `spotify` — Spotify
- `appletv` — Apple TV+
- `disneyplus` — Disney+
- `max` — Max
- `hulu` — Hulu
- `paramountplus` — Paramount+
- `crunchyroll` — Crunchyroll
- `twitch` — Twitch
- `mini4k` — Mini4K

### Chinese Domestic Mainstream (8)
- `bilibili` — Bilibili
- `iqiyi` — iQIYI
- `tencent-video` — Tencent Video
- `youku` — Youku
- `mgtv` — Mango TV
- `douyin` — Douyin
- `migu` — Migu Video
- `xigua` — Xigua Video

## Install

Install all 18 channels:

```bash
./scripts/install.sh --all
```

Or install by region or individual slug:

```bash
./scripts/install.sh --intl
./scripts/install.sh --cn
./scripts/install.sh youtube bilibili
./scripts/install.sh --list
./scripts/install.sh --uninstall mini4k
```

Manifests are copied to:

```text
~/Library/Application Support/Scena/Plugins/<slug>/plugin.json
```

`install.sh` never modifies `plugins-state.json`, `web-channels.json`, or other installed plugins.

## Verify

```bash
python3 tests/test_manifests.py
scena --plugins --json
```

## License

[MIT](LICENSE)
