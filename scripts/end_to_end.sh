#!/usr/bin/env bash
# The whole thing on a real V100 with a 35 mm strip in the film holder (about 9 minutes, the scanner moves):
#   1. the CLI sees the scanner and its three units;
#   2. it previews the film and finds the frames; a second program that asks for the scanner meanwhile is refused, tries
#      again and gets it afterwards;
#   3. it scans frame 2 at 600 ppi, 48-bit, turned right: the file has the frame's size lying down and 16 bits;
#   4. an Epson correction reaches the driver: backlight correction makes the same frame clearly brighter;
#   5. above the optical resolution, Epson Scan's way: a square of frame 2 at 6400 ppi has twice the pixels of the same
#      square at 3200, says 6400 ppi in the file, and the same brightness;
#   6. the packaged app runs its self-test (the resolutions offered, preview, frames, a drawn area, one frame scanned)
#      and quits with 0.
# Results in a fresh folder it prints; nothing is written anywhere else.
#   bash scripts/end_to_end.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/cedarscan_e2e.XXXXXX")"
echo "results in $OUT"
swift build -c release >/dev/null
BIN="$(swift build -c release --show-bin-path)"
CLI_BIN="$BIN/cedarscan-cli"

# Every step with a time limit. On expiry it gets SIGTERM, so CedarScan cancels the scan and closes the scanner before
# exiting; killed outright, Epson's driver went on scanning for nobody and the scanner refused every program until it was
# switched off and on (21-dec).
limit() {
  local secs=$1; shift
  "$@" & local pid=$! t=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$t" -ge "$secs" ]; then
      echo "time limit ($secs s) reached: $*" >&2
      kill -TERM "$pid" 2>/dev/null; sleep 5; kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 124
    fi
    sleep 1; t=$((t + 1))
  done
  wait "$pid"
}
CLI() { limit 240 "$CLI_BIN" "$@"; }

CLI info > "$OUT/info.json"
python3 - "$OUT/info.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["is_v100"], f"not a V100: {d['scanner']}"
units = [u["unit"] for u in d["units"]]
assert units == [0, 1, 2], units
print(f"1. {d['scanner']}: units {units}")
PY

# meanwhile another program asks for the scanner: it is refused, tries again and gets it once the preview ends (D22)
CLI preview --source raw-film --out "$OUT/preview.png" > "$OUT/preview.json" & PREVIEW=$!
sleep 8
CLI info --wait 120 > "$OUT/busy.json" 2> "$OUT/busy.err"
wait "$PREVIEW"
python3 - "$OUT/busy.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
busy = [str(c) for n in (-47, -21345) for c in (n, 2**32 + n)]  # macOS writes the code without its sign
assert d["refusals"] and all(any(c in r for c in busy) for r in d["refusals"]), f"not refused as busy: {d['refusals']}"
assert d["is_v100"] and len(d["units"]) == 3, d
print(f"   a second program: refused {len(d['refusals'])} times while the preview had the scanner, then in")
PY
python3 - "$OUT/preview.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
f = [x for x in d["frames"] if x["has_content"]]
assert len(f) >= 2, f"{len(f)} frames with an image"
pitch = [b["cm"][1] - a["cm"][1] for a, b in zip(f, f[1:])]
assert all(3.6 < p < 4.1 or 7.3 < p < 8.1 for p in pitch), pitch
# a preview is a low-resolution look at the whole area, whatever resolution the driver last remembered
assert d["ppi"] <= 700, f"preview at {d['ppi']:.0f} ppi"
# frames are whole frames with a border by default: longer than the nominal 36 mm by the gap and 2 mm, wider than 24 mm
# when the holder shows more film
assert all(3.65 <= x["cm"][3] <= 4.3 for x in f), [x["cm"] for x in f]
print(f"2. preview {d['size_px']} at {d['ppi']:.0f} ppi: {len(f)} frames, pitch {[round(p, 2) for p in pitch]} cm, "
      f"frame {f[0]['cm'][2]:.2f} × {f[0]['cm'][3]:.2f} cm with its border")
PY

CLI scan --source raw-film --type color48 --resolution 600 --frames 2 --rotate right --prefix e2e_ --out "$OUT/scans" \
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
  CLI scan --source positive --type color24 --resolution 300 --frames 2 --format png --prefix "corr_${c}_" \
    --out "$OUT/corrections" "${extra[@]}" > "$OUT/corr_$c.json"
done
python3 - "$OUT" "$CLI_BIN" <<'PY'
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

# a 6 mm square in the middle of frame 2 at 3200 ppi (the optical resolution), at 6400 (the driver's own: when scanning it
# accepts every resolution up to 9600, its finer steps) and at 12800 (beyond the driver: CedarScan scans 3200 and enlarges ×4)
AREA="$(python3 -c 'import json,sys; x,y,w,h=json.load(open(sys.argv[1]))["frames"][1]["cm"]; print(f"{x+w/2-0.3:.3f},{y+h/2-0.3:.3f},0.6,0.6")' "$OUT/preview.json")"
for r in 3200 6400 12800; do
  CLI scan --source raw-film --type gray16 --resolution "$r" --area "$AREA" --prefix "up_${r}_" --out "$OUT/upsampling" \
    > "$OUT/up_$r.json"
done
python3 - "$OUT" "$CLI_BIN" <<'PY'
import json, subprocess, sys
out, cli = sys.argv[1], sys.argv[2]
v = {}
for r in (3200, 6400, 12800):
    rec = json.load(open(f"{out}/up_{r}.json"))["files"][0]
    f = rec["path"]
    s = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "dpiWidth", "-g", "bitsPerSample", f],
                       capture_output=True, text=True, check=True).stdout
    p = {l.split(":")[0].strip(): float(l.split(":")[1]) for l in s.splitlines()[1:]}
    p["mean"] = sum(json.loads(subprocess.run([cli, "stats", f], capture_output=True, text=True, check=True).stdout)["mean"]) / 3
    p["driver"] = rec["driver_ppi"]
    v[r] = p
a, b, c = v[3200], v[6400], v[12800]
assert (a["driver"], b["driver"], c["driver"]) == (3200, 6400, 3200), v  # 12800 is CedarScan's enlargement of a 3200 scan
for k, m in ((b, 2), (c, 4)):
    assert abs(k["pixelWidth"] - m * a["pixelWidth"]) <= 2 * m and abs(k["pixelHeight"] - m * a["pixelHeight"]) <= 2 * m, v
    assert abs(k["mean"] - a["mean"]) <= 0.03 and k["bitsPerSample"] == 16, v
assert [round(x["dpiWidth"]) for x in (a, b, c)] == [3200, 6400, 12800], v
# cross-check outside CedarScan: Epson's driver remembers the last resolution it was given; the last scan, 12800, must
# have reached it as 3200
d = subprocess.run(["defaults", "read", "com.epson.scanner.ica", "defXYResolutionKey"], capture_output=True, text=True)
if d.returncode == 0:
    assert int(d.stdout.strip()) == 3200, f"the driver was last given {d.stdout.strip()} ppi"
print(f"5. 6400 ppi by the driver: {b['pixelWidth']:.0f} px; 12800 ppi enlarged ×4 from 3200: {c['pixelWidth']:.0f} px "
      f"(3200: {a['pixelWidth']:.0f}); means {a['mean']:.3f} {b['mean']:.3f} {c['mean']:.3f}")
PY

APP="$(bash scripts/package.sh 2>/dev/null)"
limit 360 "$APP/Contents/MacOS/CedarScan" --self-test "$OUT/selftest.json" > "$OUT/app.log" 2>&1 || {
  echo "6. app self-test FAILED:"; cat "$OUT/selftest.json" 2>/dev/null || tail -5 "$OUT/app.log"; exit 1; }
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print('6. app self-test:', ', '.join(s['step'] for s in d['steps']))" "$OUT/selftest.json"
echo "end to end: ok"
