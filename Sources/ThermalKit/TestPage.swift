import Foundation
import CoreGraphics
import CoreText
import PDFKit

/// Generates a one-page calibration PDF (mm rulers, border, gray steps, orientation arrow) for a paper size.
public enum TestPage {
    /// Short strip with a scale measured upward from its last printed row. Print it with no extra feed;
    /// the number visible at the tear bar is the head-to-tear distance to use as `feedAfterMM`.
    public static func feedCalibration(paperWidthMM: Double, heightMM: Double = 60) -> PDFDocument {
        let pt = { (mm: Double) -> CGFloat in CGFloat(mm / 25.4 * 72) }
        let W = pt(paperWidthMM), H = pt(heightMM)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let attr = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }
        // y = 0 is the last row the printer prints (bottom of the strip).
        ctx.setLineWidth(0.8)
        for mm in 0...Int(heightMM - 1) {
            let y = pt(Double(mm))
            let len: Double = mm % 5 == 0 ? (mm % 10 == 0 ? 25 : 15) : 7
            for x0 in [0.0, paperWidthMM / 2 - len / 2, paperWidthMM - len] {
                ctx.move(to: CGPoint(x: pt(x0), y: y)); ctx.addLine(to: CGPoint(x: pt(x0 + len), y: y))
            }
            if mm % 5 == 0 && mm > 0 {
                text("\(mm)", pt(27), y - 4, size: 11)
                text("\(mm)", pt(paperWidthMM / 2 + 14), y - 4, size: 11)
                text("\(mm)", W - pt(36), y - 4, size: 11)
            }
        }
        ctx.strokePath()
        text("FEED CALIBRATION", pt(40), H - pt(10), size: 13)
        text("Number at the tear edge", pt(40), H - pt(16), size: 9)
        text("= feed after print (mm)", pt(40), H - pt(20), size: 9)
        ctx.endPDFPage(); ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }

    public static func make(paper: PaperSize) -> PDFDocument {
        let pt = { (mm: Double) -> CGFloat in CGFloat(mm / 25.4 * 72) }
        let W = pt(paper.widthMM), H = pt(paper.heightMM)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setFillColor(gray: 0, alpha: 1)

        func text(_ s: String, _ x: CGFloat, _ yFromTop: CGFloat, size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attr = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
            ctx.textPosition = CGPoint(x: x, y: H - yFromTop)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }

        // Outer border on the paper edge and a 5 mm inset frame.
        ctx.setLineWidth(1); ctx.stroke(box.insetBy(dx: 0.5, dy: 0.5))
        ctx.setLineWidth(1.5); ctx.stroke(box.insetBy(dx: pt(5), dy: pt(5)))
        // Rulers along the top and left edges (1 mm ticks).
        ctx.setLineWidth(0.6)
        for mm in 0...Int(paper.widthMM) {
            let len: Double = mm % 10 == 0 ? 6 : (mm % 5 == 0 ? 4 : 2)
            ctx.move(to: CGPoint(x: pt(Double(mm)), y: H)); ctx.addLine(to: CGPoint(x: pt(Double(mm)), y: H - pt(len)))
            if mm % 10 == 0 && mm > 0 && Double(mm) < paper.widthMM { text("\(mm)", pt(Double(mm)) + 1, pt(9), size: 6) }
        }
        for mm in 0...Int(paper.heightMM) {
            let len: Double = mm % 10 == 0 ? 6 : (mm % 5 == 0 ? 4 : 2)
            ctx.move(to: CGPoint(x: 0, y: H - pt(Double(mm)))); ctx.addLine(to: CGPoint(x: pt(len), y: H - pt(Double(mm))))
            if mm % 10 == 0 && mm > 0 && Double(mm) < paper.heightMM { text("\(mm)", pt(7), pt(Double(mm)) + 2, size: 6) }
        }
        ctx.strokePath()

        let s = min(paper.widthMM / 210, 1) // scale content down on narrow paper
        let left = pt(15 * s + 7)
        let top0 = 12.0 // mm kept clear for the ruler labels
        text("Thermal printer test page", left, pt(top0 + 10 * s), size: 18 * s)
        text("\(paper.name)  \(paper.widthDots)x\(paper.heightDots) dots @ 203 dpi", left, pt(top0 + 18 * s), size: 10 * s)
        // Gray steps: shows dithering.
        let steps = 10, stepW = (W - left * 2) / CGFloat(steps)
        for i in 0..<steps {
            ctx.setFillColor(gray: CGFloat(i) / CGFloat(steps - 1), alpha: 1)
            ctx.fill(CGRect(x: left + CGFloat(i) * stepW, y: H - pt(top0 + 36 * s), width: stepW, height: pt(12 * s)))
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setLineWidth(0.5); ctx.stroke(CGRect(x: left, y: H - pt(top0 + 36 * s), width: stepW * CGFloat(steps), height: pt(12 * s)))
        // "UP" arrow so orientation is obvious.
        let cx = W / 2, top = H - pt(top0 + 48 * s), arrowH = min(pt(60 * s), H * 0.3)
        ctx.setLineWidth(3 * s)
        ctx.move(to: CGPoint(x: cx, y: top - arrowH)); ctx.addLine(to: CGPoint(x: cx, y: top))
        ctx.move(to: CGPoint(x: cx - pt(10 * s), y: top - pt(10 * s))); ctx.addLine(to: CGPoint(x: cx, y: top))
        ctx.addLine(to: CGPoint(x: cx + pt(10 * s), y: top - pt(10 * s)))
        ctx.strokePath()
        text("TOP", cx - pt(6 * s), H - top + arrowH + pt(8 * s), size: 12 * s)
        // Fine lines: 1, 2, 3 dot widths.
        for (i, wDots) in [1.0, 2.0, 3.0].enumerated() {
            ctx.setLineWidth(CGFloat(wDots / 203 * 72))
            let y = pt(20 + Double(i) * 4)
            ctx.move(to: CGPoint(x: left, y: y)); ctx.addLine(to: CGPoint(x: W - left, y: y)); ctx.strokePath()
        }
        text("bottom", left, H - pt(30), size: 10 * s)

        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }
}
