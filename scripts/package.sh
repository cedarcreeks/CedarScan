#!/usr/bin/env bash
# Builds build/CedarScan.app (release) with the Command Line Tools: the app, its Info.plist and an ad hoc signature.
#   bash scripts/package.sh            → prints the path of the .app
# CEDARSCAN_BINARY=path puts that executable in the app instead of building one (make_installer.sh gives a universal
# one), and CEDARSCAN_APP=path builds the app there. CedarScan's own driver for the V100 is built and put inside when
# Rust is installed; CEDAR_V100=path takes a driver already built, and CEDAR_V100=none leaves it out.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(cat "$ROOT/VERSION")"
APP="${CEDARSCAN_APP:-$ROOT/build/CedarScan.app}"
cd "$ROOT"
if [ -z "${CEDARSCAN_BINARY:-}" ]; then
    swift build -c release --product CedarScan >&2
    CEDARSCAN_BINARY="$(swift build -c release --show-bin-path)/CedarScan"
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m 0644 "$ROOT/brand/CedarScan.icns" "$APP/Contents/Resources/CedarScan.icns"
cp "$CEDARSCAN_BINARY" "$APP/Contents/MacOS/CedarScan"
strip -S "$APP/Contents/MacOS/CedarScan"  # the debug map keeps the path of every object file on the Mac that built it
if [ -z "${CEDAR_V100:-}" ]; then
    CEDAR_V100="$(bash "$ROOT/scripts/driver.sh")" || { echo "the app goes without it: only Epson's driver" >&2; CEDAR_V100=none; }
fi
if [ "$CEDAR_V100" != none ]; then
    install -m 0755 "$CEDAR_V100" "$APP/Contents/MacOS/cedar-v100"
    codesign --force --sign - "$APP/Contents/MacOS/cedar-v100" >&2
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.cedarcreeks.CedarScan</string>
  <key>CFBundleName</key><string>CedarScan</string>
  <key>CFBundleDisplayName</key><string>CedarScan</string>
  <key>CFBundleExecutable</key><string>CedarScan</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>CedarScan</string>
  <key>NSHumanReadableCopyright</key><string>CedarScan, by CedarLabs. MIT License.</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >&2
# Nothing about whoever builds it: their folder carries their user name. In the bytes: `strings` skips the symbol table.
if found="$(LC_ALL=C grep -rlaF "$HOME/" "$APP")"; then
    echo "the app carries paths of this Mac: $found" >&2; exit 1
fi
echo "$APP"
