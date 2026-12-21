# Decisions

Why V100Scan is built the way it is, with what was measured. Newest last.

## D1 · On top of Epson's ICA driver, not a USB driver of our own (21-dec-2026)

The V100 (USB `04b8:012d`) is an "interpreter" scanner: the computer runs Epson's closed interpreter (`esint66` on
Windows, `Interpreter 66.bundle` on macOS) and loads a firmware file (`Esfw66.bin`) into it. No free driver exists
(SANE's epkowa backend needs the same closed plugin). A driver of our own would mean recording the USB traffic of
Epson's software and rebuilding the protocol and the image processing from it: weeks, with no guarantee.

Epson's **ICA Scanner Driver 5.8.23** (Nov 2023) lists the V100 (`0x012D` in its `ModelInfo.plist`), and its package
for macOS ≥ 10.9 is universal: `EPSON Scanner.app` and `Interpreter 66` are `x86_64 arm64` (checked with `lipo`). On
macOS 27.3 / Apple Silicon it installs, Image Capture sees "Perfection V100", and it scans: flatbed, positive and
negative transparency units, 50–9600 ppi, 1/8/16 bits, with Epson's five corrections as vendor features. So the app
is ImageCaptureCore plus what Epson Scan added on top. Rosetta's end (macOS 28) does not affect it.

## D2 · Frames found by an evenly spaced fit, not by looking for gaps (21-dec-2026)

Gaps between frames are 1–4 mm and often invisible (dark scenes, flare). Cameras space frames evenly, so the detector
fits a row of 36 mm windows, pitch 37–40 mm, to the rows that hold image detail (row standard deviation across the
strip: film base and the holder are flat, an image is not). A first version measured detail as the row's gradient and
missed soft, large-detail frames (37 of 60 generated strips); the row's spread found 60 of 60 and the six frames of a
real strip, at the same place on a 300 ppi preview and a 150 ppi raw scan (within 0.2 mm).

## D3 · The preview's resolution comes from its pixels (21-dec-2026)

The driver reports `overviewResolution = 300`, but some previews arrive at 780 × 5771 px (600 ppi) instead of 390 × 2885:
first seen in the app, later in the CLI too, after other scans in the same run. Areas computed with the reported value would have been off by a factor of two. The app and the CLI
take the resolution from the preview's size and the unit's area (`UnitInfo.previewPPI`); a check holds it.

## D4 · Command Line Tools only (21-dec-2026)

Anyone with `xcode-select --install` can build it: SwiftPM, no Xcode project. SwiftUI's `@State` macro needs Xcode's
macro plugin, so the code uses the same property wrapper under another name (`ViewState`). No XCTest either: the checks
are an executable (`V100Checks`) that exits non-zero on a failure; `scripts/verify.sh` runs them and was checked
against four planted bugs (frame detection, geometry, file names, preview resolution), each caught.

## D5 · Epson's corrections, set from the driver's own values and measured (21-dec-2026)

`ICScannerFeatureEnumeration.currentValue` is an unretained (`assign`) property; 0.1 set it to a fresh `NSNumber`, which
the compiler warns may be freed at once. It worked only because small `NSNumber`s are tagged pointers that are never
freed. From 0.2 the value is one of the feature's own `values` (kept alive by the feature), read back after setting, and
a correction the unit does not offer is an error instead of being skipped.

Measured on the V100 with a colour negative strip in the positive-film unit, frame 2 at 600 ppi, 24-bit, against two
plain scans of the same frame (they differ by 1.6 levels on average, p99 7, sharpness 34.8–35.2):

| correction | effect |
|---|---|
| backlight correction, high | much brighter: mean 0.31 → 0.59 |
| colour restoration | colours rebalanced: mean RGB 110/51/32 → 122/153/182 |
| unsharp mask, high | sharper: Laplacian variance 39.3–39.7 against 34.8–35.2 |
| dust removal, high | no difference beyond the scan-to-scan noise on this frame (two scans): not shown to work, nor to fail |
| descreening | not tried (it is for printed matter on the flatbed) |

`scripts/end_to_end.sh` checks the backlight correction on every run; with the corrections dropped on purpose its two
scans come out equal (0.31 and 0.31) and the step fails.

## D6 · Turning the files (21-dec-2026)

Film lies along the holder, so a 36 × 24 mm frame comes out standing (566 × 850 px). Epson Scan had rotate buttons; here
it is a setting (none, 90° left, 90° right, 180°) applied to each file after the scan by moving the pixels themselves,
keeping the format, bit depth, colour profile and resolution (swapped with the sides). Writing only the orientation tag
would be lighter but some editors ignore it; the tag is the fallback for 1-bit black & white, whose pixels are not whole
bytes.

## D7 · The window as a library (21-dec-2026)

CedarLabs (a film darkroom app by the same author) scans through this module. Rather than a second copy of the window,
the settings, preview and frames live in `V100ScanUI`: `AppModel(sources:folder:defaultsPrefix:)` narrows the document
types (CedarLabs inverts negatives itself, so it offers only the raw film, slides and the flatbed), sets the default
folder, keeps its preferences apart, and `onScanned` hands over the files of each scan; its answer becomes the status
line. The app's self-test checks that hook; with the call removed, it fails.
