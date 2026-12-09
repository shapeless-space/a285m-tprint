---
name: tprint
description: Preview or print PDFs on a TATTMUSE / Phomemo A285M USB or Bluetooth thermal printer, check printer status, or calibrate paper feed with tprint on macOS.
compatibility: Requires macOS 13+ and the tprint CLI. Physical jobs require an A285M over USB or Bluetooth Classic SPP; previews run without the printer.
---

# tprint

Run `tprint --help` for the current flags. If `tprint` is absent and you have a source checkout, run `swift build -c release --product tprint` there and use `"$(swift build -c release --show-bin-path)/tprint"`. Otherwise ask where the CLI is installed.

For Bluetooth, run `tprint discover`. If one printer is found, use its address; if several are found and the intended device is unclear, ask which one. If none are found, report that and check printer power and other connected apps. Pass `--bluetooth "$address"` to status and every print/calibration command: jobs do not discover or select a Bluetooth printer automatically. USB remains the default. Bluetooth discovery, status, and an A4 test-page print have been verified on an A285M, including user-confirmed physical output.

## PDF jobs

1. **Scope.** Resolve the exact PDF and use only the pages and copies requested. If more files match than the user asked for, resolve which to use before printing. Quote paths. Match paper size and media to the loaded stock; `status` cannot identify the stock. For a PDF already sized to its label stock, use `--scale actual --dither threshold` to preserve size and sharpen barcodes.
2. **Preview.** Use `tprint preview "$pdf" -o "$preview"` with the intended layout and page flags, and choose the PNG path in a fresh temporary directory. Check for clipping, unintended rotation, and readable barcodes when relevant. Multi-page previews append `-1`, `-2`, etc. in output order. A preview request ends here.
3. **Print.** An explicit print request authorizes that job. Check `tprint status` and resolve paper-out, open cover, overheating, or connection errors before sending. Run `tprint print "$pdf"` with the same layout and page flags plus any requested copies. Use the command's exit status and `done` to report what the CLI completed; a successful command does not verify the physical result. If a job fails after sending starts, report possible partial output and check with the user before reprinting.

## Calibration

`testpage` and `calibrate-feed` print unless given `--dry-run`. Add `--dry-run -o "$preview"` to render first. For a requested feed calibration, print the strip, ask the user to read the number at the tear edge, and use that reading for `--feed` on future continuous-media jobs.

Redact the serial number from shared `status` output. Keep local PDFs and previews on the Mac unless the user asks to share them.
