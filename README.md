# Scena

Native multi-platform modular media player and streaming stage with a typed Plugin System and unified Web Channels (`scenaplayer.com`, macOS bundle ID `com.scenaplayer.app`, version `0.1.2 (3)`).

- **macOS (`apps/apple/`):** Pure SwiftUI macOS 26/27 Liquid Glass shell (`AVFoundation` + optional `libmpv`, isolated `WKWebView` web channels). Signed with Developer ID (`XIAOLAI LI`).
- **Windows (`apps/windows/`):** Native Fluent 2 WinUI 3 (Windows App SDK 1.8) + `libmpv` + isolated per-channel **WebView2**. Distributed as self-signed `arm64` and `x64` packages.
- **Linux (`apps/linux/`):** Native GNOME GTK 4 / Libadwaita (`PureGoTK`, `CGO_ENABLED=0` Go) + `libmpv` + isolated **CEF helper** (zero bundled Widevine/CDM binaries). Distributed as a self-signed `x86_64` tarball.

Shared contracts live in `contracts/` and generate Swift/XCStrings, WinUI XAML/C#/RESW, GTK CSS/PO, and Rust defaults via Spina (`core/` holds the shared Rust kernel).

## Install

### macOS (Homebrew)

```sh
brew install --cask xiaolai/tap/scena
```

Requires macOS 26 (Tahoe) on Apple Silicon (`arm64`). Installs `Scena.app` and links the `scena` CLI.

### Linux (`x86_64`, self-signed)

Download `scena-0.1.2-linux-x86_64.tar.gz`, `scena-0.1.2-linux-x86_64.tar.gz.sig`, and `scena-0.1.2-linux-selfsigned.pub` from [GitHub Releases](https://github.com/xiaolai/scena/releases):

```sh
openssl dgst -sha256 -verify scena-0.1.2-linux-selfsigned.pub \
  -signature scena-0.1.2-linux-x86_64.tar.gz.sig \
  scena-0.1.2-linux-x86_64.tar.gz
tar -xzf scena-0.1.2-linux-x86_64.tar.gz
```

### Windows (`arm64` / `x64`, self-signed)

Download `Scena-0.1.2-windows-arm64.zip` (or `Scena-0.1.2-windows-x64.zip`) and `Scena-Windows-SelfSigned.cer` from [GitHub Releases](https://github.com/xiaolai/scena/releases). Verify the archive against `SHA256SUMS.txt` and optionally inspect the Authenticode signature against `Scena-Windows-SelfSigned.cer` before extracting and launching `Scena.Windows.exe`.

## Architecture & Modules

- **`core/`** — shared Rust microkernel (`libscena_core`) for cross-platform navigation policy, history parsing, ratings, and defaults.
- **`apps/apple/`** —
  - **`ScenaDesignSystem`** — Spina-generated DTCG tokens, `en` / `zh-Hans` localization, and native macOS 26/27 Liquid Glass components.
  - **`ScenaEngine`** — playback microkernel (`AVFoundationBackend`, dynamic `LibMPVBackend`, audio DSP, output device routing, sleep timer, `.srt` / `.vtt` / `.ass` / `.ssa` subtitles, `WatchHistoryStore`).
  - **`ScenaPluginSDK`** — capability plugin host (`LibraryPlugin`, `PodcastsPlugin`, `TubeWallPlugin`, `WebChannelsPlugin`, `ExternalStdioPlugin` JSON-RPC 2.0 host).
  - **`WebChannelCore` / `StreamingChannelsPlugin`** — single canonical `WebChannelsPlugin` owning `WebChannelCatalogStore` (`channels-state.json`), `WebChannelSessionPool`, and `WebChannelPreferencesStore`, with one-time non-destructive migration from legacy `plugins-state.json`.
  - **`RatingsCore`** — local IMDb SQLite ratings index, cache store, opt-in Douban lookup, TMDb client, and streaming availability lookup.
  - **`ScenaApp`** — SwiftUI shell with split **Channels** and **Plugins** Settings tabs, AirPlay routing, `scena://route/<id>` deep links, and full CLI parity (`scena plugin`, `scena channel`, `--doctor --json`).
- **`apps/windows/`** — WinUI 3 client + `Scena.Windows.Tests`.
- **`apps/linux/`** — GTK 4 / Libadwaita Go client + `cef-helper`.
- **`plugins/`** — 29 public streaming/listening/reading channel manifests (`Watching`, `Listening`, `Reading`) plus the `yt-dlp` JSON-RPC stdio plugin.

## Netflix poster ratings on macOS

1. In **Settings → General → IMDb Ratings Index**, select **Download IMDb Ratings** if the index is missing.
2. Open **Settings → Channels → Netflix → Configure** and enable **Show IMDb Ratings on Posters**.

Scena shows the IMDb score and vote count on nearby posters as you browse. A red check indicates a verified title match. A dark question mark indicates an unconfirmed match. Ambiguous titles stay blank. The toolbar continues to show the selected title’s rating during playback.

This option starts off and pauses in Secret mode. Scores and vote counts come from the local index. To find the matching IMDb ID, Scena may send a title to IMDb’s suggestions service. For titles containing Chinese characters, it may also request the public Netflix title page by ID without your signed-in cookies. Poster lookups do not add entries to watch history.

## Common Commands

```sh
# Rust core & Swift tests
./scripts/test.sh
cargo test --manifest-path core/Cargo.toml

# Plugin manifest & helper tests
python3 -m unittest discover -s plugins/streaming/tests -v
python3 -m unittest discover -s plugins/yt-dlp/tests -v

# Build macOS app bundle (Developer ID + Hardened Runtime)
./scripts/build-app.sh

# Build Linux package & run headless smoke check
./scripts/build-linux.sh

# Verify Spina generated outputs
spina gen --check --dir .
```

## CLI Quick Reference

```sh
scena --version
scena --doctor --json
scena plugin list --json
scena channel list --json
scena channel enable <channel-id>
scena channel disable <channel-id>
```

## License

Licensed under the [MIT License](LICENSE).
