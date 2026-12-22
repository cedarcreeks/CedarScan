#!/usr/bin/env bash
# The scanner switched off halfway through a scan and on again, with a person at its button (about 4 minutes, the scanner
# moves; nothing on the glass is needed). It says aloud when, in Spanish; with each driver the window must say it, leave no
# half-made file, find the scanner by itself when it is back, and scan (D26).
#   bash scripts/power_off.sh [voice]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/power_off"; rm -rf "$OUT"; mkdir -p "$OUT"
APP="$(bash scripts/package.sh 2>/dev/null)"
VOICE="${1:-Mónica}"
speak() { say -v "$VOICE" "$1" || say "$1"; }
RC=0
timeout -s TERM -k 10 600 "$APP/Contents/MacOS/CedarScan" --power-test "$OUT/report.json" 2> "$OUT/app.log" | while read -r line; do
    echo "$(date +%H:%M:%S) $line"
    case "$line" in
        OFF) speak "Desenchufa el escáner ahora." ;;
        ON) speak "Ya puedes enchufarlo." ;;
        END) speak "Hemos terminado. Gracias." ;;
    esac
done || RC=$?
python3 -c '
import json, sys
r = json.load(open(sys.argv[1]))
for s in r["steps"]: print("  " + ", ".join(f"{k}={v}" for k, v in s.items()))
sys.exit(0 if r["pass"] else "power_off: FAILS")' "$OUT/report.json"
[ "$RC" = 0 ] && echo "power_off: ok"
