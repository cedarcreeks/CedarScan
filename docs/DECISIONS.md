# Decisions

Why CedarScan is built the way it is, with what was measured. Newest last.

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
are an executable (`CedarScanChecks`) that exits non-zero on a failure; `scripts/verify.sh` runs them and was checked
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
the settings, preview and frames live in `CedarScanUI`: `AppModel(sources:folder:defaultsPrefix:)` narrows the document
types (CedarLabs inverts negatives itself, so it offers only the raw film, slides and the flatbed), sets the default
folder, keeps its preferences apart, and `onScanned` hands over the files of each scan; its answer becomes the status
line. The app's self-test checks that hook; with the call removed, it fails.

## D8 · CedarScan, by CedarLabs (21-dec-2026)

The app was V100Scan until 0.3.0. From 0.4.0 it is **CedarScan**, made by CedarLabs and signed with its brand: the
CedarLabs fish, half scanned, as the icon: ivory on charcoal, solid on one side of a line of light and in scan lines on the
other, so it is its own app in the Dock and not CedarLabs' icon again; cedar
(#92552F) as the accent, and *by CedarLabs* in the About panel. The icon and the symbol come from CedarLabs' brand
generator (`brand/generar.swift --cedarscan`), the one source of that geometry. The README shows the symbol but no
lettered logo: the brand's typeface is still the system's, which cannot be used for a published logo. The scanner layer
was `V100Kit`; once CedarScan served every scanner of Epson's driver (D11) it became `CedarScanKit`, and the repository
`cedarcreeks/CedarScan`. The app's bundle identifier changed with the name
(`io.github.cedarcreeks.CedarScan`), so settings saved by V100Scan start again from the defaults.

## D9 · The resolution picker offers every resolution the driver accepts (21-dec-2026)

Up to 0.3.0 the picker showed the driver's *preferred* resolutions. Epson's driver reports 19 resolutions for each of the
V100's units, from 50 to 4800 ppi, and marks **none** as preferred (measured), so the picker showed only the current
value: 2400 ppi for film, 300 for the flatbed, with no way to choose another, although the README said "up to 4800 ppi".
A user noticed. Now it offers everything the driver accepts for the unit (`ScanSettings.resolutionChoices`), and marks
"interpolated" what is above 3200 ppi, the V100's optical resolution in Epson's specifications. A check with the measured
list failed with the old rule (`[2400]`) and passes with the new one; the app's self-test compares the picker with what
the real driver reports.

Above the V100's optical resolution, Epson Scan also offered 6400, 9600 and 12800 ppi (Epson's specifications), and
CedarScan offers them too. When a unit is selected the driver lists 19 resolutions up to 4800; **when scanning it
lists every resolution from 50 to 9600** (measured on 21-dec), its 3200 ppi sensor and its finer steps. So 6400 and 9600
go to the driver, which scans them with real detail in the scanning direction (a 6400 scan has five times the power
above 0.3 cycles per pixel of a ×2 enlargement down the columns, and the same across the rows); only 12800, beyond the
driver, is CedarScan's: a scan at the base resolution, enlarged with Lanczos (vImage), keeping bit depth, channels and
colour profile and recording the new ppi (`Upsampling`). The base is the model's optical resolution when known (3200 on
the V100, ×4), else the driver's highest; only whole factors from ×2 to ×4, so a 1200 ppi scanner gets nothing. 1-bit
black & white is not enlarged. All of them add pixels, not detail, and the picker says so. `end_to_end.sh` scans the
same square at 3200, 6400 and 12800 and checks what reached the driver (3200, 6400, 3200), with Epson's own record of
the last resolution as an outside witness. A first version of this decision said the driver stopped at 4800 and that
6400 never reached it; both were wrong, and the end-to-end run caught it.

## D10 · English by default, Spanish from the window (21-dec-2026)

Up to 0.3.0 the language followed the Mac's. Now English unless the person picks Spanish in the window's language menu
(kept in the defaults as `CedarScanLanguage`), whatever the Mac's language: CedarScan is published for anyone with an
Epson scanner, and English is the common ground. An app that embeds the window (CedarLabs)
registers its own default for that key. A check with the old rule failed on a Mac in Spanish.

## D11 · Every scanner of Epson's ICA driver, not only the V100 (21-dec-2026)

CedarScan never needed the V100 in particular: it talks to Epson's ICA driver through ImageCaptureCore, and that driver
(5.8.23) lists 226 models, 48 of them with a film unit (`ModelInfo.plist`: USB id, name, units). Anyone
with a compatible scanner should be able to use it. `scripts/epson_models.py` reads that list from the installed
driver and writes the app's table (`EpsonModels.swift`), `docs/SCANNERS.md` and the README's list, so the three cannot
disagree. The app prefers an Epson film scanner when several are connected, names the model it found without its driver,
links to Epson's support home for any model but the V100 (each model's page offers the same driver), and says nothing
about the V100 in its messages. Facts about the hardware only; no Epson code. What may differ on other models is the film
holder (frame detection is made for the V100's single 35 mm strip; on holders with several strips, frames are drawn by
hand) and which corrections each offers (CedarScan shows the ones the driver reports). Only the V100 is tested: the list
says so for each model, and a report adds it.

## D12 · Leaving the scanner free when the program is stopped (21-dec-2026)

A self-test cut by its time limit (SIGTERM, which a program without a handler dies of at once) left Epson's driver
scanning for nobody; stopping the driver did not help, and the scanner refused every program (ImageCaptureCore
`-21345`) until it was switched off and on. Earlier the same day the app was opened while a test held the scanner
and it found nothing. Now the app and the command line, on SIGTERM or SIGINT, cancel the scan and close the session
before exiting (`Scanner.closeOnTermination`); quitting the app does the same. `end_to_end.sh` gives every step a time
limit that ends with SIGTERM first. And `-21345` says what it usually is: another program has the scanner; close it, or
switch the scanner off and on.

The previews themselves were the second half. A preview ran at the driver's `overviewResolution`, and Epson's driver
offers its last resolution there (its preferences, `defXYResolutionKey`): after a 6400 ppi scan (D9), a preview of the
whole film area at 6400 ppi went on for more than four minutes, twice, and the scanner had to be switched off and on each
time. Now a preview is always at 300 ppi, or the closest below that the driver offers (`Scanner.previewResolution`), and
`end_to_end.sh` fails if a preview comes back above 700 ppi.

## D13 · Frames whole, with their border, by default (21-dec)

Detection placed the nominal 36 × 24 mm where it fitted best, and scanned exactly that. On a real strip in the V100's
holder (`fixtures/v100_strip_preview_300ppi.png`), frame 2's picture is 36.4 × 24.6 mm (rows 575–1005, columns 59–349
of the preview: the gaps on either side, the holder's edge, the clear rebate), and the nominal frame cut 1.4 mm off one
end and 1.6 mm off one side. Cameras expose 36–37.5 mm, and detection can be a millimetre out; a crop is the person's
choice, and pixels cut at scan time cannot be had back. So frames are now **whole, with a border** by default
(`FrameCrop.bordered`): along the strip, from the middle of the gap before to the middle of the gap after, plus 1 mm;
across, the film the holder shows, at most 3 mm beyond the frame. A frame may take a millimetre or two of its
neighbour; that is cropped afterwards. `36 × 24 mm` (`.tight`, with its margin) stays as an option, and the choice is
remembered.

Checked on 60 synthetic films closer to real ones (frames 36–37.5 mm and 24–24.8 mm, one camera's spacing per strip,
the holder covering 0–3 mm of each side, the picture off-centre): every picture whole, never more than 2.5 mm of a
neighbour, nothing of the holder. Red before the change (no picture whole); five mutants (no border, no extra
millimetre, no film edge, a 1 mm reach, the whole gap) each fail it, a null mutant does not. On the real strip, the
bordered frame holds frame 2's whole picture and the nominal one does not.

Refining each frame's ends on the gaps themselves would take less of the neighbours, but a gap cannot be told from a
dark edge of the picture (both are unexposed film), and on this strip four of the "gaps" a detail threshold finds are
flat areas of a picture: not done.

## D14 · A stopped scan keeps the scanner busy for a few minutes (21-dec)

Measured on the V100: a 3200 ppi scan stopped with SIGTERM after 10 s (CedarScan cancels and closes the session, and
exits in 2 s). The next program to open the scanner got `Code=4294967249` (-47, busy) for about 2 minutes, then it
opened normally, about 3 minutes after the stop, with no need to switch the scanner off: Epson's driver goes on to the
end of its pass. CedarScan now says so (`ScanError.finishingScan`): "busy, most likely finishing a scan that was
stopped; try again in a few minutes", apart from -21345 (another program holds it).

## D15 · Several strips side by side, and a holder of either polarity (21-dec)

The holders of the V500–V850 carry two to four 35 mm strips across the glass; the V100's carries one. When the preview
is wider than 1.6 × (a frame's width + 11 mm), `FrameDetection.strips` looks for strips across it: the holder's level
is read on its flat outer edge (standard deviation under 0.03 over 0.6 mm), and a strip is a run of columns that departs
from it, at least 0.6 frame widths wide, with bars under 1.5 mm joined. Each strip is then searched as the V100's is.
Reading the holder's level instead of "dark" makes it work whether the preview shows the holder dark or light.

Checked on 40 synthetic holders (2–4 slots 25.5–31 mm wide, bars 3–8 mm, sometimes an empty slot, one in four
inverted) and 60 single strips: every picture in exactly one frame, nothing in an empty slot, strips in order.
Mutants: no splitting, 2 failures; no holder level, 1; a fixed polarity, 3. Two pieces survived every check (excluding
the strip's outer columns, a 1.5 mm pad around each strip) and were removed. Not yet tried on a real multi-strip holder:
nobody has sent a preview of one. Slides and medium format are not detected: drag on the preview.

## D16 · The chosen frame, large and positive (21-dec)

The strip as it is, negative, and the chosen frame larger and positive, to decide which to scan.
Clicking a frame on the strip shows it below; its box puts it in or out of the scan. The positive comes from the preview
already taken, not from a second preview in the driver's colour-negative mode (45 s more, and the frames and the scans
use the preview of the chosen mode): per channel, the density over the film base (the brightest 3 % of the film,
leaving out the holder, under 0.08, and open light, 0.96 or more in every channel), stretched between its 0.5th and
99.5th percentiles in the frame. B&W negatives on the luminance; slides and prints as scanned. It is a look for
choosing, and the window says so: the stretch is per frame, so the balance may differ from frame to frame.

Checked on 20 synthetic negatives (each channel correlates 0.98 or more with the scene; a grey scene stays grey, 12/255
at the 99th percentile) and on the film base of a synthetic strip with holder and open light. The synthetic density was
first twice the real one (k = 1.6; frame 2 of a real strip reaches 0.52–0.75 at the 99th percentile, raw and in
Epson's colour-negative mode) and left the blue channel 2–3 levels of 8 bits; it is 0.8 now. A first version left out
dark pixels as holder and failed (correlation 0.91): a negative's densest highlights are as dark as a holder, and the
bordered frame holds film only. On the real strip, frames 2 and 4 from the raw preview and frame 2 from Epson's
colour-negative preview come out as the scene; the app's self-test checks on the real film that the large frame runs
against the negative (correlation under −0.5; −0.97 on frame 1).

The first window capture showed frame 1 dark under a band of bright noise: its crop, with the border, reaches past the
end of the strip into the holder (15 rows at 0.007–0.018, flat), and as density the holder is the densest thing in it,
so it took the top of the stretch. Lines at the edges of a crop that are dark (under 0.05) and flat (deviation under
0.02) are now left out of the stretch and shown black. On the real colour strip (fixtures/), frame 1's channels reach
209–227 at the 99th percentile, against 49–75 with the holder in (a mutant without the trimming), and the holder rows
0 against 163; the check's thresholds (140 and 40) sit in that gap, and a synthetic check does the same on ten crops.
Three thresholds for the self-test's own range check were tried first, each chosen without measuring the defect, and
none held; it now records the range and leaves the judging to the fixture.

## D19 · Say who has the scanner, and never fail in silence (21-dec, 0.4.1)

The window said there was no scanner while it was in use. Measured on the V100 with the scanner held by the
command line and by a second CedarScan: Image Capture still offers it, and opening it fails with -47, the code a scanner
finishing a stopped scan also gives, so the app said only that («finishing a scan that was stopped»). That exact
«No scanner» was not reproduced. Now, with -47 or -21345, the window names the running apps that may hold a scanner
(Image Capture, Preview, CedarLabs, another CedarScan: `ScannerHolders`, from `NSWorkspace`, this process left out), and
with none it names both causes. An Epson seen on USB with its driver installed but not offered is `ScanError.hidden`,
no longer «driver missing». A preview or scan that cannot start says why (`AppModel.blockedReason`) instead of returning.
The decisions are pure functions (`AppModel.failure`, `blockedReason`, `Scanner.unseen`), judged by CedarScanChecks in
both languages; the checks were seen failing (19) on the old behaviour first. Checked end to end: a second app against
the self-test's held scanner said «The scanner is open in another CedarScan…».

## D20 · The window's thread (21-dec, 0.4.1)

The window lagged. The bar, written before measuring: no stall over 100 ms. `MainStall`
asks the window's thread every 20 ms from another one, and proves each run that it sees a 300 ms stall made on purpose.

Cause: turning and enlarging the scanned file ran on the window's thread. Turning a frame at 3200 ppi stopped the window
3.1 s in the self-test; at 12800 ppi, enlarging takes 14 s and turning 24 s. It now runs on its own (`Scanner.finishFile`):
0 ms, and the self-test fails if it goes back over 100. The preview's pixel work (`PreparedPreview`; the old code stopped the
window 119 ms) and the search for frames after a change of margin or crop are off it too; only the newest search is shown,
and a scan waits for it. Worst waits after, on the V100: preview 18–34 ms, frame change 11–37, margin 14–28, scan 25–42.

One run in three was slow in everything (preview 215 ms, margin 110, file work 4.4 s against 1.1) with the Mac almost
idle. Forcing the efficiency cores (`taskpolicy -b`) gives the same kind of slowdown (a preview at 150 ms), so that is the
likely cause, not proven: those runs did not record which cores they had. So the other stretches are recorded, not judged,
in the self-test. The self-test's margin check changed too: it read the frames before the window's own search had ended, and
in a slow run it judged the old ones (4 of 8 rounds on the efficiency cores, exactly the early reads). It now waits for the
search (`framesSettled`): 24 of 24, 16 of them slow. `scripts/lag.sh APP` measures them without a scanner in ~10 s and judges the medians. It does not catch
the search for frames put back on the window's thread: at normal speed that is only 20–48 ms.

## D21 · The app's own tests keep out of the person's settings (21-dec, 0.4.1)

Every self-test left the app installed on that Mac scanning into the test's folder with the `selftest_` prefix: the settings
were put back in a `defer`, and the test ends with `exit`, which skips it. With `--self-test` or `--lag-test` the app now
saves nothing (`AppModel.keepsSettings`), and `lag.sh` compares the settings before and after (seen failing first). Only
people who ran the self-test were affected.

## D18 · An installer anyone can use (21-dec)

Anyone who does not know much should be able to download an installer from GitHub, with the
installation explained in the README. `scripts/make_installer.sh` builds `CedarScan.dmg` (the app and a link to
Applications: open it, drag, done) and `CedarScan.zip`, with one executable for Apple Silicon and Intel: many who still
have a V100 have an Intel Mac, and Epson's driver is universal. Before packing it runs the checks of each slice (the
Intel one under Rosetta), and after, it opens the disk image and compares the app inside with the one built. The names
carry no version, so the README's link to the latest release keeps working. The app taken out of the disk image passed
the self-test on the V100 both natively and with its Intel slice under Rosetta.

It is signed ad hoc, not with an Apple Developer ID, so Gatekeeper rejects it (`spctl`: rejected) and macOS stops it the
first time; the README and the manual explain how to open it anyway (Privacy & Security → Open Anyway). Signing and
notarizing would take an Apple developer account (99 $ a year).


## D17 · A resolution ladder, not every value (21-dec)

The V100's driver reports 19 resolutions for a unit (50, 72, 96, 150, 200, 240, 266, 300, 350, 360, 400, 600, 720,
800, 1200, 1600, 2400, 3200, 4800) and every value from 50 to 9600 while scanning; after a preview the picker stepped
50, 51, 52…, one by one.
The picker now offers a ladder: for film 300, 600, 1200, 2400, 3200 ppi, each step about double the pixels of the one
before, with the megapixels of a 35 mm frame; for prints and documents from 150 ppi; then, below a divider and marked
interpolated, the steps above the optical resolution (4800, 6400, 9600, 12800). Only steps the driver accepts or
CedarScan enlarges to are offered; a driver with none of them keeps its own list; a saved value off the ladder stays
visible. The check that asked for the driver's whole list (the fix of 0.3 for a picker that showed only the current
value) was replaced by one that asks for the ladder, also with the every-value list.

## D22 · «Try again» finds the scanner it already knows, and one connection at a time (22-dec, 0.4.2)

Two faults of `connect()`, found from CedarLabs, whose first scan after a pause did not start (four times out of four with
Epson's driver not running yet; every state logged with its second).

1. **Image Capture announces a scanner once.** Asked again, `Scanner.find` waited for an announcement that never came and
   after 8 s said «No scanner found», with the scanner there and even open. So «Try again» never worked after «the scanner is
   open in another program»: very likely the «no scanner» that D19 could not
   reproduce. It now takes the one Image Capture already lists. Measured on the V100 before and after: not connected in
   8.3 s; ready at once.
2. **Two connections at once.** The second replaced the first's wait and, when its time was up, put the window in «not
   connected» in the middle of a preview (at 6.0 s of one of 48 s); the scan after it was refused. Now whoever asks while one is
   under way waits for it (`OneAtATime`), nothing connects during a preview or a scan, and a search's time only ends its own.

The self-test connects twice at once and checks the state after the preview («reconnect», «still_ready»); seen failing with
the old finder. `OneAtATime` is judged by CedarScanChecks.

## D23 · CedarScan's own driver for the V100, as a program beside the app (22-dec, 0.5.0)

`cedar-v100` (Rust) talks to the V100 over USB without Epson's ICA driver. CedarScan runs it as a separate process
(`OwnDriver`): a failure of the driver does not take the window with it, the picture never goes through the window's
thread, and cancelling (SIGTERM) leaves the scanner free. Without the program nothing changes and the picker «Driver» does not
appear; nor does it with another scanner, or on a Mac the program was not built for. Epson's driver stays the default.

- On film it saves the tones and colours of Epson's Mac driver. Judged with limits written before scanning: median ratio of
  light 0.97–1.03 for every tenth of the tones, across and along the film. **Grey passes** (1.008–1.025). **Colour stays outside
  in one box of 90, the darkest tenth of blue** (1.05–1.06), which in the file is less than one level of 255. On the glass
  the colour is close and has not been matched. It does not
  invert negatives, has no 1-bit black & white and none of Epson's adjustments: with those settings it refuses and says
  so, for the preview too.
- It opens the scanner for each scan, so CedarScan closes its session with Epson's driver first. Epson's driver still has to
  be installed: the scanner's firmware is read from it.
- Checked with a stand-in for the program (what it is asked, its failures, cancelling, the window's own path) and, when
  `CEDAR_V100` is set, with the real one, which must take every resolution and area offered here.
- **Used with a V100** (22-dec, through `cedarscan-cli --driver own`): the same six frames as with Epson's driver, the preview in the same
  place to the pixel (300 ppi), and frame 2 at 2400 ppi. The program alone: cancelling half way leaves no file and the next scan works.


## D24 · The driver's source here, inside the download, and four faults on the way (22-dec, 0.5.0)

The driver is public and comes with the program. `driver/` is the only copy of its source, a crate
of its own; CedarLabs uses it from here and keeps the USB recordings, which carry Epson's firmware, and the tests that replay
them. `scripts/driver.sh` builds it, `package.sh` puts it in the app when Rust is installed, and the installer requires
it. The program carries no path of whoever built it.

The self-test now changes driver in the window as a person would: the same frames, a frame scanned with it, and back to
Epson's. It found three faults, and one more came up while reading:

1. **Back to Epson's driver the scanner did not open** (-21345 after 30 s). `close()` also stopped the device browser, and after that
   macOS did not open the scanner again in the same process, with or without our driver in between, nor with a new
   browser. With the browser left running, it opens in 1 to 4 s.
2. **The V100 was not seen on USB**: looking for devices by Epson's vendor number alone finds nothing in IOKit. So since 0.4.0 whoever
   had no Epson driver read «no scanner» instead of «install the driver». Now all USB devices are listed and filtered, and a check
   compares the list with `ioreg`.
3. **Its frames were up to 1.9 mm away from those of Epson's**. The previews had the same values, but Epson's says it is sRGB and
   ours carried the profile of its files (gamma 1.8), so macOS converted it before the search. Swapping only the label moves the
   frames of either preview to the other's place. The preview is now labelled like Epson's; the files keep their profile.
4. The picker appeared with any scanner, though the driver only knows the V100.

The self-test's first rule for the size of the frame (3 pixels from Epson's) was tighter than what two of Epson's own
previews differ (4 pixels), and mixed two things. It is now two: the file has the size asked for (1 pixel), and each frame is
within 1 mm of Epson's. That second one is what found fault 3. The last two runs, the second with the app
taken out of the installer: 0.08 to 0.25 mm, and each channel's mean 0.989–0.998 of Epson's.

The download has the driver for Apple Silicon only: Rust here cannot build for Intel yet. On an Intel Mac the app works as before,
with Epson's driver, and does not offer it (`OwnDriver.runs`). **Since 0.5.1 it is for both** (D25).

## D25 · The driver for Intel Macs too, and a scanner that is taken (22-dec, 0.5.1)

With Rust's component for Intel, the driver in the app is now for both (`lipo`: x86_64 and arm64), 700 kB
more. Checked without an Intel Mac, under Rosetta: its 50 tests, and the V100 itself. The same piece of film at 600 ppi and 48 bits,
four times in the order arm, Intel, Intel, arm: the means of each channel differ by at most 0.10 levels of 255 between the two
builds, and by 0.10 between two passes of the same one. Not tried on a real Intel Mac.

On the way, the first scan failed with «Failed to create IOUSBHostInterface»: Epson's driver process had kept the scanner since a
while before, and gave it back when a session was opened and closed. That error (0xe00002c9, 6 of 6 while Epson's driver previews) is now
`InUse`, and the program says that another one has the scanner instead of repeating what macOS says.

## D26 · A scanner that goes away in the middle (22-dec, 0.5.3)

Switched off or unplugged halfway through a scan, Epson's driver never answers: ImageCaptureCore only announces that the device was
removed, and nothing listened to that, so the window would have waited for ever
(from the code: the version before was not unplugged). Now whoever waits is told (`ScanError.lost`), what
the driver had half written is deleted, and the window says that the scanner was switched off or unplugged. When it is back, the
window connects by itself. CedarScan's own driver ends with an error of its own, so there the USB bus is asked. The same when
the scanner is switched off with nothing under way (checked without a scanner only).

`scripts/power_off.sh` (a person at the plug, told aloud when) on the V100, with Epson's driver at 1200 ppi: said at once, no file
left, ready by itself 5 s after it was plugged in again, and it scanned. With ours at 600 ppi: said at once, no file left, ready by
itself; the scan afterwards was made with the driver's program, 13 s after the test, because the test asked for 75 ppi, which this
driver does not have (corrected). The means of the two scans of the bare glass are within 1.5 levels of 255.

Found on the way: the whole width of the glass at 1200 ppi is more than our driver takes, and the window showed what the program said
to a developer. It has its own exit code now (8) and the window says what to do.

## D27 · Both drivers by turns, and no longer than needed (23-dec)

`scripts/soak.py` gives the same orders to Epson's driver and to ours, one after the other. It was meant to run for hours and was
stopped in its second round: nothing asked for that many scans, and each one is wear. By then it had made 23 orders on the V100: 19
went well, and 4 were refused before the scanner moved, because the test asked for 24-bit film, which is not offered (taken out). The
two drivers take about the same time, 92 and 91 s for a frame at 2400 ppi, ours a little less in every order of the first round, and
the mean of an image repeated in the second round moved 1.25 % at most. A round is 16 orders and about 11 minutes, and one is now the
default.
