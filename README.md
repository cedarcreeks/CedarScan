# V100Scan

**Scan film and prints with the Epson Perfection V100 Photo on a modern Mac, the way Epson Scan did.**

Epson's own Epson Scan for the V100 stops at Mac OS X 10.7 (2010). What Epson still ships for current macOS is an
*Image Capture* driver, and Apple's Image Capture app gives it only basic controls. V100Scan puts the Epson Scan
workflow back on top of that driver: film types, automatic frame detection, 48-bit scans and Epson's own corrections.

## What it does

- **Document**: flatbed (prints, documents), positive film (slides), colour negative, B&W negative, or film *not
  inverted* (the raw density, for your own negative conversion).
- **Preview and frames**: previews the film holder and finds the frames of a 35 mm strip on its own; click a frame to
  include or leave it out, drag to add your own area.
- **Image type**: 48-bit and 24-bit colour, 16-bit and 8-bit greyscale, black & white; up to 4800 ppi (3200 is the
  V100's optical limit for film).
- **Epson corrections**, from Epson's driver: unsharp mask, descreening, backlight correction, dust removal and colour
  restoration.
- **Files**: TIFF, PNG or JPEG, numbered names (`roll12_0001.tif`…) that never overwrite an earlier scan, turned
  90° or 180° if you want (film frames come out standing).
- **Command line**: `v100scan-cli` does the same from scripts (`info`, `preview`, `scan`, `detect`, `stats`).
- **For other apps**: `V100Kit` (the scanner session, frame detection, Epson's settings) and `V100ScanUI` (the whole
  scanning window as a SwiftUI view, with a hook that receives each scan's files) are Swift packages.
- English and Spanish.

## Install

1. **Epson's driver** (free, from Epson): on the
   [V100 support page](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V100-Photo/s/SPT_B11B184051),
   choose your macOS and download **ICA Scanner Driver v5.8.23** (`ESICA_5.8.23.dmg`). Install it. It runs natively on
   Apple Silicon; no Rosetta needed.
2. **V100Scan** (needs the Command Line Tools: `xcode-select --install`):
   ```sh
   git clone https://github.com/cedarcreeks/V100Scan.git && cd V100Scan
   bash scripts/package.sh          # builds build/V100Scan.app
   open build/V100Scan.app
   ```
   Built on your own Mac, the app opens without Gatekeeper warnings.

Connect the V100 by USB, put the film holder on the glass, choose the document type, press **Preview**, then **Scan**.

## Tested

On an Epson Perfection V100 Photo, macOS 27.3, Apple Silicon (M5), with a 35 mm colour negative strip:
`bash scripts/end_to_end.sh` sees the scanner, finds the six frames, scans a frame at 600 ppi and 48 bits turned right,
checks that an Epson correction reaches the driver and runs the app's self-test (preview, frames, a drawn area, a scan).
`bash scripts/verify.sh` runs 2,000+ checks with no scanner (frame detection on generated strips, the preview geometry,
file naming, turning files). Backlight correction, colour restoration and unsharp mask change the scan as expected;
dust removal showed no difference on the frame tried ([details](docs/DECISIONS.md)). **Not yet tried**: the slide holder,
Intel Macs, macOS 13–26, other Epson scanners (the driver covers many; the app may work with them).

Found a problem? Open an issue with your Mac, macOS version and what the scanner did.

## Notes

V100Scan is not made by or affiliated with Epson. Epson and Perfection are trademarks of Seiko Epson Corporation.
Epson's driver is not included: each person downloads it from Epson. MIT licence.

---

## En español

**Escanea película y fotos con el Epson Perfection V100 Photo en un Mac actual, como hacía Epson Scan.**

Epson Scan para el V100 se quedó en Mac OS X 10.7. Para macOS actual Epson sólo ofrece un driver de *Captura de
Imagen*, que funciona nativo en Apple Silicon pero con controles básicos. V100Scan recupera el flujo de Epson Scan:
tipo de película (positivo, negativo color, negativo B/N o sin invertir), detección automática de fotogramas, 48 bits,
las correcciones de Epson (máscara de enfoque, destramado, contraluz, polvo, restauración del color) y nombres
numerados que nunca pisan un escaneo anterior.

**Instalación**: el driver *ICA Scanner Driver v5.8.23* desde la
[página del V100 de Epson](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V100-Photo/s/SPT_B11B184051),
y después `bash scripts/package.sh` y `open build/V100Scan.app`. La app sale en español si macOS está en español.
