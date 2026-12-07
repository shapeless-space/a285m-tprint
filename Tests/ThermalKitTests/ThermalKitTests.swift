import XCTest
import CoreGraphics
import PDFKit
@testable import ThermalKit

final class ProtocolTests: XCTestCase {
    func testRasterHeaderMatchesVendorDriver() {
        // A4: 210 bytes wide, 2375 rows -> 1D 76 30 00 D2 00 47 09
        XCTAssertEqual([UInt8](PrinterCommand.rasterHeader(widthBytes: 210, height: 2375)),
                       [0x1D, 0x76, 0x30, 0x00, 0xD2, 0x00, 0x47, 0x09])
    }

    func testEncodeSequence() {
        var o = PrintOptions()
        o.darkness = .dark
        let page = MonoBitmap(widthBytes: 2, height: 1, data: Data([0xFF, 0x00]))
        let bytes = [UInt8](PrintJob.encode(page, options: o))
        XCTAssertEqual(bytes, [0x1F, 0x11, 0x0B,            // continuous
                               0x1F, 0x11, 0x02, 0x04,      // density dark
                               0x1F, 0x11, 0x35, 0x00,      // uncompressed
                               0x1D, 0x76, 0x30, 0x00, 0x02, 0x00, 0x01, 0x00,
                               0xFF, 0x00])
    }

    func testDefaultDarknessSendsNothingAndSmallPaperFeeds() {
        var o = PrintOptions()
        o.paper = .w80
        let page = MonoBitmap(widthBytes: 1, height: 1, data: Data([0]))
        let bytes = [UInt8](PrintJob.encode(page, options: o))
        XCTAssertFalse(bytes.starts(with: [0x1F, 0x11, 0x0B, 0x1F, 0x11, 0x02]))
        XCTAssertEqual(Array(bytes.suffix(3)), [0x1B, 0x64, 0x01])
    }

    func testBlankFeedIsWhiteRaster() {
        let d = [UInt8](PrinterCommand.blankFeed(mm: 10, widthBytes: 210))   // 10 mm = 80 rows
        XCTAssertEqual(Array(d.prefix(8)), [0x1D, 0x76, 0x30, 0x00, 0xD2, 0x00, 80, 0x00])
        XCTAssertEqual(d.count, 8 + 210 * 80)
        XCTAssertTrue(d.dropFirst(8).allSatisfy { $0 == 0 })
        XCTAssertTrue(PrinterCommand.blankFeed(mm: 0, widthBytes: 210).isEmpty)
    }

    func testStatusParsingOfRealReplies() {
        // Bytes captured from the device.
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x04, 0x58]), [.battery(88)])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x06, 0x89]), [.paper(present: true)])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x06, 0x88]), [.paper(present: false)])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x05, 0x98]), [.cover(open: false)])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x03, 0xA8]), [.overheated(false)])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x07, 0x02, 0x00, 0x08]), [.firmware("2.0.8")])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x0F, 0x0C]), [.idle])
        XCTAssertEqual(StatusMessage.parse(Array("\u{1A}\u{08}TEST1234567890".utf8)), [.serial("TEST1234567890")])
        XCTAssertEqual(StatusMessage.parse([0x1A, 0x04, 0x64, 0x1A, 0x0F, 0x0C]), [.battery(100), .idle])
    }
}

final class LayoutTests: XCTestCase {
    func testPaperDots() {
        XCTAssertEqual(PaperSize.a4.widthDots, 1680)
        XCTAssertEqual(PaperSize.a4.heightDots, 2374)
        XCTAssertEqual(PaperSize.letter.widthDots, 1728)
        XCTAssertEqual(PaperSize.parse("100x150"), PaperSize(name: "100x150", widthMM: 100, heightMM: 150))
        XCTAssertEqual(PaperSize.parse("A4"), .a4)
        XCTAssertNil(PaperSize.parse("huge"))
    }

    func testScalingParse() {
        XCTAssertEqual(Scaling.parse("fit"), .fit)
        XCTAssertEqual(Scaling.parse("80"), .percent(80))
        XCTAssertEqual(Scaling.parse("80%"), .percent(80))
        XCTAssertEqual(Scaling.parse("actual"), .actual)
        XCTAssertNil(Scaling.parse("-5"))
    }

    let a4 = CGSize(width: 1680, height: 2374)

    func testAutoRotatesLandscapeContent() {
        let p = LayoutEngine.place(content: CGSize(width: 842, height: 595), paper: a4, marginDots: 0,
                                   orientation: .auto, scaling: .fit)
        XCTAssertTrue(p.rotated)
        XCTAssertEqual(p.canvas, CGSize(width: 2374, height: 1680))
        XCTAssertEqual(p.rect.width, 2374, accuracy: 1)   // fills the long side
        let q = LayoutEngine.place(content: CGSize(width: 595, height: 842), paper: a4, marginDots: 0,
                                   orientation: .auto, scaling: .fit)
        XCTAssertFalse(q.rotated)
    }

    func testForcedOrientation() {
        let portraitContent = CGSize(width: 595, height: 842)
        XCTAssertTrue(LayoutEngine.place(content: portraitContent, paper: a4, marginDots: 0,
                                         orientation: .landscape, scaling: .fit).rotated)
        XCTAssertFalse(LayoutEngine.place(content: CGSize(width: 842, height: 595), paper: a4, marginDots: 0,
                                          orientation: .portrait, scaling: .fit).rotated)
    }

    func testFitKeepsAspectAndMargins() {
        let p = LayoutEngine.place(content: CGSize(width: 595, height: 842), paper: a4, marginDots: 40,
                                   orientation: .portrait, scaling: .fit)
        XCTAssertGreaterThanOrEqual(p.rect.minX, 39.9)
        XCTAssertLessThanOrEqual(p.rect.maxX, 1640.1)
        XCTAssertGreaterThanOrEqual(p.rect.minY, 39.9)
        XCTAssertEqual(p.rect.width / p.rect.height, 595.0 / 842.0, accuracy: 0.001)
    }

    func testActualSizeIsTopAligned() {
        let p = LayoutEngine.place(content: CGSize(width: 288, height: 144), paper: a4, marginDots: 0,
                                   orientation: .portrait, scaling: .actual)
        XCTAssertEqual(p.rect.width, 288 * 203 / 72, accuracy: 0.5)   // 4 inch -> 812 dots
        XCTAssertEqual(p.rect.maxY, 2374, accuracy: 0.5)
    }

    func testPageSelection() throws {
        XCTAssertEqual(try PageSelection("1-3,5")!.resolve(pageCount: 6), [1, 2, 3, 5])
        XCTAssertEqual(try PageSelection("4-")!.resolve(pageCount: 6), [4, 5, 6])
        XCTAssertThrowsError(try PageSelection("7")!.resolve(pageCount: 6))
        XCTAssertNil(PageSelection("3-1"))
        XCTAssertNil(PageSelection("abc"))
    }
}

final class RasterTests: XCTestCase {
    func testThresholdPacksMSBFirst() {
        // 10 px wide: black at x=0 and x=9.
        var px = [UInt8](repeating: 255, count: 10)
        px[0] = 0; px[9] = 100
        let m = Dither.monochrome(GrayBitmap(width: 10, height: 1, pixels: px), mode: .threshold)
        XCTAssertEqual(m.widthBytes, 2)
        XCTAssertEqual([UInt8](m.data), [0x80, 0x40])
    }

    func testDitherPreservesMeanGray() {
        let gray = GrayBitmap(width: 64, height: 64, pixels: [UInt8](repeating: 128, count: 64 * 64))
        for mode in [DitherMode.floyd, .atkinson] {
            let m = Dither.monochrome(gray, mode: mode)
            let ratio = Double(m.blackDotCount) / Double(64 * 64)
            XCTAssertEqual(ratio, 0.5, accuracy: 0.1, "\(mode)")
        }
        XCTAssertEqual(Dither.monochrome(GrayBitmap(width: 8, height: 1, pixels: [UInt8](repeating: 255, count: 8)),
                                         mode: .atkinson).blackDotCount, 0)
    }

    /// PDF page with a black square in its top-left corner.
    private func withCornerPDF(width: CGFloat, height: CGFloat, rotation: Int = 0, _ test: (PDFPage) -> Void) {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height - 100, width: 100, height: 100))
        ctx.endPDFPage(); ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        page.rotation = rotation
        withExtendedLifetime(doc) { test(page) }
    }

    private func black(_ m: MonoBitmap, _ fx: Double, _ fy: Double) -> Bool {
        m.isBlack(x: Int(Double(m.widthDots - 1) * fx), y: Int(Double(m.height - 1) * fy))
    }

    func testPortraitTopLeftStaysTopLeft() {
        withCornerPDF(width: 595, height: 842) { page in
            let m = Dither.monochrome(PDFRenderer.render(page, options: PrintOptions()), mode: .threshold)
            XCTAssertEqual(m.height, PaperSize.a4.heightDots)
            XCTAssertTrue(black(m, 0.02, 0.02))
            XCTAssertFalse(black(m, 0.98, 0.98))
            XCTAssertFalse(black(m, 0.98, 0.02))
        }
    }

    func testLandscapePageTopGoesToLeftEdge() {
        // Landscape page: its top-left corner should land at the paper's bottom-left (top runs along left edge).
        withCornerPDF(width: 842, height: 595) { page in
            let m = Dither.monochrome(PDFRenderer.render(page, options: PrintOptions()), mode: .threshold)
            XCTAssertTrue(black(m, 0.02, 0.98))
            XCTAssertFalse(black(m, 0.02, 0.02))
            XCTAssertFalse(black(m, 0.98, 0.98))
        }
    }

    func testPageRotateAttributeIsHonoured() {
        var o = PrintOptions(); o.orientation = .portrait
        // Portrait media box displayed with /Rotate 90 -> visually landscape. Forced portrait -> scaled to width.
        withCornerPDF(width: 595, height: 842, rotation: 90) { page in
            XCTAssertEqual(PDFRenderer.displaySize(of: page), CGSize(width: 842, height: 595))
            let m = Dither.monochrome(PDFRenderer.render(page, options: o), mode: .threshold)
            // Square was top-left in the unrotated page; after a 90° clockwise display rotation it is top-right.
            let content = Double(595) / 842 * Double(m.widthDots) / Double(m.height) // fraction of height used
            let top = 0.5 - content / 2
            XCTAssertTrue(black(m, 0.98, top + 0.01))
            XCTAssertFalse(black(m, 0.02, top + 0.01))
        }
    }
}
