import Foundation

public enum PrintEvent {
    case status(PrinterStatus)
    case waitingForPrinter(page: Int, of: Int)
    case sending(page: Int, of: Int, bytesSent: Int, bytesTotal: Int)
    case pageDone(page: Int, of: Int)
    case finished
}

public enum PrintJob {
    /// Builds the byte stream for one page, mirroring the vendor driver's USB path for model A285M.
    public static func encode(_ page: MonoBitmap, options: PrintOptions) -> Data {
        var d = Data()
        d += PrinterCommand.media(options.media)
        if let density = PrinterCommand.density(options.darkness) { d += density }
        d += PrinterCommand.uncompressed
        d += PrinterCommand.rasterHeader(widthBytes: page.widthBytes, height: page.height)
        d += page.data
        // Driver feeds one line after continuous pages that are not A4/Letter sheets.
        if options.media == .continuous && !options.paper.isStandardSheet { d += PrinterCommand.feedLines(1) }
        return d
    }

    /// Sends pages to the printer. Checks paper/cover first and waits for the printer to be idle between pages.
    public static func run(_ pages: [MonoBitmap], options: PrintOptions, printer: any PrinterConnection,
                           onEvent: @escaping (PrintEvent) -> Void = { _ in }) throws {
        let status = try printer.status()
        onEvent(.status(status))
        if status.paperPresent == false { throw PrinterError.notReady("out of paper") }
        if status.coverOpen == true { throw PrinterError.notReady("cover is open") }
        if status.overheated == true { throw PrinterError.notReady("print head overheated, wait a moment") }

        let sequence = (0..<max(1, options.copies)).flatMap { _ in pages }
        for (i, page) in sequence.enumerated() {
            let n = i + 1
            onEvent(.waitingForPrinter(page: n, of: sequence.count))
            guard try printer.waitUntilIdle() else { throw PrinterError.notReady("printer stayed busy") }
            let bytes = encode(page, options: options)
            try printer.write(bytes) { sent, total in
                onEvent(.sending(page: n, of: sequence.count, bytesSent: sent, bytesTotal: total))
            }
            // Surface paper-out / overheat reported during printing.
            for m in StatusMessage.parse(printer.read(timeout: 0.3)) {
                if m == .paper(present: false) { throw PrinterError.notReady("ran out of paper on page \(n)") }
                if m == .transferError { throw PrinterError.io("printer reported a transfer error on page \(n)") }
            }
            onEvent(.pageDone(page: n, of: sequence.count))
        }
        if options.media == .continuous, options.feedAfterMM > 0, let last = sequence.last {
            try printer.write(PrinterCommand.uncompressed + PrinterCommand.blankFeed(mm: options.feedAfterMM, widthBytes: last.widthBytes))
        }
        guard try printer.waitUntilIdle() else { throw PrinterError.notReady("printer stayed busy after sending") }
        onEvent(.finished)
    }
}
