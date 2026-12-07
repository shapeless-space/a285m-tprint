import Foundation
import CoreGraphics
import PDFKit

public struct PrintOptions: Equatable, Sendable {
    public var paper: PaperSize = .a4
    public var orientation: Orientation = .auto
    public var scaling: Scaling = .fit
    public var marginMM: Double = 0
    public var dither: DitherMode = .atkinson
    /// Gray level (0–255) at or below which a dot prints black.
    public var threshold: UInt8 = 128
    public var darkness: Darkness = .printerDefault
    public var media: MediaType = .continuous
    /// `nil` = all pages.
    public var pages: PageSelection? = nil
    public var copies: Int = 1
    /// Blank paper fed after the last page so its bottom edge clears the tear bar (continuous media only).
    public var feedAfterMM: Double = PrintOptions.defaultFeedAfterMM
    /// Head-to-tear-bar distance measured on the A285M (~5 mm) plus 1 mm; see `tprint calibrate-feed`.
    public static let defaultFeedAfterMM: Double = 6

    public init() {}
}

/// Page selection such as `1-3,5,8-` (1-based, `8-` = 8 to the end).
public struct PageSelection: Equatable, Sendable, CustomStringConvertible {
    public struct Range: Equatable, Sendable { public var from: Int; public var to: Int? }
    public var ranges: [Range]
    public let description: String

    public init?(_ s: String) {
        var ranges: [Range] = []
        for part in s.split(separator: ",") {
            let r = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if r.count == 1, let v = Int(r[0]), v > 0 { ranges.append(Range(from: v, to: v)) }
            else if r.count == 2, let a = Int(r[0]), a > 0 {
                if r[1].isEmpty { ranges.append(Range(from: a, to: nil)) }
                else if let b = Int(r[1]), b >= a { ranges.append(Range(from: a, to: b)) }
                else { return nil }
            } else { return nil }
        }
        guard !ranges.isEmpty else { return nil }
        self.ranges = ranges
        self.description = s
    }

    public func resolve(pageCount: Int) throws -> [Int] {
        var out: [Int] = []
        for r in ranges {
            let to = r.to ?? pageCount
            if r.from > pageCount || to > pageCount { throw RenderError.pageOutOfRange(max(r.from, to), pageCount) }
            out.append(contentsOf: r.from...to)
        }
        return out
    }
}

public enum RenderError: LocalizedError {
    case cannotOpen(URL)
    case locked(URL)
    case noPages
    case pageOutOfRange(Int, Int)

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let u): return "Cannot open PDF: \(u.path)"
        case .locked(let u): return "PDF is password protected: \(u.path)"
        case .noPages: return "No pages selected"
        case .pageOutOfRange(let p, let n): return "Page \(p) out of range (document has \(n) pages)"
        }
    }
}

public enum PDFRenderer {
    public static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw RenderError.cannotOpen(url) }
        if doc.isLocked { throw RenderError.locked(url) }
        return doc
    }

    /// 1-based page numbers to print, validated against the document.
    public static func selectedPages(_ options: PrintOptions, pageCount: Int) throws -> [Int] {
        guard pageCount > 0 else { throw RenderError.noPages }
        guard let sel = options.pages else { return Array(1...pageCount) }
        return try sel.resolve(pageCount: pageCount)
    }

    /// Page size in points as displayed (crop box with the page's /Rotate applied).
    public static func displaySize(of page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox).size
        return (page.rotation % 180 == 0) ? b : CGSize(width: b.height, height: b.width)
    }

    /// Renders one PDF page onto a paper-sized grayscale canvas.
    public static func render(_ page: PDFPage, options: PrintOptions) -> GrayBitmap {
        let w = options.paper.widthDots, h = options.paper.heightDots
        let placed = LayoutEngine.place(content: displaySize(of: page),
                                        paper: CGSize(width: w, height: h),
                                        marginDots: CGFloat(mmToDots(options.marginMM)),
                                        orientation: options.orientation, scaling: options.scaling)
        var pixels = [UInt8](repeating: 255, count: w * h)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .high
            ctx.setShouldAntialias(true)
            if placed.rotated {
                // Canvas (x, y) -> device (W - y, x): content top ends up on the paper's left edge.
                ctx.translateBy(x: CGFloat(w), y: 0)
                ctx.rotate(by: .pi / 2)
            }
            ctx.clip(to: placed.clip)
            ctx.translateBy(x: placed.rect.minX, y: placed.rect.minY)
            ctx.scaleBy(x: placed.scale, y: placed.scale)
            // PDFKit applies the page's /Rotate and crop-box origin itself.
            page.draw(with: .cropBox, to: ctx)
        }
        return GrayBitmap(width: w, height: h, pixels: pixels)
    }

    /// Renders and converts the selected pages to printer bitmaps.
    public static func prepare(_ doc: PDFDocument, options: PrintOptions) throws -> [MonoBitmap] {
        try selectedPages(options, pageCount: doc.pageCount).map { n in
            guard let page = doc.page(at: n - 1) else { throw RenderError.pageOutOfRange(n, doc.pageCount) }
            return autoreleasepool {
                Dither.monochrome(render(page, options: options), mode: options.dither, threshold: options.threshold)
            }
        }
    }
}
