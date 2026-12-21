#!/usr/bin/env bash
# What runs before every commit, without a scanner: build everything, the V100Kit checks, and the CLI answering.
#   bash scripts/verify.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
t0=$(date +%s)
swift build -c release 2>&1 | grep -E "error|warning: |Compiling|Build complete" | grep -v "^\[" | tail -5
BIN="$(swift build -c release --show-bin-path)"
"$BIN/V100Checks"
out=$("$BIN/v100scan-cli" 2>&1 || true)
case "$out" in *"usage: v100scan-cli"*) echo "cli: answers with its usage";; *) echo "cli: no usage text: $out"; exit 1;; esac
echo "verify: ok in $(( $(date +%s) - t0 )) s"
