#!/usr/bin/env bash
# The whole thing on a real V100 with a 35 mm strip in the film holder (about 3 minutes, the scanner moves):
#   1. the CLI sees the scanner and its three units;
#   2. it previews the film and finds the frames;
#   3. it scans frame 2 at 600 ppi, 48-bit, turned right: the file has the frame's size lying down and 16 bits;
#   4. an Epson correction reaches the driver: backlight correction makes the same frame clearly brighter;
#   5. the packaged app runs its self-test (preview, frames, a drawn area, one frame scanned) and quits with 0.
# Results in a fresh folder it prints; nothing is written anywhere else.
#   bash scripts/end_to_end.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/v100scan_e2e.XXXXXX")"
echo "results in $OUT"
swift build -c release >/dev/null
BIN="$(swift build -c release --show-bin-path)"
CLI="$BIN/v100scan-cli"

"$CLI" info > "$OUT/info.json"
python3 - "$OUT/info.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["is_v100"], f"not a V100: {d['scanner']}"
units = [u["unit"] for u in d["units"]]
assert units == [0, 1, 2], units
print(f"1. {d['scanner']}: units {units}")
PY

"$CLI" preview --source raw-film --out "$OUT/preview.png" > "$OUT/preview.json"
python3 - "$OUT/preview.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
f = [x for x in d["frames"] if x["has_content"]]
assert len(f) >= 2, f"{len(f)} frames with an image"
pitch = [b["cm"][1] - a["cm"][1] for a, b in zip(f, f[1:])]
assert all(3.6 < p < 4.1 or 7.3 < p < 8.1 for p in pitch), pitch
print(f"2. preview {d['size_px']} at {d['ppi']:.0f} ppi: {len(f)} frames, pitch {[round(p, 2) for p in pitch]} cm")
PY

"$CLI" scan --source raw-film --type color48 --resolution 600 --frames 2 --rotate right --prefix e2e_ --out "$OUT/scans" \
  > "$OUT/scan.json"
python3 - "$OUT/scan.json" <<'PY'
import json, subprocess, sys
d = json.load(open(sys.argv[1]))
assert len(d["files"]) == 1, d
f = d["files"][0]
props = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "bitsPerSample", f["path"]],
                       capture_output=True, text=True, check=True).stdout
v = {l.split(":")[0].strip(): int(l.split(":")[1]) for l in props.splitlines()[1:]}
cm = f["cm"]
ew, eh = round(cm[2] / 2.54 * 600), round(cm[3] / 2.54 * 600)
assert abs(v["pixelWidth"] - eh) <= 3 and abs(v["pixelHeight"] - ew) <= 3, ("not turned", v, ew, eh)
assert v["bitsPerSample"] == 16, v
print(f"3. frame 2 scanned and turned right: {v['pixelWidth']}×{v['pixelHeight']} px, 16 bits, {d['seconds']} s")
PY

for c in none backlight; do
  extra=(); [ "$c" = backlight ] && extra=(--backlight 3)
  "$CLI" scan --source positive --type color24 --resolution 300 --frames 2 --format png --prefix "corr_${c}_" \
    --out "$OUT/corrections" "${extra[@]}" > "$OUT/corr_$c.json"
done
python3 - "$OUT" "$CLI" <<'PY'
import json, subprocess, sys
out, cli = sys.argv[1], sys.argv[2]
mean = {}
for c in ["none", "backlight"]:
    f = json.load(open(f"{out}/corr_{c}.json"))["files"][0]["path"]
    mean[c] = sum(json.loads(subprocess.run([cli, "stats", f], capture_output=True, text=True, check=True).stdout)["mean"]) / 3
# measured at 600 ppi on a colour negative strip: 0.31 without, 0.59 with high backlight correction
assert mean["backlight"] - mean["none"] > 0.1, mean
print(f"4. backlight correction reaches the driver: mean {mean['none']:.2f} → {mean['backlight']:.2f}")
PY

APP="$(bash scripts/package.sh 2>/dev/null)"
"$APP/Contents/MacOS/V100Scan" --self-test "$OUT/selftest.json" > "$OUT/app.log" 2>&1 || {
  echo "5. app self-test FAILED:"; cat "$OUT/selftest.json" 2>/dev/null || tail -5 "$OUT/app.log"; exit 1; }
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print('5. app self-test:', ', '.join(s['step'] for s in d['steps']))" "$OUT/selftest.json"
echo "end to end: ok"
