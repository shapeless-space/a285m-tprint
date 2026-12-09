import XCTest
@testable import ThermalKit

final class PrinterConnectionTests: XCTestCase {
    func testBluetoothAddressNormalization() {
        XCTAssertEqual(BluetoothPrinter.normalizedAddress("fb:b2:d8:80:16:c0"), "FB:B2:D8:80:16:C0")
        XCTAssertEqual(BluetoothPrinter.normalizedAddress("FB-B2-D8-80-16-C0"), "FB:B2:D8:80:16:C0")
        for invalid in ["", "A285M-Q672", "FB:B2:D8:80:16", "FB:B2:D8:80:16:GG",
                        "FB:B2-D8:80:16:C0", "FB:B2:D8:80:16:C0:", "F:B2:D8:80:16:C0",
                        " FB:B2:D8:80:16:C0", "ＦＢ:B2:D8:80:16:C0"] {
            XCTAssertNil(BluetoothPrinter.normalizedAddress(invalid), invalid)
        }
    }
    func testBluetoothRejectsInvalidTimeoutBeforeUsingHardware() {
        for timeout in [-1.0, 0, Double.nan, Double.infinity] {
            XCTAssertThrowsError(try BluetoothPrinter.discover(timeout: timeout))
            XCTAssertThrowsError(try BluetoothPrinter(address: "AA:BB:CC:DD:EE:FF", timeout: timeout))
        }
    }


    func testStatusUsesSharedByteStreamQueries() throws {
        let connection = RecordingConnection()
        connection.replies = [[0x1A, 0x04, 100], [0x1A, 0x06, 0x89], [0x1A, 0x05, 0x98],
                              [0x1A, 0x03, 0xA8], [0x1A, 0x07, 2, 0, 8], Array("\u{1A}\u{08}TEST123".utf8)]
        let status = try connection.status()
        XCTAssertEqual(status.battery, 100)
        XCTAssertEqual(status.paperPresent, true)
        XCTAssertEqual(status.coverOpen, false)
        XCTAssertEqual(status.overheated, false)
        XCTAssertEqual(status.firmware, "2.0.8")
        XCTAssertEqual(status.serial, "TEST123")
        XCTAssertEqual(connection.writes, [PrinterCommand.queryBattery, PrinterCommand.queryPaper,
                                          PrinterCommand.queryCover, PrinterCommand.queryTemperature,
                                          PrinterCommand.queryFirmware, PrinterCommand.querySerial])
    }

    func testIdlePollingAndTimeout() throws {
        let connection = RecordingConnection()
        connection.replies = [[0x1A, 0x0F, 0x0C]]
        XCTAssertTrue(try connection.waitUntilIdle(timeout: 1))
        XCTAssertEqual(connection.writes, [PrinterCommand.queryBusy])
        XCTAssertFalse(try connection.waitUntilIdle(timeout: 0))
        XCTAssertEqual(connection.writes.count, 1)
    }

    func testQueryPropagatesDisconnectedWrite() {
        let connection = RecordingConnection()
        connection.failWrites = true
        XCTAssertThrowsError(try connection.query(PrinterCommand.queryBattery))
    }

    func testPrintJobUsesSelectedTransportForCopiesAndFeed() throws {
        let connection = JobConnection()
        var options = PrintOptions()
        options.copies = 2
        options.feedAfterMM = 1
        let page = MonoBitmap(widthBytes: 1, height: 1, data: Data([0x80]))
        var completed = false
        var sentPages: [Int] = []
        try PrintJob.run([page], options: options, printer: connection) { event in
            switch event {
            case .sending(let page, _, let sent, let total):
                XCTAssertEqual(sent, total)
                sentPages.append(page)
            case .finished: completed = true
            default: break
            }
        }
        XCTAssertEqual(connection.writes, [PrintJob.encode(page, options: options),
                                          PrintJob.encode(page, options: options),
                                          PrinterCommand.uncompressed + PrinterCommand.blankFeed(mm: 1, widthBytes: 1)])
        XCTAssertEqual(sentPages, [1, 2])
        XCTAssertEqual(connection.idleChecks, 3)
        XCTAssertTrue(completed)
    }

    func testPrintJobRefusesOutOfPaperBeforeWriting() {
        let connection = JobConnection()
        connection.snapshot.paperPresent = false
        XCTAssertThrowsError(try PrintJob.run([page], options: PrintOptions(), printer: connection)) { error in
            guard case PrinterError.notReady("out of paper") = error else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(connection.writes.isEmpty)
    }

    func testPrintJobSurfacesBluetoothTransferErrorWithoutRetry() {
        let connection = JobConnection()
        connection.incoming = [0x1A, 0x70, 0x00]
        XCTAssertThrowsError(try PrintJob.run([page], options: PrintOptions(), printer: connection)) { error in
            guard case PrinterError.io = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(connection.writes.count, 1)
    }

    func testPrintJobDoesNotReportFinishedBeforeFinalIdle() {
        let connection = JobConnection()
        connection.idleResults = [true, false]
        var finished = false
        var options = PrintOptions()
        options.feedAfterMM = 0
        XCTAssertThrowsError(try PrintJob.run([page], options: options, printer: connection) { event in
            if case .finished = event { finished = true }
        })
        XCTAssertFalse(finished)
    }

    private var page: MonoBitmap { MonoBitmap(widthBytes: 1, height: 1, data: Data([0x80])) }
}

private final class RecordingConnection: PrinterConnection {
    var writes: [Data] = []
    var replies: [[UInt8]] = []
    var failWrites = false

    func write(_ data: Data, chunkSize: Int, progress: ((Int, Int) -> Void)?) throws {
        if failWrites { throw PrinterError.io("Bluetooth printer disconnected") }
        writes.append(data)
        progress?(data.count, data.count)
    }

    func read(timeout: TimeInterval) -> [UInt8] {
        replies.isEmpty ? [] : replies.removeFirst()
    }
}

private final class JobConnection: PrinterConnection {
    var snapshot = PrinterStatus()
    var writes: [Data] = []
    var incoming: [UInt8] = []
    var idleResults: [Bool] = []
    var idleChecks = 0

    func status() throws -> PrinterStatus { snapshot }
    func waitUntilIdle(timeout: TimeInterval) throws -> Bool {
        idleChecks += 1
        return idleResults.isEmpty ? true : idleResults.removeFirst()
    }
    func write(_ data: Data, chunkSize: Int, progress: ((Int, Int) -> Void)?) throws {
        writes.append(data)
        progress?(data.count, data.count)
    }
    func read(timeout: TimeInterval) -> [UInt8] {
        let bytes = incoming
        incoming = []
        return bytes
    }
}
