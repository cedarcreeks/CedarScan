<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/symbol_dark.png">
    <img src="brand/symbol_light.png" width="140" alt="CedarScan">
  </picture>
</p>

<h1 align="center">CedarScan</h1>
<p align="center"><b>Epson Scan for a modern Mac.</b> Scan film and prints with your Epson scanner on a current Mac,
Apple Silicon or Intel.<br><sub>by CedarLabs · free and open source</sub></p>

<p align="center">
  <a href="https://github.com/cedarcreeks/CedarScan/releases/latest/download/CedarScan.dmg"><b>⬇ Download CedarScan for Mac</b></a>
  &nbsp;·&nbsp; <a href="#install">How to install</a>
  &nbsp;·&nbsp; <a href="docs/manual/CedarScan_Manual_EN.pdf">Manual</a>
  &nbsp;·&nbsp; <a href="#en-español">En español</a>
</p>

<p align="center">
  <a href="https://github.com/cedarcreeks/CedarScan/releases"><img src="https://img.shields.io/github/downloads/cedarcreeks/CedarScan/total?label=downloads&color=2f81f7" alt="Downloads"></a>
</p>

Epson Scan is a 32-bit app and stopped working after macOS 10.14. For many Epson scanners, among them the **Perfection
V100, V200, V300, V500, V700 and V750** and the **4990, 4870 and 4490**, Epson never made Epson Scan 2: all that's left
on a current Mac is Epson's *Image Capture* (ICA) driver, and Apple's Image Capture app gives it a handful of controls.
**CedarScan puts the Epson Scan workflow back on top of Epson's own driver**: film types, automatic frame detection,
48-bit scans, a sensible resolution ladder and Epson's corrections.

## Scanners

CedarScan works with every scanner **Epson's ICA Scanner Driver** supports: 226 models, 48 of them with a film unit.
All of them go through the same driver and the same calls; so far it has been tried on the Perfection V100 Photo
(✅). **Tried yours?** [Open an issue](https://github.com/cedarcreeks/CedarScan/issues) with the model, your Mac and
what worked, and the list will say so.

<!-- scanners:start -->
| Film scanners | |
|---|---|
| **No Epson Scan 2 on current macOS**, only Epson's Image Capture driver ([Epson](https://www.epson.eu/en_EU/faq/KA-01341)) | **Expression 1600** (ES-2000), **Expression 1640XL** (ES-8500), **Expression 1680** (ES-2200), **Perfection 1200** (GT-7600), **Perfection 1240** (GT-7700), **Perfection 1250** (GT-7200), **Perfection 1260** (GT-7300), **Perfection 1640** (GT-8700), **Perfection 1650** (GT-8200), **Perfection 1660** (GT-8300), **Perfection 1670** (GT-8400), **Perfection 2400** (GT-9300), **Perfection 2450** (GT-9700), **Perfection 2480/2580** (GT-F500/GT-F550), **Perfection 3170** (GT-9400), **Perfection 3200** (GT-9800), **Perfection 3490/3590** (GT-F520/GT-F570), **Perfection 4180** (GT-F600), **Perfection 4490** (GT-X750), **Perfection 4870** (GT-X700), **Perfection 4990** (GT-X800), **Perfection V100** ✅ (GT-S600/GT-F650), **Perfection V200** (GT-F670), **Perfection V30/V300** (GT-S620/GT-F720), **Perfection V350** (GT-F700), **Perfection V500** (GT-X770), **Perfection V700/V750** (GT-X900) |
| **Epson Scan 2 also available**: CedarScan works the same, as a free alternative | **Expression 10000XL** (ES-10000G), **Expression 11000XL** (ES-G11000), **Perfection V33/V330** (GT-S630/F730), **Perfection V37/V370** (GT-S640/F740), **Perfection V550**, **Perfection V600** (GT-X820), **Perfection V800/V850** (GT-X980) |
| **Other film models** of the driver (Japanese GT models, Stylus and PM all-in-ones…) | 14 more in [docs/SCANNERS.md](docs/SCANNERS.md) |

✅ tried with CedarScan. Plus **178 flatbed-only models** (Perfection, Expression, Stylus, WorkForce, XP, DS…), also in [docs/SCANNERS.md](docs/SCANNERS.md).
<!-- scanners:end -->

Every model with its USB id and the driver's top resolution: [docs/SCANNERS.md](docs/SCANNERS.md). Automatic frame
detection reads 35 mm strips, one or several side by side (the holders of the V500 to V850 take two to four); with
slides and medium format, drag on the preview to draw each frame.

## Install

You need a Mac with macOS 13 Ventura or later (Apple Silicon or Intel) and an Epson scanner connected by USB.

1. **Epson's scanner driver** (free, once): download
   [**ESICA_5.8.23.dmg**](https://ftp.epson.com/drivers/ESICA_5.8.23.dmg) from Epson (33 MB, the same *ICA Scanner
   Driver* for every model), open it and follow its installer. Or find it on your scanner's page at
   [Epson support](https://epson.com/Support/sl/s). CedarScan cannot include it: Epson's licence does not allow passing
   it on.
2. **Download CedarScan**: [**CedarScan.dmg**](https://github.com/cedarcreeks/CedarScan/releases/latest/download/CedarScan.dmg)
   (every version is on the [Releases](https://github.com/cedarcreeks/CedarScan/releases) page).
3. **Install it**: open the downloaded *CedarScan.dmg* and drag **CedarScan** onto the **Applications** folder beside
   it. Then eject *CedarScan* in the Finder sidebar; the .dmg can go to the Bin.
4. **Open it the first time.** CedarScan is free and open source but not registered with Apple, so the first time macOS
   stops it (*"CedarScan" Not Opened*):
   - click **Done**, not *Move to Bin*;
   - open **System Settings → Privacy & Security**, scroll down to *"CedarScan" was blocked to protect your Mac* and
     click **Open Anyway**; confirm with **Open Anyway** and your Mac's password.
   - On macOS 13 and 14 there is a shorter way: in Applications, Control-click (or right-click) CedarScan → **Open** →
     **Open**.

   After that it opens like any other app.
5. **Scan**: switch the scanner on, close Image Capture or Preview if they are open (a scanner works with one program
   at a time) and open CedarScan. The manual ([English](docs/manual/CedarScan_Manual_EN.pdf),
   [español](docs/manual/CedarScan_Manual_ES.pdf)) walks through it with pictures.

## What it does

- **Document type**: prints and documents, slides, colour negative, B&W negative, or film *not inverted* (the raw
  scan, for your own conversion in CedarLabs, Negative Lab Pro, darktable…).
- **Preview and frames**: finds the frames of 35 mm strips, one or several side by side, each whole with a border (from gap to gap, so nothing of
  the picture is cut; or the nominal 36 × 24 mm); click a frame to see it large and positive below the strip, tick its
  box to include or leave it out, drag to add an area.
- **Image type**: 48-bit and 24-bit colour, 16-bit and 8-bit greyscale, black & white.
- **Resolution**: a short ladder rather than the driver's every value: for film 300, 600, 1200, 2400 and 3200 ppi, each
  with the megapixels of a 35 mm frame (prints and documents from 150 ppi), then, apart and marked *interpolated*, the
  steps above the optical resolution, like Epson Scan's (on the V100, 4800 to 12800 ppi).
- **Epson's corrections**: unsharp mask, descreening, backlight correction, dust removal, colour restoration.
- **Files**: TIFF, PNG or JPEG, numbered names (`roll12_0001.tif`…) that never overwrite an earlier scan, turned 90° or
  180° if you want.
- **A driver of its own for the Perfection V100** (experimental): `cedar-v100`, in Rust, written from scratch and open
  source ([driver/](driver/)). With a V100 connected, *Driver* in the window changes between Epson's, the default, and
  CedarScan's. On film it finds the same frames and saves the same tones and colours as Epson's, within about one level
  of 255. It scans raw film, slides and prints; it does not invert negatives and has no corrections. Epson's driver
  still has to be installed, because the scanner's firmware comes from it.
- **English or Spanish**, from the menu in the window (English by default).
- **Command line**: `cedarscan-cli` (`info`, `preview`, `scan`, `detect`, `stats`) for scripts.
- **For developers**: `CedarScanKit` (the scanner session, frame detection, Epson's settings) and `CedarScanUI` (the whole
  window as a SwiftUI view) are Swift packages; [CedarLabs](https://github.com/cedarcreeks/CedarLabs) uses them.

## Tested

Epson Perfection V100 Photo, macOS 27.3, Apple Silicon, 35 mm colour negative: `bash scripts/end_to_end.sh` finds the
scanner and the six frames, scans a frame at 600 ppi and 48 bits, checks that Epson's corrections reach the driver,
scans the same square at 3200, 6400 and 12800 ppi and runs the app's self-test, which also takes a frame with
CedarScan's own driver and compares it with Epson's. `bash scripts/power_off.sh` asks somebody to unplug the scanner halfway
through a scan and to plug it in again. `bash scripts/verify.sh` runs 2,300 checks and the driver's 51 tests
without a scanner, among them frame detection on synthetic strips and on a real one (`fixtures/`); the installer
runs them again on its Apple Silicon build and, under Rosetta, on its Intel build. Not tried yet: the slide holder,
macOS 13–26, scanning from an Intel Mac, and other scanners.

## Build from source

Command Line Tools only (`xcode-select --install`), no Xcode. With [Rust](https://rustup.rs) installed the app also
gets CedarScan's own driver for the V100; without it, everything else is the same:

```sh
git clone https://github.com/cedarcreeks/CedarScan.git && cd CedarScan
bash scripts/verify.sh           # checks, no scanner needed
bash scripts/package.sh          # builds build/CedarScan.app
open build/CedarScan.app
bash scripts/make_installer.sh   # dist/CedarScan.dmg and .zip, for Apple Silicon and Intel
```

## Licence

Code under the [MIT licence](LICENSE); the CedarLabs and CedarScan names and symbol, and the example photographs, are
not ([NOTICE](NOTICE.md)). Not made by or affiliated with Epson; Epson, Epson Scan and Perfection are trademarks of
Seiko Epson Corporation. Epson's driver is not included: each person downloads it from Epson. CedarScan's own driver has
none of Epson's code, data or firmware.

---

## En español

**Epson Scan para un Mac actual.** Escanea película y fotos con tu escáner Epson en un Mac actual, Apple Silicon o Intel. Epson Scan
es de 32 bits y dejó de funcionar después de macOS 10.14, y para muchos escáneres Epson (Perfection V100, V200, V300,
V500, V700/V750, 4990, 4870, 4490…) Epson no hizo Epson Scan 2: en un Mac actual sólo queda su driver de *Captura de
Imagen*, con controles básicos. CedarScan recupera el flujo de Epson Scan sobre ese mismo driver: tipo de película
(positivo, negativo color, negativo B/N o sin invertir), detección de fotogramas enteros con su borde y el elegido en
grande y en positivo, 48 bits, una escalera de resoluciones con sentido (de 300 a 3200 ppp en película, con sus
megapíxeles, y aparte las interpoladas hasta 12800 como en Epson Scan), las correcciones de Epson y nombres numerados
que nunca pisan un escaneo anterior.

Para el **Perfection V100** trae además un **driver propio** (experimental, en Rust y de código abierto: [driver/](driver/)). Con
un V100 conectado, *Driver* cambia entre el de Epson, que es el de serie, y el de CedarScan. En película encuentra los
mismos fotogramas y guarda los mismos tonos y colores que el de Epson, con una diferencia de más o menos un nivel de 255. Escanea
película sin invertir, diapositivas y papel; no invierte negativos ni tiene correcciones. El driver de Epson tiene que
estar instalado igualmente, porque de él sale el firmware del escáner.

Sirve para los 226 escáneres del driver ICA de Epson (48 con unidad de película, en la tabla de arriba); de momento se
ha probado con el Perfection V100 Photo: si la pruebas con otro, abre una incidencia. Código con licencia MIT; el
nombre, el símbolo y las fotos de ejemplo, no ([NOTICE](NOTICE.md)).

### Instalación

Hace falta un Mac con macOS 13 Ventura o posterior (Apple Silicon o Intel) y un escáner Epson conectado por USB.

1. **El driver de Epson** (gratis, una vez): descarga
   [**ESICA_5.8.23.dmg**](https://ftp.epson.com/drivers/ESICA_5.8.23.dmg) de Epson (33 MB, el mismo *ICA Scanner
   Driver* para todos los modelos), ábrelo y sigue su instalador. También está en la página de tu escáner en el
   [soporte de Epson](https://epson.com/Support/sl/s). CedarScan no puede incluirlo: la licencia de Epson no permite
   redistribuirlo.
2. **Descarga CedarScan**: [**CedarScan.dmg**](https://github.com/cedarcreeks/CedarScan/releases/latest/download/CedarScan.dmg)
   (todas las versiones, en [Releases](https://github.com/cedarcreeks/CedarScan/releases)).
3. **Instálala**: abre el *CedarScan.dmg* descargado y arrastra **CedarScan** a la carpeta **Aplicaciones** que hay al
   lado. Después expulsa *CedarScan* en la barra lateral del Finder; el .dmg puede ir a la Papelera.
4. **Ábrela la primera vez.** CedarScan es gratis y de código abierto, pero no está registrada en Apple, así que la
   primera vez macOS la para («No se ha abierto "CedarScan"»):
   - pulsa **OK**, no *Trasladar a la Papelera*;
   - abre **Ajustes del Sistema → Privacidad y seguridad**, baja hasta *Se ha bloqueado "CedarScan"…* y pulsa **Abrir
     igualmente**; confirma con **Abrir igualmente** y la contraseña del Mac.
   - En macOS 13 y 14 hay un camino más corto: en Aplicaciones, clic con Control (o clic derecho) en CedarScan →
     **Abrir** → **Abrir**.

   A partir de ahí se abre como cualquier otra app.
5. **Escanea**: enciende el escáner, cierra Captura de Imagen o Vista Previa si están abiertas (un escáner atiende a un
   programa a la vez) y abre CedarScan. Está en inglés de serie; el idioma se cambia abajo, en la ventana. El manual
   ([español](docs/manual/CedarScan_Manual_ES.pdf), [English](docs/manual/CedarScan_Manual_EN.pdf)) lo explica con
   imágenes.
