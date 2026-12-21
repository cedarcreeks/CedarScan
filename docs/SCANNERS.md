# Scanners

CedarScan drives the scanner through **Epson's ICA Scanner Driver** (version 5.8.23), so in principle it works
with every scanner that driver lists: **226 Epson models**, **48 of them with a film unit**. Only the
Perfection V100 Photo has been tried. On the others the scanning itself goes through the same driver and the same
calls; what may differ is the film holder (automatic frame detection reads 35 mm strips, one or several side by
side, tried on the V100's holder and on synthetic holders of two to four strips; with slides and medium format,
draw the frames by hand) and which of Epson's corrections each model offers (CedarScan shows only the ones the
driver reports).

**Epson Scan 2 on macOS** says what Epson lists for the model in its FAQ
[KA-01341](https://www.epson.eu/en_EU/faq/KA-01341): Epson Scan is 32-bit and stopped working after macOS 10.14; for the models marked *no*, Epson
only offers its Image Capture driver, and CedarScan gives them Epson Scan's controls back. *Not listed*: Epson's FAQ
does not mention the model.

**Tried one?** Open an issue saying the model, your Mac and macOS version, and what worked: this page will say so.

Install the driver from your model's page on Epson's support site (*ICA Scanner Driver*); for the V100, see the
[README](../README.md). Scanners from other makers that macOS's Image Capture sees may also work, without Epson's
corrections: not tried.

Generated from the driver by `scripts/epson_models.py`.

## With a film unit (48)

| Model | Also sold as | USB id | Driver's highest resolution | Epson Scan 2 on macOS | Status |
|---|---|---|---|---|---|
| CC-700 |  | 04b8:0108 | 4800 ppi | not listed | Same driver, not tried yet |
| Expression 10000XL | ES-10000G | 04b8:0129 | 6400 ppi | yes | Same driver, not tried yet |
| Expression 11000XL | ES-G11000 | 04b8:014b | 6400 ppi | yes | Same driver, not tried yet |
| Expression 1600 | ES-2000 | 04b8:0107 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Expression 1640XL | ES-8500 | 04b8:0109 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Expression 1680 | ES-2200 | 04b8:010e | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| F-3200 |  | 04b8:080a | 6400 ppi | not listed | Same driver, not tried yet |
| GT-X970 |  | 04b8:0135 | 6400 ppi | not listed | Same driver, not tried yet |
| Perfection 1200 | GT-7600 | 04b8:0104 | 4800 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1240 | GT-7700 | 04b8:010b | 4800 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1250 | GT-7200 | 04b8:010f | 1200 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1260 | GT-7300 | 04b8:011d | 1200 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1640 | GT-8700 | 04b8:010a | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1650 | GT-8200 | 04b8:0110 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1660 | GT-8300 | 04b8:011e | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 1670 | GT-8400 | 04b8:011f | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 2400 | GT-9300 | 04b8:011b | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 2450 | GT-9700 | 04b8:0112 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 2480/2580 | GT-F500/GT-F550 | 04b8:0121 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 3170 | GT-9400 | 04b8:0116 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 3200 | GT-9800 | 04b8:011c | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 3490/3590 | GT-F520/GT-F570 | 04b8:0122 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 4180 | GT-F600 | 04b8:0118 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 4490 | GT-X750 | 04b8:0119 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 4870 | GT-X700 | 04b8:0128 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection 4990 | GT-X800 | 04b8:012a | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V100 | GT-S600/GT-F650 | 04b8:012d | 4800 ppi | **no**, Image Capture only | Tested: preview, frame detection, 48-bit scans, Epson's corrections (macOS 27.3, Apple Silicon) |
| Perfection V200 | GT-F670 | 04b8:012e | 4800 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V30/V300 | GT-S620/GT-F720 | 04b8:0131 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V33/V330 | GT-S630/F730 | 04b8:0142 | 6400 ppi | yes | Same driver, not tried yet |
| Perfection V350 | GT-F700 | 04b8:012f | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V37/V370 | GT-S640/F740 | 04b8:014a | 6400 ppi | yes | Same driver, not tried yet |
| Perfection V500 | GT-X770 | 04b8:0130 | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V550 |  | 04b8:013b | 6400 ppi | yes | Same driver, not tried yet |
| Perfection V600 | GT-X820 | 04b8:013a | 6400 ppi | yes | Same driver, not tried yet |
| Perfection V700/V750 | GT-X900 | 04b8:012c | 6400 ppi | **no**, Image Capture only | Same driver, not tried yet |
| Perfection V800/V850 | GT-X980 | 04b8:0151 | 6400 ppi | yes | Same driver, not tried yet |
| PM-A920 |  | 04b8:082a | 6400 ppi | not listed | Same driver, not tried yet |
| PM-A950 |  | 04b8:081d | 6400 ppi | not listed | Same driver, not tried yet |
| PM-A970 |  | 04b8:0828 | 6400 ppi | not listed | Same driver, not tried yet |
| PM-T990 |  | 04b8:0829 | 6400 ppi | not listed | Same driver, not tried yet |
| RX520/RX530/PM-A750 | PM-A750 | 04b8:081a | 4800 ppi | not listed | Same driver, not tried yet |
| RX620/RX630/PM-A870 | PM-A870 | 04b8:0811 | 6400 ppi | not listed | Same driver, not tried yet |
| RX640/RX650/PM-A890 | PM-A890 | 04b8:081c | 6400 ppi | not listed | Same driver, not tried yet |
| Stylus CX7700/CX7800 |  | 04b8:081f | 4800 ppi | not listed | Same driver, not tried yet |
| Stylus Photo RX500/RX510 |  | 04b8:0807 | 6400 ppi | not listed | Same driver, not tried yet |
| Stylus Photo RX600/PM-A850 | PM-A850 | 04b8:0806 | 6400 ppi | not listed | Same driver, not tried yet |
| Stylus Photo RX700/PM-A900 | PM-A900 | 04b8:0810 | 6400 ppi | not listed | Same driver, not tried yet |

## Flatbed only (178)

Prints and documents; no film unit. Same driver, not tried yet.

AL-CX11 (LP-A500), AL-CX21, AL-MX20, AL-MX300, Arisan 725/EP-803A/TX/PX720 (EP-803A/EP-803AW), Artisan 700/PX700W/EP-801A (EP-801A), Artisan 710/PX710W/EP-802A (EP-802A), Artisan 800/PX800/EP-901A (EP-901A/901F), Artisan 810/PX810/EP-902A (EP-902A), Artisan 835/EP-903A/TX/PX820FWD (EP-903A/903F), Artisan630 (EP-704A), Artisan730/PX730/TX730 (EP-804A/804AW/804AR), Artisan837/PX830 (EP-904A/904F), CC-500L, CC-550L/1000 ICS (CC-550L), CX2800/CX2900/CX4080/ME200, CX3100/CX3200/CC-570L (CC-570L), CX3500/CX3600/PX-A550 (PX-A550), CX3900/DX4000/PX-A620 (PX-A620), CX4300/5500/DX4400, CX4700/4800/DX4800/PX-A650 (PX-A650), CX5100/CX5200/CC-600PX (CC-600PX), CX5900/6000/DX6000/PX-A720 (PX-A720), CX6900F/CX7000F/DX7000F, CX7300/DX7400/PX-A640 (PX-A640), CX8300/DX8400/PX-A740 (PX-A740), CX9300F/DX9400F/PX-FA700 (PX-FA700), DS-30, DS-40, DS-50000/60000/70000, DS-510, DS-520, DS-5500/6500/7500, DS-560, EP-10VA Series, EP-705A, EP-707A Series, EP-708A Series, EP-774A, EP-808A Series, EP-977A3 Series, ES-6000H/HS, ET-2500 Series, ET-2550 Series, ET-4500 Series, ET-4550 Series (EW-M660FT Series), FF-640, GT-1500 (GT-D1000), GT-15000 (ES-7000H), GT-20000 (ES-H7200), GT-2500 (ES-H300), GT-S50 (ES-D200), GT-S55, GT-S80 (ES-D400), GT-S85 (ES-D350), GT-X830, K200, K300, L200, L210/L350, L220/L360 Series, L355/L358, L365/L366 Series, L455 Series, L550, L565/L566 Series, L850 Series, LP-M5000, LP-M5300, LP-M5500, LP-M5600, LP-M6000, LP-M8040, M200, ME-100, ME-303 (PX-405A), ME350, NX TX SX100/ME300/PX-401A (PX-401A), NX120/SX125/TX121, NX130/SX130/TX130/ME 340, NX200/TX200/SX200, NX210/TX210/SX210/ME 510, NX230/SX235/TX230, NX300/TX BX300F/ME 600F, NX400/TX400/SX400/PX-501A (PX-501A), NX410/TX410/SX410, NX420/TX420W/SX420W/SX425W, NX430/SX440/TX435, NX510/SX510/TX550/PX-502A (PX-502A), NX530/NX635/BX535/SX535 (PX-504A), Perfection 610 (GT-6600), Perfection 640 (GT-6700), Perfection V19, Perfection V39 (GT-S650), PM-A700, PM-T960, PX-403A, PX-404A/SX230/TX235/ME530 (PX-404A), PX-434A/NX330/SX430/TX430 (PX-434A), PX-503A/WF 625/TX560/BX525 (PX-503A), PX-673F/WF 840/BX925 (PX-673F), PX-M160T Series, PX660/EP-703A (EP-703A), RX560/RX580/RX590/PM-A820 (PM-A820), RX585/RX595/RX610/PM-A840 (PM-A840), RX680/RX685/RX690/PM-A940 (PM-A940), Stylus CX4100/DX4200, Stylus CX4500/CX4600, Stylus CX4900/DX5000, Stylus CX5300/CX5400, Stylus CX5700F/CX5800F, Stylus CX6300/CX6400, Stylus CX6500/CX6600, Stylus Photo RX420/RX430, SX110/PX-402A (PX-402A), TX220/SX218/NX220/ME 520, TX650/PX650/EP-702A (EP-702A), WF 310/TX BX310FN/ME 650FN, WF 320/BX305F/TX320F/ME620, WF 520/TX525/BX320, WF 600/SX600FW/PX-601F (PX-601F), WF 610/SX610FW/PX-602F (PX-602F), WF 630/BX/TX/SX620/ME 960 (PX-603F), WF-2510 (PX-505F), WF-2520/2530/2540 (PX-535F), WF-2630 Series, WF-2650/2660 Series (PX-M650A/M650F), WF-2750/2760 Series, WF-3520/3530/3540 (PX-605F/675F), WF-3620/3640 Series (PX-M740F/M741F), WF-4630/4640 Series, WF-5620/5690 Series (PX-M840F), WF-6530 Series (PX-M860F), WF-6590 Series, WF-7510 (PX-1600F), WF-7520 (PX-1700F), WF-7610/7620 Series (PX-M5040F/M5041F), WF-8510/8590 Series (PX-M7050 Series), WF-M1560, WF-M5690 Series (PX-M350F), WF-R4640/R5690 Series (PX-M840FX), WF-R8590 Series (PX-M7050FX Series), WorkForce 500, WorkForce435/BX305Plus, WorkForce545/BX630/ME940, WorkForce645/BX635, WorkForce845/BX935, WP-4510/4520/4530/4540 (PX-B750F), WP-4590, WP-M4520/M4590 (PX-K751F), XP-100 (PX-045A), XP-200/ME-301, XP-210 Series (PX-046A Series), XP-220 Series (PX-047A Series), XP-230 Series (PX-048A Series), XP-300/XP-400/ME-400 (PX-435A), XP-310 Series (PX-436A Series), XP-320 Series (PX-437A Series), XP-330 Series, XP-410 Series, XP-420 Series, XP-430 Series, XP-510 Series (EP-706A Series), XP-520/620 Series (EP-777A Series), XP-530/630 Series (EP-778A Series), XP-600 (EP-775A/775AW), XP-610 Series (EP-776A Series), XP-700, XP-710 Series (EP-806A Series), XP-720/760 Series (EP-807A Series), XP-750 (EP-805A/805AW/805AR), XP-800 (EP-905A), XP-810 Series (EP-906F Series), XP-820/860 Series (EP-907F Series), XP-830 Series, XP-850 (EP-905F), XP-950 Series (EP-976A3 Series), XP-960 Series (EP-978A3 Series).
