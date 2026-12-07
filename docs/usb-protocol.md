# A285M USB protocol

The TATTMUSE / Phomemo A285M (USB VID `0x0483`, PID `0x5740`) uses printer-class interface 0, bulk OUT `0x02`, and bulk IN `0x81`. The print head is 203 dpi, with a maximum width of 1728 dots (about 216 mm).

The commands below were reverse engineered from the vendor CUPS filter `rastertoM08F` (model 77832) and verified over USB. No vendor driver files are included.

| Bytes | Meaning |
|---|---|
| `1F 11 0B` / `1F 11 0A` / `1F 11 26` | Media: continuous / gap / black mark |
| `1F 11 02 01` / `1F 11 02 02` / `1F 11 02 04` | Density: light / medium / dark (omit for printer default) |
| `1F 11 35 00` | Uncompressed raster follows (`01` selects LZO, used by the driver over Bluetooth) |
| `1D 76 30 00 wL wH hL hH` + data | ESC/POS `GS v 0`: width in bytes, height in rows; 1 bit/dot, MSB on the left, 1 = black |
| `1F 11 43` → `1A 0F 0C` | Busy query; `1A 0F 0C` means idle |
| `1F 11 08` → `1A 04 nn` | Battery percent |
| `1F 11 11` → `1A 06 89` / `1A 06 88` | Paper present / out |
| `1F 11 12` → `1A 05 98` / `1A 05 99` | Cover closed / open |
| `1F 11 13` → `1A 03 A8` / `1A 03 A9` | Temperature OK / overheated |
| `1F 11 07` → `1A 07 a b c` | Firmware a.b.c |
| `1F 11 09` → `1A 08 <ascii>` | Serial number |

Send one raster per page (A4 is 1680 × 2374 dots) and wait for idle between pages. USB transfers are throttled by the printer to its print speed; an A4 page takes roughly 40 seconds on the tested unit.
