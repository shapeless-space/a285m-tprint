import Foundation

/// Command set used by the TATTMUSE / Phomemo A285M A4 thermal printer.
///
/// Reverse engineered from the vendor CUPS filter `rastertoM08F` (QY_Printer driver 2.11, model 77832)
/// and verified against the device over USB.
public enum PrinterCommand {
    /// Media tracking. `continuous` = roll / fan-fold paper, `gap` = die-cut labels, `blackMark` = marked paper.
    public static func media(_ media: MediaType) -> Data { Data([0x1F, 0x11, media.rawValue]) }

    /// Print density. `nil` keeps the printer's own setting.
    public static func density(_ d: Darkness) -> Data? {
        switch d {
        case .printerDefault: return nil
        case .light: return Data([0x1F, 0x11, 0x02, 0x01])
        case .medium: return Data([0x1F, 0x11, 0x02, 0x02])
        case .dark: return Data([0x1F, 0x11, 0x02, 0x04])
        }
    }

    /// Announces that the following raster is sent uncompressed (the vendor driver uses 0x01 + LZO over Bluetooth only).
    public static let uncompressed = Data([0x1F, 0x11, 0x35, 0x00])

    /// ESC/POS `GS v 0` raster header: width in bytes, height in dots, both little endian.
    public static func rasterHeader(widthBytes: Int, height: Int) -> Data {
        precondition(widthBytes > 0 && widthBytes <= 0xFFFF && height > 0 && height <= 0xFFFF)
        return Data([0x1D, 0x76, 0x30, 0x00,
                     UInt8(widthBytes & 0xFF), UInt8(widthBytes >> 8),
                     UInt8(height & 0xFF), UInt8(height >> 8)])
    }

    /// Feeds paper by sending blank raster rows (works on every firmware, unlike ESC J / ESC d line pitch).
    public static func blankFeed(mm: Double, widthBytes: Int) -> Data {
        let rows = Int((mm / 25.4 * 203).rounded())
        guard rows > 0 else { return Data() }
        var d = Data()
        var left = rows
        while left > 0 {
            let n = min(left, 0xFFFF)
            d += rasterHeader(widthBytes: widthBytes, height: n)
            d += Data(count: widthBytes * n)
            left -= n
        }
        return d
    }

    /// `ESC d n` – feed n lines (driver sends n=1 after non-A4/Letter continuous pages).
    public static func feedLines(_ n: UInt8) -> Data { Data([0x1B, 0x64, n]) }

    // Status queries – each answered with `1A <id> <value…>`.
    public static let queryBusy = Data([0x1F, 0x11, 0x43])       // -> 1A 0F 0C when idle
    public static let queryBattery = Data([0x1F, 0x11, 0x08])    // -> 1A 04 <percent>
    public static let queryFirmware = Data([0x1F, 0x11, 0x07])   // -> 1A 07 <maj> <min> <patch>
    public static let querySerial = Data([0x1F, 0x11, 0x09])     // -> 1A 08 <ascii>
    public static let queryPaper = Data([0x1F, 0x11, 0x11])      // -> 1A 06 89 ok / 88 no paper
    public static let queryCover = Data([0x1F, 0x11, 0x12])      // -> 1A 05 98 closed / 99 open
    public static let queryTemperature = Data([0x1F, 0x11, 0x13]) // -> 1A 03 A8 ok / A9 overheated
}

public enum MediaType: UInt8, CaseIterable, Sendable {
    case gap = 0x0A
    case continuous = 0x0B
    case blackMark = 0x26
}

public enum Darkness: String, CaseIterable, Sendable {
    case printerDefault = "default", light, medium, dark
}

/// One decoded status notification from the printer.
public enum StatusMessage: Equatable, Sendable {
    case battery(Int)
    case firmware(String)
    case serial(String)
    case paper(present: Bool)
    case cover(open: Bool)
    case overheated(Bool)
    case idle
    case transferError
    case unknown([UInt8])

    /// Splits a byte stream read from the IN endpoint into messages.
    public static func parse(_ bytes: [UInt8]) -> [StatusMessage] {
        var out: [StatusMessage] = []
        var i = 0
        while i < bytes.count {
            guard bytes[i] == 0x1A, i + 2 < bytes.count else { i += 1; continue }
            let id = bytes[i + 1], v = bytes[i + 2]
            switch id {
            case 0x04: out.append(.battery(Int(v))); i += 3
            case 0x03: out.append(.overheated(v == 0xA9)); i += 3
            case 0x05: out.append(.cover(open: v == 0x99)); i += 3
            case 0x06: out.append(.paper(present: v != 0x88)); i += 3
            case 0x0F where v == 0x0C: out.append(.idle); i += 3
            case 0x70: out.append(.transferError); i += 3
            case 0x07 where i + 4 < bytes.count:
                out.append(.firmware("\(bytes[i + 2]).\(bytes[i + 3]).\(bytes[i + 4])")); i += 5
            case 0x08:
                // serial: printable ASCII until next 0x1A or end
                var j = i + 2
                while j < bytes.count, bytes[j] != 0x1A { j += 1 }
                out.append(.serial(String(decoding: bytes[(i + 2)..<j], as: UTF8.self))); i = j
            default:
                out.append(.unknown(Array(bytes[i..<min(i + 3, bytes.count)]))); i += 3
            }
        }
        return out
    }
}

/// Snapshot of the printer state.
public struct PrinterStatus: Sendable, CustomStringConvertible {
    public var battery: Int?
    public var firmware: String?
    public var serial: String?
    public var paperPresent: Bool?
    public var coverOpen: Bool?
    public var overheated: Bool?
    public var idle: Bool?

    public init() {}

    public mutating func apply(_ m: StatusMessage) {
        switch m {
        case .battery(let v): battery = v
        case .firmware(let v): firmware = v
        case .serial(let v): serial = v
        case .paper(let v): paperPresent = v
        case .cover(let v): coverOpen = v
        case .overheated(let v): overheated = v
        case .idle: idle = true
        case .transferError, .unknown: break
        }
    }

    public var description: String {
        func s<T>(_ v: T?) -> String { v.map { "\($0)" } ?? "?" }
        return """
        battery:    \(battery.map { "\($0)%" } ?? "?")
        paper:      \(paperPresent.map { $0 ? "loaded" : "OUT OF PAPER" } ?? "?")
        cover:      \(coverOpen.map { $0 ? "OPEN" : "closed" } ?? "?")
        overheated: \(s(overheated))
        firmware:   \(s(firmware))
        serial:     \(s(serial))
        """
    }
}
