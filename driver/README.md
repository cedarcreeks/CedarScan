# cedar-v100

A driver for the **Epson Perfection V100 Photo** on macOS, written in Rust. It talks to the scanner over USB, without
Epson's Image Capture driver in between. CedarScan carries it and runs it as a separate program (*Driver → CedarScan* in
its window); it can also be used alone:

```sh
cedar-v100 info
cedar-v100 scan --source film --ppi 2400 --type color48 --area 5,49,23,35 --out frame.tif   # millimetres: X,Y,WIDTH,HEIGHT
```

| | |
|---|---|
| Film | 300, 600, 1200, 2400, 3200 ppi, and 4800 and 6400 as Epson's driver makes them; any other from 50 up, reduced |
| Glass | 150, 300, 600 ppi whole; 1200, 2400 and 3200 for part of it |
| Types | `color48`, `color24`, `gray16`, `gray8`: TIFF with gamma 1.8 and its profile, like Epson's |
| Exit codes | 0 done · 2 wrong order · 3 no scanner · 4 cancelled (SIGINT, SIGTERM) · 5 scanner or USB · 6 file · 7 another program has it · 8 too wide for that resolution |

**Epson's driver has to be installed** (the [ICA Scanner Driver](https://ftp.epson.com/drivers/ESICA_5.8.23.dmg)): the
V100 has no firmware of its own, it is loaded each time the scanner is switched on, and Epson's licence does not allow
passing it on. This driver reads it from Epson's (`Esfw66.bin`) and has none of Epson's code or data inside.

## How it was made

Epson does not document this scanner. Every command here comes from a USB recording of Epson's own Windows driver at
work: 28 scans of film and glass at every resolution, compared until each byte sent was explained. **What was not seen
in a recording is not sent**: a request outside that is refused with a reason. Nothing was decompiled.

Colour and grey on film were matched to the files Epson's **Mac** driver saves: every tone is within about one level of
255. With prints on the glass the colour is close but has not been matched yet, and dark tones come out a little lighter
than Epson's. It does not invert negatives and has no black & white (1 bit) nor any of Epson's corrections.

## Building and testing

```sh
cargo build --release     # the program, in target/release
cargo test                # no scanner needed: a simulated one answers, and breaks in every way a real one has
```

The recordings are not public, because they contain Epson's firmware: the tests that replay them, byte by byte, are kept
in CedarLabs, against this same code. `src/v100.rs` is the protocol, `src/area.rs` what each area needs (sensor, motor,
reads), `src/exposure.rs`, `src/calibration.rs` and `src/glass.rs` the light, `src/image.rs` the picture, `src/mac.rs` USB.

It only knows the V100 (USB `04b8:012d`). Other models of the family need their own recordings: open an issue if you can
make them.
