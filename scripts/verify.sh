#!/usr/bin/env bash
# What runs before every commit, without a scanner: build everything, the CedarScanKit checks, the CLI answering, and the
# tests of CedarScan's own driver (driver/), which the checks then use as the window does. Without Rust, these are skipped.
#   bash scripts/verify.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
t0=$(date +%s)
# what the tools leave in the temporary folder (SwiftPM, one per run) goes away with this one
TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/cedarscan-verify.XXXXXX")"
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
swift build -c release 2>&1 | grep -E "error|warning: |Compiling|Build complete" | grep -v "^\[" | tail -5
BIN="$(swift build -c release --show-bin-path)"
if CEDAR_V100="$(bash scripts/driver.sh)"; then
    export CEDAR_V100
    PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin" CARGO_TARGET_DIR="$ROOT/.build/driver" \
        cargo test --locked --quiet --manifest-path driver/Cargo.toml 2>&1 | grep -E "^test result|FAILED|panicked|^error" \
        | awk '/^test result: ok/ { n += $4; next } { print; bad = 1 } END { print "driver: " n " tests"; exit bad || !n }'
fi
"$BIN/CedarScanChecks"
out=$("$BIN/cedarscan-cli" 2>&1 || true)
case "$out" in *"usage: cedarscan-cli"*) echo "cli: answers with its usage";; *) echo "cli: no usage text: $out"; exit 1;; esac
echo "verify: ok in $(( $(date +%s) - t0 )) s"
