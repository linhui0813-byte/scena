#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
RAW_OUT="${SCENA_LINUX_OUT:-$ROOT/apps/linux/build}"
if command -v realpath >/dev/null 2>&1; then
  OUT_DIR="$(realpath -m "$RAW_OUT")"
else
  OUT_DIR="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$RAW_OUT")"
fi

# Guard against destructive rm -rf when SCENA_LINUX_OUT points at or contains repo root / source plugins dir
# (including symlinked checkout paths).
SRC_PLUGINS="$ROOT/plugins/streaming/channels"
case "$OUT_DIR" in
  "/"|"$HOME"|"$ROOT"|"$ROOT/plugins"|"$ROOT/plugins/streaming"|"$SRC_PLUGINS")
    echo "ERROR: refusing unsafe SCENA_LINUX_OUT='$OUT_DIR'" >&2
    exit 1
    ;;
esac
if [[ -e "$OUT_DIR" && ( "$OUT_DIR" -ef "$ROOT" || "$OUT_DIR" -ef "$ROOT/plugins" || "$OUT_DIR" -ef "$ROOT/plugins/streaming" || "$OUT_DIR" -ef "$SRC_PLUGINS" ) ]]; then
  echo "ERROR: refusing symlinked/aliased SCENA_LINUX_OUT='$OUT_DIR'" >&2
  exit 1
fi
if [[ "$SRC_PLUGINS/" == "$OUT_DIR/"* || "$OUT_DIR/" == "$SRC_PLUGINS/"* ]]; then
  echo "ERROR: SCENA_LINUX_OUT='$OUT_DIR' overlaps source plugins directory '$SRC_PLUGINS'" >&2
  exit 1
fi
mkdir -p "$OUT_DIR"

echo "==> [1/5] Building Rust core (libscena_core.so)"
cargo build --release --manifest-path "$ROOT/core/Cargo.toml"
cp -f "$ROOT/core/target/release/libscena_core.so" "$OUT_DIR/libscena_core.so"

echo "==> [2/5] Staging bundled streaming channel manifests"
mkdir -p "$OUT_DIR/plugins/streaming"
rm -rf "$OUT_DIR/plugins/streaming/channels"
cp -a "$SRC_PLUGINS" "$OUT_DIR/plugins/streaming/channels"
if [[ -f "$ROOT/scripts/install-linux-cef.sh" ]]; then
  cp -f "$ROOT/scripts/install-linux-cef.sh" "$OUT_DIR/scena-install-cef"
  chmod +x "$OUT_DIR/scena-install-cef"
fi

echo "==> [3/5] Building PureGoTK Go frontend (CGO_ENABLED=0) & running go test ./..."
(
  cd "$ROOT/apps/linux"
  CGO_ENABLED=0 go build -trimpath -o "$OUT_DIR/scena-gtk" ./cmd/scena-gtk
  ln -sf scena-gtk "$OUT_DIR/scena-linux"
  SCENA_CORE_SO="$OUT_DIR/libscena_core.so" CGO_ENABLED=0 go test -count=1 ./...
)

echo "==> [4/5] Building scena-cef-helper & tests"
CMAKE_BIN="$(command -v cmake || true)"
if [[ -z "$CMAKE_BIN" ]] && command -v mise >/dev/null 2>&1; then
  CMAKE_BIN="$(mise which cmake 2>/dev/null || true)"
fi
if [[ -z "$CMAKE_BIN" ]]; then
  echo "ERROR: cmake is required to build scena-cef-helper and its tests." >&2
  exit 1
fi
CEF_ARGS=()
if [[ -n "${CEF_ROOT:-}" ]]; then
  CEF_ARGS=("-DCEF_ROOT=$CEF_ROOT")
elif [[ -f "$HOME/scena-deps/cef/Release/libcef.so" ]]; then
  CEF_ARGS=("-DCEF_ROOT=$HOME/scena-deps/cef")
fi
# Remove stale helper binaries before building so missing libcef.so can never pass silently.
rm -f "$OUT_DIR/scena-cef-helper" "$OUT_DIR/cef-helper/scena-cef-helper"
BUILD_MARKER=""
SMOKE_TMP=""
BROADWAY_PID=""
cleanup() {
  if [[ -n "$BROADWAY_PID" ]]; then
    kill "$BROADWAY_PID" 2>/dev/null || true
    wait "$BROADWAY_PID" 2>/dev/null || true
    BROADWAY_PID=""
  fi
  if [[ -n "$SMOKE_TMP" ]]; then
    rm -rf "$SMOKE_TMP"
  fi
  if [[ -n "$BUILD_MARKER" ]]; then
    rm -f "$BUILD_MARKER"
  fi
}
trap cleanup EXIT
BUILD_MARKER="$(mktemp)"
"$CMAKE_BIN" -S "$ROOT/apps/linux/cef-helper" -B "$OUT_DIR/cef-helper" -DCMAKE_BUILD_TYPE=Release ${CEF_ARGS[@]+"${CEF_ARGS[@]}"}
"$CMAKE_BIN" --build "$OUT_DIR/cef-helper" -j"$(nproc 2>/dev/null || echo 4)"
if [[ -f "$OUT_DIR/cef-helper/scena-cef-helper" ]]; then
  if [[ ! "$OUT_DIR/cef-helper/scena-cef-helper" -nt "$BUILD_MARKER" && ! "$OUT_DIR/cef-helper/scena-cef-helper" -ef "$BUILD_MARKER" ]]; then
    echo "ERROR: scena-cef-helper appears stale (older than build start marker)." >&2
    exit 1
  fi
  cp -f "$OUT_DIR/cef-helper/scena-cef-helper" "$OUT_DIR/scena-cef-helper"
  # Copy CEF runtime assets (zero Widevine binaries) so libcef resolves icudtl.dat/pak/locales next to executable without absolute symlinks.
  CEF_STAGE="${CEF_ROOT:-$HOME/scena-deps/cef}"
  if [[ -d "$CEF_STAGE/Resources" ]]; then
    for f in "$CEF_STAGE/Resources/"* "$CEF_STAGE/Release/libcef.so" "$CEF_STAGE/Release/v8_context_snapshot.bin" "$CEF_STAGE/Release/libvk_swiftshader.so" "$CEF_STAGE/Release/libvulkan.so.1" "$CEF_STAGE/Release/vk_swiftshader_icd.json"; do
      if [[ -e "$f" ]]; then
        base="$(basename "$f")"
        dst="$OUT_DIR/$base"
        if [[ -e "$dst" ]]; then
          src_real="$(readlink -f "$f" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$f")"
          dst_real="$(readlink -f "$dst" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$dst")"
          src_parent="$(readlink -f "$(dirname "$f")" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$(dirname "$f")")"
          dst_parent="$(readlink -f "$OUT_DIR" 2>/dev/null || python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$OUT_DIR")"
          if [[ "$src_parent" == "$dst_parent" || ( ! -L "$dst" && "$src_real" == "$dst_real" ) ]]; then
            continue
          fi
        fi
        rm -rf "$dst" && cp -aL "$f" "$OUT_DIR/"
      fi
    done
  fi
elif [[ ${#CEF_ARGS[@]} -gt 0 ]]; then
  echo "ERROR: CEF_ROOT was provided but freshly built scena-cef-helper binary was not produced." >&2
  exit 1
elif [[ "${SCENA_REQUIRE_CEF:-0}" == "1" ]]; then
  echo "ERROR: SCENA_REQUIRE_CEF=1 but scena-cef-helper was not built (CEF_ROOT / libcef.so missing)." >&2
  exit 1
fi
if find "$OUT_DIR" -maxdepth 1 -type l -lname '/*' | grep -q .; then
  echo "ERROR: absolute symlink found in $OUT_DIR" >&2
  exit 1
fi
"$OUT_DIR/cef-helper/scena_cef_helper_tests"

echo "==> [5/5] Headless startup smoke test (EXIT=0, zero SIGSEGV/fatal stderr)"
if [[ "${SCENA_SKIP_SMOKE:-0}" != "1" ]]; then
  SMOKE_TMP="$(mktemp -d)"
  SMOKE_PNG="$SMOKE_TMP/smoke.png"
  SMOKE_ERR="$SMOKE_TMP/smoke.err"
  BROADWAY_PID=""
  if command -v gtk4-broadwayd >/dev/null 2>&1; then
    gtk4-broadwayd :5 >/dev/null 2>&1 &
    BROADWAY_PID=$!
    sleep 0.5
    set +e
    XDG_CONFIG_HOME="$SMOKE_TMP/cfg" XDG_DATA_HOME="$SMOKE_TMP/data" XDG_CACHE_HOME="$SMOKE_TMP/cache" \
      GDK_BACKEND=broadway BROADWAY_DISPLAY=:5 \
      SCENA_CORE_SO="$OUT_DIR/libscena_core.so" \
      SCENA_PLUGINS_DIR="$OUT_DIR/plugins" \
      timeout 12s "$OUT_DIR/scena-gtk" --demo --snapshot "$SMOKE_PNG" --snapshot-delay-ms 900 >/dev/null 2>"$SMOKE_ERR"
    SMOKE_RC=$?
    set -e
    kill "$BROADWAY_PID" 2>/dev/null || true
    wait "$BROADWAY_PID" 2>/dev/null || true
    BROADWAY_PID=""
  elif [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then
    set +e
    XDG_CONFIG_HOME="$SMOKE_TMP/cfg" XDG_DATA_HOME="$SMOKE_TMP/data" XDG_CACHE_HOME="$SMOKE_TMP/cache" \
      SCENA_CORE_SO="$OUT_DIR/libscena_core.so" \
      SCENA_PLUGINS_DIR="$OUT_DIR/plugins" \
      timeout 12s "$OUT_DIR/scena-gtk" --demo --snapshot "$SMOKE_PNG" --snapshot-delay-ms 900 >/dev/null 2>"$SMOKE_ERR"
    SMOKE_RC=$?
    set -e
  else
    echo "ERROR: neither gtk4-broadwayd nor WAYLAND_DISPLAY/DISPLAY available for startup smoke." >&2
    exit 1
  fi
  if [[ "$SMOKE_RC" -ne 0 ]]; then
    echo "ERROR: startup smoke exited with code $SMOKE_RC" >&2
    cat "$SMOKE_ERR" >&2 || true
    exit 1
  fi
  if grep -Eqi '(SIGSEGV|SIGABRT|panic:|fatal error|segmentation fault)' "$SMOKE_ERR"; then
    echo "ERROR: fatal crash signature in startup smoke stderr:" >&2
    cat "$SMOKE_ERR" >&2
    exit 1
  fi
  if [[ ! -s "$SMOKE_PNG" ]]; then
    echo "ERROR: startup smoke produced no PNG at $SMOKE_PNG" >&2
    cat "$SMOKE_ERR" >&2 || true
    exit 1
  fi
  echo "OK: startup smoke passed (exit=0, $(wc -c < "$SMOKE_PNG") bytes PNG)"
fi

echo "OK: Built Scena Linux artifacts in $OUT_DIR"
ls -lh "$OUT_DIR"
