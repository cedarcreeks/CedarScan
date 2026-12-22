# Notice

## Code: MIT licence

CedarScan's source code is under the MIT licence ([LICENSE](LICENSE)): use it, change it, ship it, commercially or not,
keeping the copyright notice. It comes with no warranty.

## What the MIT licence does not cover

- **The CedarLabs and CedarScan names and symbol** (the icon, `brand/`, and the names in the app and the docs) identify
  this project and its author. They are not licensed under MIT: a fork or a derived app needs its own name and icon. You
  may say it is *based on CedarScan*.
- **The example photographs** in the manual (`docs/manual/`) are © cedarcreeks, all rights reserved. They show what the
  scanner and the app do; they are not part of the software.

## Epson

CedarScan is made by CedarLabs. It is **not made by, endorsed by or affiliated with Seiko Epson Corporation**. Epson,
Epson Scan and Perfection are trademarks of Seiko Epson Corporation, used here only to say which scanner the app works
with. **Epson's driver is not included** and is not redistributed: each person downloads *ICA Scanner Driver* from
Epson's support site and accepts Epson's own licence for it. CedarScan talks to the scanner through that driver and
Apple's ImageCaptureCore or, with a Perfection V100 and if you choose it, through its own driver ([driver/](driver/)). That
one was written from scratch by watching, on the USB cable, what Epson's driver says to a scanner we own, so that the
scanner can go on being used; nothing was decompiled. It contains no Epson code, data or firmware: the firmware the scanner
needs is read, on each person's Mac, from the Epson driver they installed.

## Apple

macOS, Image Capture and Apple Silicon are trademarks of Apple Inc. CedarScan uses Apple's public frameworks; it is not
made by or affiliated with Apple.

---

**En español.** El código es MIT. El nombre y el símbolo de CedarLabs y CedarScan no entran en esa licencia (un fork
lleva su propio nombre e icono) y las fotos de ejemplo del manual tienen todos los derechos reservados. CedarScan no es de
Epson ni está afiliada a Epson; el driver de Epson no va incluido: cada uno lo descarga de Epson y acepta su licencia. El
driver propio para el V100 está escrito desde cero, mirando en el cable USB lo que el de Epson le dice a un escáner nuestro; no
lleva código, datos ni firmware de Epson.
