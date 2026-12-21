#!/bin/bash
# The window's stalls with a saved film preview (no scanner, seconds): ten rounds of preview, margin and frame change.
# usage: [SLOW=1] scripts/lag.sh CedarScan.app [OUT_DIR]   (SLOW: on the efficiency cores)
# Fails if the run changes the person's own settings, or if a stretch's median stall passes 100 ms.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$1"; OUT="${2:-$(mktemp -d)}"; mkdir -p "$OUT"
ID=io.github.cedarcreeks.CedarScan
kept() { defaults export "$ID" - | python3 -c 'import plistlib,sys; d=plistlib.loads(sys.stdin.buffer.read()); print({k: d.get(k) for k in ("settings","folder","frameCrop")})'; }
before="$(kept)"
timeout -s TERM 90 ${SLOW:+taskpolicy -b} "$APP/Contents/MacOS/CedarScan" --lag-test "$PWD/fixtures/v100_strip_preview_raw_colour_300ppi.png" "$OUT/lag.json" > "$OUT/app.log" 2>&1
[ "$before" = "$(kept)" ] || { echo "the test changed the person's settings: $(kept)" >&2; exit 1; }
python3 - "$OUT/lag.json" <<'PY'
import json, statistics as st, sys
r = next(s for s in json.load(open(sys.argv[1]))["steps"] if s["step"] == "lag")
bad = []
if r["calibration_ms"] < 250: sys.exit(f"the meter saw {r['calibration_ms']} ms of a 300 ms stall")
for k in ("cpu_ms", "show", "searches", "detect", "preview", "margin", "focus"):
    v = [x[k] for x in r["rounds"]]
    print(f"{k:8} median {st.median(v):5.0f}  max {max(v):4}  {v}")
    if k in ("preview", "margin", "focus") and st.median(v) > 100: bad.append(k)
print("active", sum(x["active"] for x in r["rounds"]), "visible", sum(x["visible"] for x in r["rounds"]), "frames", r["frames"], "detail", sum(x["detail"] for x in r["rounds"]))
sys.exit(f"over 100 ms: {bad}" if bad else 0)
PY
