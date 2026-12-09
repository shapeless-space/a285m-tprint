import Foundation

/// Synchronous byte-stream connection used by both USB and Bluetooth print jobs.
public protocol PrinterConnection: AnyObject {
    func write(_ data: Data, chunkSize: Int, progress: ((Int, Int) -> Void)?) throws
    func read(timeout: TimeInterval) -> [UInt8]
    func status() throws -> PrinterStatus
    func waitUntilIdle(timeout: TimeInterval) throws -> Bool
}

public extension PrinterConnection {
    func write(_ data: Data, progress: ((Int, Int) -> Void)? = nil) throws {
        try write(data, chunkSize: 8192, progress: progress)
    }

    func query(_ cmd: Data, timeout: TimeInterval = 0.5) throws -> [StatusMessage] {
        try write(cmd)
        return StatusMessage.parse(read(timeout: timeout))
    }

    func status() throws -> PrinterStatus {
        var status = PrinterStatus()
        for command in [PrinterCommand.queryBattery, PrinterCommand.queryPaper, PrinterCommand.queryCover,
                        PrinterCommand.queryTemperature, PrinterCommand.queryFirmware, PrinterCommand.querySerial] {
            for message in try query(command) { status.apply(message) }
        }
        return status
    }

    @discardableResult
    func waitUntilIdle() throws -> Bool {
        try waitUntilIdle(timeout: 180)
    }

    @discardableResult
    func waitUntilIdle(timeout: TimeInterval) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try query(PrinterCommand.queryBusy, timeout: min(1, deadline.timeIntervalSinceNow)).contains(.idle) {
                return true
            }
            // Bluetooth delegates are delivered on the calling thread's run loop.
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.5)))
        }
        return false
    }
}
