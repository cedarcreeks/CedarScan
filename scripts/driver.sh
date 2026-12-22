#!/usr/bin/env bash
# Builds CedarScan's own driver for the V100 (driver/, Rust) and prints the path of the program.
#   bash scripts/driver.sh              for this Mac
#   bash scripts/driver.sh installer    for people to download: Apple Silicon, and Intel too when Rust can build for it
#                                       (rustup target add x86_64-apple-darwin); without Intel, the app does not offer it there
# Without Rust (https://rustup.rs) it fails and says so; CedarScan works without this driver, with Epson's.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin"
command -v cargo >/dev/null || { echo "Rust is not installed: CedarScan's own driver cannot be built" >&2; exit 1; }
export CARGO_TARGET_DIR="$ROOT/.build/driver" MACOSX_DEPLOYMENT_TARGET=13.0
# the folder of whoever builds it does not travel in what people download
export RUSTFLAGS="--remap-path-prefix=$HOME=/home"
case "$(uname -m)" in arm64) here=aarch64 ;; *) here=x86_64 ;; esac
built=()
has() { [ "$1" = "$here" ] || rustup target list --installed 2>/dev/null | grep -x "$1-apple-darwin" >/dev/null; }
for a in $([ "${1:-}" = installer ] && echo aarch64 x86_64 || echo "$here"); do
    if ! has "$a"; then
        [ "$a" = x86_64 ] || { echo "Rust cannot build for $a here: rustup target add $a-apple-darwin" >&2; exit 1; }
        echo "the driver goes for Apple Silicon only: rustup target add $a-apple-darwin" >&2
        continue
    fi
    cargo build --release --locked --quiet --manifest-path "$ROOT/driver/Cargo.toml" --target "$a-apple-darwin" >&2
    built+=("$CARGO_TARGET_DIR/$a-apple-darwin/release/cedar-v100")
done
OUT="$CARGO_TARGET_DIR/cedar-v100"
lipo -create "${built[@]}" -output "$OUT"
if strings -a "$OUT" | grep -qF "$HOME"; then echo "the driver carries the path of this folder: $HOME" >&2; exit 1; fi
echo "$OUT"
