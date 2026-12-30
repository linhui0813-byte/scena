#!/usr/bin/env bash
set -euo pipefail

# Build shared Rust core before running Swift tests so ScenaCoreBridge can dlopen libscena_core.dylib.
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"

echo "Building scena_core (release)..."
cargo build --release --manifest-path "$REPO_ROOT/core/Cargo.toml"

echo "Running Rust core tests..."
cargo test --manifest-path "$REPO_ROOT/core/Cargo.toml"

echo "Running Swift tests..."
swift test --package-path "$REPO_ROOT/apps/apple" --no-parallel "$@"
