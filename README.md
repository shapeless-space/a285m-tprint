# tprint for TATTMUSE / Phomemo A285M

Print PDFs on the **A285M** portable thermal printer from the macOS command line. `tprint` connects directly over USB or Bluetooth Classic (SPP); it needs no vendor driver, CUPS queue, or Python dependencies.

This is an independent tool tested on the TATTMUSE / Phomemo A285M. USB printing, Bluetooth discovery/status, and a Bluetooth A4 test-page print have been verified on hardware, with the Bluetooth test-page output confirmed by the user. Compatibility with other models has not been verified.

## Build and install

Requires macOS 13 or newer and a Swift 5.9 or newer macOS toolchain (Xcode or Command Line Tools for Xcode).

```sh
git clone https://github.com/shapeless-space/a285m-tprint.git
cd a285m-tprint
swift build -c release
"$(swift build -c release --show-bin-path)/tprint" --help
```

To install for your user without `sudo` (add `$HOME/.local/bin` to `PATH` if needed):

```sh
mkdir -p "$HOME/.local/bin"
install -m 755 "$(swift build -c release --show-bin-path)/tprint" "$HOME/.local/bin/tprint"
```

## Preview and print

```sh
# Preview the selected pages without opening the printer; writes page-1.png and page-2.png.
tprint preview slides.pdf -O landscape --pages 2-3 -o page.png

# Connect the printer over USB, load the matching paper, then check and print.
tprint status
tprint print slides.pdf -O landscape --pages 2-3

# Use actual size and threshold dithering for a label already sized for the stock.
tprint print label.pdf -p 110x146 --media gap -s actual --dither threshold
```

By default, `print` uses A4, automatic orientation, and fit-to-page scaling. Preview uses the same raster as printing. The `-o` path is used as-is for one page; multiple pages get numbered filenames starting at `1`, even when the source selection starts later. Existing previews with those names are replaced. `tprint --help` lists all options.

For shipping labels, match the loaded paper size, preserve the intended scale, and check the preview for cropped or fuzzy barcodes. Try a single copy first and scan the printed barcode before printing more.

## Bluetooth

Turn the printer on and disconnect any phone app or other utility using it. Enable Bluetooth on the Mac and allow your terminal or IDE in **System Settings > Privacy & Security > Bluetooth** if prompted.

```sh
# Scan nearby A285M printers; prints a Bluetooth MAC address and device name.
tprint discover

# Substitute the address from discovery. Colons and hyphens are both accepted.
tprint status --bluetooth XX:XX:XX:XX:XX:XX
tprint print invoice.pdf --bluetooth XX:XX:XX:XX:XX:XX
```

USB remains the default. `--bluetooth` also works with `testpage` and `calibrate-feed`; preview and `--dry-run` never open either connection. The address is a Bluetooth Classic MAC address, not a BLE UUID. The CLI discovers the serial channel via SDP rather than assuming channel 1; pairing ahead of time is not required on the tested A285M. Discovery only lists names containing `A285M`; printing commands do not automatically discover or select a Bluetooth printer.

Status was verified on an A285M-Q672: battery, paper, cover, temperature, firmware, and serial responses work over RFCOMM. The Bluetooth print path currently sends the same uncompressed raster commands as USB, chunked to the negotiated RFCOMM MTU with flow control. The vendor driver uses LZO compression over Bluetooth; compressed transfers are not implemented. Bluetooth verification so far covers a single A4 test page; other paper sizes and longer jobs have not yet been physically checked. Do not automatically retry failed jobs: output may be partial.

## Calibration and troubleshooting

- `tprint testpage` prints rulers and gray steps. Add `--dry-run -o test.png` to render without touching the printer.
- `tprint calibrate-feed` prints a 60 mm strip. Read the number at the tear edge and pass it to subsequent jobs as `--feed <mm>`. Continuous media gets 6 mm of blank feed after the last page by default; use `--feed 0` to disable it. Extra feed also leaves a blank lead-in on the next job after tearing.
- If `tprint status` cannot find the printer, confirm it is on and connected with a USB data cable. If it cannot open the printer, close any vendor utility using it and reconnect the device. Check the loaded paper and cover before retrying a print; an interrupted job may already have fed or printed part of a page.
- `tprint status` includes the device serial number. Redact it when sharing logs.

## Agent skill

Install [`skills/tprint`](skills/tprint/SKILL.md) into your agent client's skills directory for PDF preview, printing, and calibration. The skill runs `tprint` locally; install the CLI separately and make it available on the agent host's `PATH`.

## Development

Run `swift test` on macOS. The tests cover layout, rasterization, and protocol encoding without a printer. See [USB protocol notes](docs/usb-protocol.md) for the command set used by the tool.
