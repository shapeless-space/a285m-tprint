import Foundation
import IOBluetooth

public struct BluetoothPrinterDevice: Equatable, Sendable {
    public let name: String
    public let address: String
}

/// Bluetooth Classic Serial Port Profile (SPP), not Bluetooth Low Energy.
/// Use from the main thread so IOBluetooth can deliver delegate callbacks.
public final class BluetoothPrinter: NSObject, PrinterConnection, IOBluetoothRFCOMMChannelDelegate {
    private var channel: IOBluetoothRFCOMMChannel?
    private var received: [UInt8] = []
    private var openStatus: IOReturn?
    private var disconnected = false

    /// Accepts colon- or hyphen-separated Bluetooth MAC addresses, never device names.
    public static func normalizedAddress(_ value: String) -> String? {
        let separator: Character = value.contains(":") ? ":" : "-"
        let parts = value.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({
            $0.utf8.count == 2 && $0.utf8.allSatisfy {
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }
        }) else { return nil }
        return parts.joined(separator: ":").uppercased()
    }

    /// Discovers nearby A285M printers without pairing, connecting, or printing.
    public static func discover(timeout: TimeInterval = 10) throws -> [BluetoothPrinterDevice] {
        guard timeout.isFinite, timeout > 0 else { throw PrinterError.openFailed("Bluetooth timeout must be positive and finite") }
        try checkBluetooth()
        let scan = PrinterInquiry()
        guard let inquiry = IOBluetoothDeviceInquiry(delegate: scan) else {
            throw PrinterError.openFailed("cannot create Bluetooth inquiry")
        }
        inquiry.inquiryLength = UInt8(max(1, min(48, timeout)))
        inquiry.updateNewDeviceNames = true
        let result = inquiry.start()
        guard result == kIOReturnSuccess else { throw failure("start discovery", result) }
        defer { _ = inquiry.stop() }
        let deadline = Date().addingTimeInterval(Double(inquiry.inquiryLength) + 2)
        withExtendedLifetime(scan) {
            while !scan.complete && Date() < deadline {
                RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.05)))
            }
        }
        if let error = scan.error { throw failure("discover printers", error) }
        return (inquiry.foundDevices() as? [IOBluetoothDevice] ?? []).compactMap { device in
            guard let name = device.name, name.uppercased().contains("A285M"),
                  let address = device.addressString.flatMap(normalizedAddress) else { return nil }
            return BluetoothPrinterDevice(name: name, address: address)
        }.sorted { $0.address < $1.address }
    }

    public init(address: String, timeout: TimeInterval = 20) throws {
        super.init()
        guard let address = Self.normalizedAddress(address) else {
            throw PrinterError.openFailed("invalid Bluetooth address; use XX:XX:XX:XX:XX:XX from tprint discover")
        }
        guard timeout.isFinite, timeout > 0 else { throw PrinterError.openFailed("Bluetooth timeout must be positive and finite") }
        try Self.checkBluetooth()
        guard let device = IOBluetoothDevice(addressString: address) else {
            throw PrinterError.openFailed("invalid Bluetooth device address")
        }
        let previousUpdate = device.getLastServicesUpdate()
        let result = device.performSDPQuery(nil)
        guard result == kIOReturnSuccess else { throw Self.failure("discover serial service", result) }
        let deadline = Date().addingTimeInterval(timeout)
        // Poll the documented cache timestamp: newer macOS may omit the legacy SDP callback.
        while device.getLastServicesUpdate() == previousUpdate && Date() < deadline {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.05)))
        }
        guard device.getLastServicesUpdate() != previousUpdate else {
            throw PrinterError.openFailed("Bluetooth service discovery timed out; keep the printer on and disconnect other apps")
        }
        let serialUUID = IOBluetoothSDPUUID(uuid16: 0x1101)!
        guard let service = device.getServiceRecord(for: serialUUID) else {
            throw PrinterError.openFailed("Bluetooth printer has no Serial Port Profile (SPP) service")
        }
        var channelID: BluetoothRFCOMMChannelID = 0
        let serviceResult = service.getRFCOMMChannelID(&channelID)
        guard serviceResult == kIOReturnSuccess else { throw Self.failure("resolve RFCOMM channel", serviceResult) }
        let openResult = device.openRFCOMMChannelAsync(&channel, withChannelID: channelID, delegate: self)
        guard openResult == kIOReturnSuccess else { throw Self.failure("open RFCOMM channel", openResult) }
        let openDeadline = Date().addingTimeInterval(timeout)
        while openStatus == nil && Date() < openDeadline {
            RunLoop.current.run(until: min(openDeadline, Date().addingTimeInterval(0.05)))
        }
        guard let openStatus, openStatus == kIOReturnSuccess, channel?.isOpen() == true else {
            channel?.setDelegate(nil)
            _ = channel?.close()
            throw PrinterError.openFailed("Bluetooth connection failed or timed out; disconnect other apps and retry")
        }
    }

    deinit {
        channel?.setDelegate(nil)
        _ = channel?.close()
    }

    public func write(_ data: Data, chunkSize: Int = 8192, progress: ((Int, Int) -> Void)? = nil) throws {
        guard let channel, channel.isOpen(), !disconnected else {
            throw PrinterError.io("Bluetooth printer disconnected")
        }
        let size = min(chunkSize, Int(channel.getMTU()), Int(UInt16.max))
        guard size > 0 else { throw PrinterError.io("invalid Bluetooth write size") }
        var offset = 0
        while offset < data.count {
            guard !disconnected, channel.isOpen() else { throw PrinterError.io("Bluetooth printer disconnected") }
            let end = min(offset + size, data.count)
            var chunk = [UInt8](data[offset..<end])
            let result = channel.writeSync(&chunk, length: UInt16(chunk.count))
            guard result == kIOReturnSuccess else {
                throw PrinterError.io("Bluetooth write failed (\(result)); output may be partial")
            }
            offset = end
            progress?(offset, data.count)
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
        }
    }

    public func read(timeout: TimeInterval = 0.5) -> [UInt8] {
        let deadline = Date().addingTimeInterval(max(0, timeout))
        // Collect through the response window so fragmented RFCOMM notifications stay together.
        while !disconnected && Date() < deadline {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.01)))
        }
        let bytes = received
        received.removeAll(keepingCapacity: true)
        return bytes
    }

    public func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        openStatus = error
    }

    public func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data: UnsafeMutableRawPointer!, length: Int) {
        guard let data, length > 0 else { return }
        received.append(contentsOf: UnsafeRawBufferPointer(start: data, count: length))
    }

    public func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        disconnected = true
    }

    private static func checkBluetooth() throws {
        guard IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON else {
            throw PrinterError.openFailed("Bluetooth is off or unavailable; enable Bluetooth and allow your terminal in System Settings > Privacy & Security > Bluetooth")
        }
    }

    private static func failure(_ operation: String, _ status: IOReturn) -> PrinterError {
        .openFailed("Bluetooth: cannot \(operation) (\(status)); check power, permissions, and other connected apps")
    }
}

private final class PrinterInquiry: NSObject, IOBluetoothDeviceInquiryDelegate {
    var complete = false
    var error: IOReturn?

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        if error != kIOReturnSuccess { self.error = error }
        complete = true
    }
}