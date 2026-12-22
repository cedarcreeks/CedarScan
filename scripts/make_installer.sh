#!/usr/bin/env bash
# Builds what people download from the Releases page, in dist/:
#   CedarScan.dmg   open it and drag CedarScan to Applications (the installer the README points to)
#   CedarScan.zip   the same app, zipped (the version is in the app and in the release; a name without it keeps the
#                   README's link to the latest one working)
# The app runs on Apple Silicon and on Intel Macs (one universal executable, built for each and joined with lipo), and
# every build is checked before it is packed: both slices present, the signature valid, and the checks of each slice
# run (the Intel one under Rosetta, when it is installed). Prints the files and their SHA-256.
#   bash scripts/make_installer.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(cat "$ROOT/VERSION")"
DIST="$ROOT/dist"
WORK="$(mktemp -d)"
cleanup() { hdiutil detach "$WORK/mnt" -quiet 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
cd "$ROOT"

# 1. each architecture in its own build folder (the everyday .build stays untouched)
for a in arm64 x86_64; do
    swift build -c release --triple "$a-apple-macosx13.0" --scratch-path "$ROOT/.build/installer-$a" \
        --product CedarScan >&2
    swift build -c release --triple "$a-apple-macosx13.0" --scratch-path "$ROOT/.build/installer-$a" \
        --product CedarScanChecks >&2
done
# where swift put them, asked to swift (the folder differs between build systems)
bin() {
    echo "$(swift build -c release --triple "$1-apple-macosx13.0" --scratch-path "$ROOT/.build/installer-$1" --show-bin-path)/$2"
}
for a in arm64 x86_64; do
    [ "$(lipo -archs "$(bin $a CedarScan)")" = "$a" ] || { echo "the $a build is not $a: $(lipo -archs "$(bin $a CedarScan)")" >&2; exit 1; }
done

# 2. the checks of each slice: the Intel one under Rosetta (skipped, and said, without it)
"$(bin arm64 CedarScanChecks)" | tail -1 >&2
if arch -x86_64 /usr/bin/true 2>/dev/null; then
    arch -x86_64 "$(bin x86_64 CedarScanChecks)" | tail -1 >&2
else
    echo "Rosetta is not installed: the Intel checks did not run" >&2
fi

# 3. one universal executable, in the app, with the driver for the V100
CEDAR_V100="$(bash "$ROOT/scripts/driver.sh" installer)"
export CEDAR_V100
lipo -create "$(bin arm64 CedarScan)" "$(bin x86_64 CedarScan)" -output "$WORK/CedarScan"
APP="$(CEDARSCAN_BINARY="$WORK/CedarScan" CEDARSCAN_APP="$WORK/app/CedarScan.app" bash "$ROOT/scripts/package.sh")"
archs="$(lipo -archs "$APP/Contents/MacOS/CedarScan")"
case "$archs" in *arm64*x86_64*|*x86_64*arm64*) ;; *) echo "the app is not universal: $archs" >&2; exit 1 ;; esac
codesign --verify --strict "$APP"
# the driver answers on each architecture (with nothing asked, its usage: it does not touch USB)
answers() { local said; said="$("$@" 2>&1 || true)"; case "$said" in *"usage: cedar-v100"*) ;; *) echo "the driver does not answer: $said" >&2; exit 1 ;; esac; }
answers "$APP/Contents/MacOS/cedar-v100"
driver="$(lipo -archs "$APP/Contents/MacOS/cedar-v100")"
case "$driver" in *x86_64*) if arch -x86_64 /usr/bin/true 2>/dev/null; then answers arch -x86_64 "$APP/Contents/MacOS/cedar-v100"; fi ;; esac

# 4. the disk image: the app and a link to Applications, nothing else
mkdir -p "$DIST" "$WORK/dmg"
ditto "$APP" "$WORK/dmg/CedarScan.app"
ln -s /Applications "$WORK/dmg/Applications"
DMG="$DIST/CedarScan.dmg"
rm -f "$DMG"
hdiutil create -volname "CedarScan $VERSION" -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO -quiet "$DMG"

# 5. what someone gets when they open it
mkdir -p "$WORK/mnt"
hdiutil attach "$DMG" -readonly -nobrowse -quiet -mountpoint "$WORK/mnt"
[ "$(readlink "$WORK/mnt/Applications")" = /Applications ] || { echo "the disk image has no Applications link" >&2; exit 1; }
codesign --verify --strict "$WORK/mnt/CedarScan.app"
got="$(lipo -archs "$WORK/mnt/CedarScan.app/Contents/MacOS/CedarScan")"
[ "$got" = "$archs" ] || { echo "the app in the disk image differs: $got" >&2; exit 1; }
cmp -s "$WORK/mnt/CedarScan.app/Contents/MacOS/CedarScan" "$APP/Contents/MacOS/CedarScan" \
    || { echo "the executable in the disk image is not the one built" >&2; exit 1; }
answers "$WORK/mnt/CedarScan.app/Contents/MacOS/cedar-v100"
hdiutil detach "$WORK/mnt" -quiet

# 6. the same app, zipped
ZIP="$DIST/CedarScan.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "app: $archs; driver for the V100: $driver; version $VERSION" >&2
shasum -a 256 "$DMG" "$ZIP"
