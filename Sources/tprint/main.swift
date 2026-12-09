import Foundation
import PDFKit
import ThermalKit

let usage = """
tprint – print PDFs on the TATTMUSE / Phomemo A285M A4 thermal printer (USB / Bluetooth Classic)

USAGE
  tprint print <file.pdf> [options]     Print a PDF
  tprint preview <file.pdf> -o out.png  Render what would be printed (no printer needed)
  tprint testpage [options]             Print a calibration page (rulers, gray steps)
  tprint status [options]               Show printer status and identifiers
  tprint discover                       Find nearby Bluetooth A285M printers
  tprint calibrate-feed [options]       Print a strip to measure the head-to-tear-bar distance

OPTIONS
      --bluetooth <address>  use Bluetooth SPP instead of USB (XX:XX:XX:XX:XX:XX)
  -p, --paper <size>        a4 (default), letter, 110x146, 80x106, 53x70 or WxH in mm
  -O, --orientation <o>     auto (default) | portrait | landscape
  -s, --scale <mode>        fit (default) | fill | actual | <percent>, e.g. 80
  -m, --margin <mm>         blank margin on every side (default 0)
      --pages <list>        e.g. 1-3,5,8-  (default: all)
  -n, --copies <n>          default 1
  -d, --darkness <d>        default | light | medium | dark
      --dither <mode>       atkinson (default) | floyd | threshold
      --threshold <0-255>   black/white cut-off (default 128; higher = darker)
      --media <type>        continuous (default) | gap (labels) | blackmark
  -f, --feed <mm>           blank feed after the last page so it can be torn off
                            (continuous media only; default \(Int(PrintOptions.defaultFeedAfterMM)); 0 = none)
  -o, --output <file.png>   save a PNG preview (preview command defaults to preview.png)
                            multi-page previews are written as name-1.png, name-2.png, …
      --dry-run             render without printing (testpage and calibrate-feed only)
  -h, --help

EXAMPLES
  tprint print invoice.pdf
  tprint discover
  tprint status --bluetooth AA:BB:CC:DD:EE:FF
  tprint print invoice.pdf --bluetooth AA:BB:CC:DD:EE:FF
  tprint print slides.pdf -O landscape --pages 2-4 -d dark
  tprint print label.pdf -p 110x146 --media gap -s actual
  tprint preview doc.pdf -O landscape -o /tmp/p.png
"""

struct CLIError: LocalizedError { let errorDescription: String? ; init(_ s: String) { errorDescription = s } }

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
    exit(1)
}

func parseOptions(_ args: inout [String]) throws -> (PrintOptions, String?, String?) {
    var o = PrintOptions()
    var output: String?
    var bluetooth: String?
    var rest: [String] = []
    var i = 0
    func value(_ flag: String) throws -> String {
        i += 1
        guard i < args.count else { throw CLIError("\(flag) needs a value") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "--bluetooth":
            guard bluetooth == nil else { throw CLIError("--bluetooth may only be specified once") }
            let v = try value(a)
            guard let address = BluetoothPrinter.normalizedAddress(v) else {
                throw CLIError("bad Bluetooth address '\(v)'; use XX:XX:XX:XX:XX:XX from tprint discover")
            }
            bluetooth = address
        case "-p", "--paper":
            let v = try value(a); guard let p = PaperSize.parse(v) else { throw CLIError("unknown paper '\(v)'") }
            guard mmToDots(p.widthMM) <= maxPrintWidthDots else { throw CLIError("paper wider than 216 mm print head") }
            o.paper = p
        case "-O", "--orientation":
            let v = try value(a); guard let x = Orientation(rawValue: v.lowercased()) else { throw CLIError("bad orientation '\(v)'") }
            o.orientation = x
        case "-s", "--scale":
            let v = try value(a); guard let x = Scaling.parse(v) else { throw CLIError("bad scale '\(v)'") }
            o.scaling = x
        case "-m", "--margin":
            let v = try value(a); guard let x = Double(v), x >= 0 else { throw CLIError("bad margin '\(v)'") }
            o.marginMM = x
        case "--pages":
            let v = try value(a); guard let x = PageSelection(v) else { throw CLIError("bad page list '\(v)'") }
            o.pages = x
        case "-n", "--copies":
            let v = try value(a); guard let x = Int(v), x >= 1 else { throw CLIError("bad copies '\(v)'") }
            o.copies = x
        case "-d", "--darkness":
            let v = try value(a); guard let x = Darkness(rawValue: v.lowercased()) else { throw CLIError("bad darkness '\(v)'") }
            o.darkness = x
        case "--dither":
            let v = try value(a); guard let x = DitherMode(rawValue: v.lowercased()) else { throw CLIError("bad dither '\(v)'") }
            o.dither = x
        case "--threshold":
            let v = try value(a); guard let x = UInt8(v) else { throw CLIError("threshold must be 0-255") }
            o.threshold = x
        case "--media":
            switch try value(a).lowercased() {
            case "continuous": o.media = .continuous
            case "gap", "label", "labels": o.media = .gap
            case "blackmark", "mark": o.media = .blackMark
            case let v: throw CLIError("bad media '\(v)'")
            }
        case "-f", "--feed":
            let v = try value(a); guard let x = Double(v), x >= 0, x <= 200 else { throw CLIError("bad feed '\(v)'") }
            o.feedAfterMM = x
        case "-o", "--output": output = try value(a)
        case "-h", "--help": print(usage); exit(0)
        default:
            if a.hasPrefix("-") && a.count > 1 { throw CLIError("unknown option \(a)") }
            rest.append(a)
        }
        i += 1
    }
    args = rest
    return (o, output, bluetooth)
}

func writePreviews(_ pages: [MonoBitmap], to path: String) throws {
    let url = URL(fileURLWithPath: path)
    if pages.count == 1 { try pages[0].writePNG(to: url); print("preview: \(url.path)"); return }
    let base = url.deletingPathExtension().path, ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
    for (i, p) in pages.enumerated() {
        let u = URL(fileURLWithPath: "\(base)-\(i + 1).\(ext)")
        try p.writePNG(to: u); print("preview: \(u.path)")
    }
}

func openPrinter(bluetooth: String?) throws -> any PrinterConnection {
    if let bluetooth { return try BluetoothPrinter(address: bluetooth) }
    return try USBPrinter()
}

func printPages(_ pages: [MonoBitmap], options: PrintOptions, bluetooth: String?) throws {
    let printer = try openPrinter(bluetooth: bluetooth)
    var lastPct = -1
    try PrintJob.run(pages, options: options, printer: printer) { event in
        switch event {
        case .status(let s):
            print("printer: battery \(s.battery.map { "\($0)%" } ?? "?"), firmware \(s.firmware ?? "?")")
        case .waitingForPrinter: break
        case .sending(let p, let n, let sent, let total):
            let pct = sent * 100 / max(total, 1)
            if pct / 10 != lastPct / 10 || sent == total {
                print("\rpage \(p)/\(n): \(pct)%", terminator: sent == total ? "\n" : ""); fflush(stdout)
            }
            lastPct = pct
        case .pageDone: lastPct = -1
        case .finished: print("done")
        }
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(0) }
args.removeFirst()

do {
    switch command {
    case "discover":
        guard args.isEmpty else { throw CLIError("discover takes no arguments") }
        let printers = try BluetoothPrinter.discover()
        if printers.isEmpty { print("No Bluetooth A285M printers found. Check power and disconnect other apps.") }
        for printer in printers { print("\(printer.address)  \(printer.name)") }
    case "status":
        let (_, _, bluetooth) = try parseOptions(&args)
        guard args.isEmpty else { throw CLIError("status takes no positional arguments") }
        print(try openPrinter(bluetooth: bluetooth).status())
    case "print", "preview":
        let (options, output, bluetooth) = try parseOptions(&args)
        guard let file = args.first else { throw CLIError("missing PDF file") }
        let doc = try PDFRenderer.open(URL(fileURLWithPath: file))
        let pages = try PDFRenderer.prepare(doc, options: options)
        print("\(file): \(pages.count) page(s) -> \(options.paper), \(pages[0].widthDots)x\(pages[0].height) dots")
        if command == "preview" {
            try writePreviews(pages, to: output ?? "preview.png")
        } else {
            if let output { try writePreviews(pages, to: output) }
            try printPages(pages, options: options, bluetooth: bluetooth)
        }
    case "testpage":
        let dryRun = args.contains("--dry-run")
        args.removeAll { $0 == "--dry-run" }
        let (options, output, bluetooth) = try parseOptions(&args)
        let pages = try PDFRenderer.prepare(TestPage.make(paper: options.paper), options: options)
        if let output { try writePreviews(pages, to: output) }
        if !dryRun { try printPages(pages, options: options, bluetooth: bluetooth) }
    case "calibrate-feed":
        let dryRun = args.contains("--dry-run")
        args.removeAll { $0 == "--dry-run" }
        var (options, output, bluetooth) = try parseOptions(&args)
        options.feedAfterMM = 0
        options.scaling = .actual
        options.orientation = .portrait
        options.dither = .threshold
        options.paper = PaperSize(name: "strip", widthMM: options.paper.widthMM, heightMM: 60)
        let pages = try PDFRenderer.prepare(TestPage.feedCalibration(paperWidthMM: options.paper.widthMM), options: options)
        if let output { try writePreviews(pages, to: output) }
        if dryRun { exit(0) }
        try printPages(pages, options: options, bluetooth: bluetooth)
        print("Read the number at the tear edge and pass it as --feed <mm>.")
    case "-h", "--help", "help":
        print(usage)
    default:
        throw CLIError("unknown command '\(command)'\n\n\(usage)")
    }
} catch {
    fail(error.localizedDescription)
}
