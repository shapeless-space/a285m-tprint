import Foundation
import IOKit
import IOUSBHost

public enum PrinterError: LocalizedError {
    case notFound
    case openFailed(String)
    case io(String)
    case notReady(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "Printer not found. Is it switched on and connected by USB? tprint does not support Bluetooth."
        case .openFailed(let s): return "Cannot open printer: \(s)"
        case .io(let s): return "USB I/O error: \(s)"
        case .notReady(let s): return "Printer not ready: \(s)"
        }
    }
}

/// Raw USB connection to the printer's USB printer-class interface (bulk OUT 0x02 / bulk IN 0x81).
public final class USBPrinter {
    public static let vendorID = 0x0483
    public static let productID = 0x5740

    private let interface: IOUSBHostInterface
    private let outPipe: IOUSBHostPipe
    private let inPipe: IOUSBHostPipe

    /// Finds and opens the first connected printer.
    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, Self.matching(
            className: "IOUSBHostInterface", extra: ["bInterfaceNumber": 0, "bInterfaceClass": 7]))
        guard service != 0 else { throw PrinterError.notFound }
        defer { IOObjectRelease(service) }
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
            outPipe = try interface.copyPipe(withAddress: 0x02)
            inPipe = try interface.copyPipe(withAddress: 0x81)
        } catch {
            throw PrinterError.openFailed(error.localizedDescription)
        }
    }

    deinit { interface.destroy() }

    /// Whether a printer is plugged in (does not open it).
    public static func isConnected() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching(className: "IOUSBHostDevice", extra: [:]))
        if service != 0 { IOObjectRelease(service); return true }
        return false
    }

    private static func matching(className: String, extra: [String: Int]) -> CFDictionary {
        let dict = IOServiceMatching(className) as NSMutableDictionary
        var props: [String: Int] = ["idVendor": vendorID, "idProduct": productID]
        props.merge(extra) { $1 }
        dict[kIOPropertyMatchKey] = props
        return dict
    }

    /// Writes data in chunks. The printer throttles via NAK while it prints, so timeouts are generous.
    public func write(_ data: Data, chunkSize: Int = 8192, progress: ((Int, Int) -> Void)? = nil) throws {
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            let chunk = NSMutableData(data: data.subdata(in: offset..<end))
            var sent = 0
            do {
                try outPipe.__sendIORequest(with: chunk, bytesTransferred: &sent, completionTimeout: 60)
            } catch {
                throw PrinterError.io(error.localizedDescription)
            }
            offset += sent
            progress?(offset, data.count)
            if sent == 0 { throw PrinterError.io("printer accepted 0 bytes") }
        }
    }

    /// Reads whatever the printer sends within `timeout` seconds (empty on timeout).
    public func read(timeout: TimeInterval = 0.5) -> [UInt8] {
        var collected: [UInt8] = []
        while true {
            let buf = NSMutableData(length: 64)!
            var got = 0
            do {
                try inPipe.__sendIORequest(with: buf, bytesTransferred: &got, completionTimeout: timeout)
            } catch {
                return collected // timeout => done
            }
            if got == 0 { return collected }
            collected += [UInt8](buf.prefix(got))
        }
    }

    /// Sends a query and returns decoded replies.
    public func query(_ cmd: Data, timeout: TimeInterval = 0.5) throws -> [StatusMessage] {
        try write(cmd)
        return StatusMessage.parse(read(timeout: timeout))
    }

    public func status() throws -> PrinterStatus {
        var st = PrinterStatus()
        for q in [PrinterCommand.queryBattery, PrinterCommand.queryPaper, PrinterCommand.queryCover,
                  PrinterCommand.queryTemperature, PrinterCommand.queryFirmware, PrinterCommand.querySerial] {
            for m in try query(q) { st.apply(m) }
        }
        return st
    }

    /// Polls until the printer reports idle (`1A 0F 0C`), like the vendor driver's `waitFree`.
    @discardableResult
    public func waitUntilIdle(timeout: TimeInterval = 180) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try query(PrinterCommand.queryBusy, timeout: 1).contains(.idle) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }
}
