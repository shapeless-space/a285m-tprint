import Foundation
import CoreGraphics

public let printerDPI: Double = 203
/// Print head width: 8.5" at 203 dpi.
public let maxPrintWidthDots = 1728

@inline(__always) public func mmToDots(_ mm: Double) -> Int { Int((mm / 25.4 * printerDPI).rounded()) }

public struct PaperSize: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var name: String
    public var widthMM: Double
    public var heightMM: Double

    public init(name: String, widthMM: Double, heightMM: Double) {
        self.name = name; self.widthMM = widthMM; self.heightMM = heightMM
    }

    /// Sizes listed in the vendor PPD for the A285M.
    public static let a4 = PaperSize(name: "A4", widthMM: 210, heightMM: 297)
    public static let letter = PaperSize(name: "Letter", widthMM: 215.9, heightMM: 279.4)
    public static let w110 = PaperSize(name: "110x146", widthMM: 110, heightMM: 146)
    public static let w80 = PaperSize(name: "80x106", widthMM: 80, heightMM: 106)
    public static let w53 = PaperSize(name: "53x70", widthMM: 53, heightMM: 70)
    public static let presets: [PaperSize] = [.a4, .letter, .w110, .w80, .w53]

    /// Accepts a preset name (case-insensitive) or `WIDTHxHEIGHT` in millimetres, e.g. `100x150`.
    public static func parse(_ s: String) -> PaperSize? {
        if let p = presets.first(where: { $0.name.lowercased() == s.lowercased() }) { return p }
        let parts = s.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return nil }
        return PaperSize(name: "\(parts[0])x\(parts[1])", widthMM: w, heightMM: h)
    }

    /// Raster width sent to the printer: page width in dots rounded up to whole bytes (as the vendor driver does).
    public var widthDots: Int { min((mmToDots(widthMM) + 7) / 8 * 8, maxPrintWidthDots) }
    public var heightDots: Int { mmToDots(heightMM) }
    public var isStandardSheet: Bool { self == .a4 || self == .letter }
    public var description: String { "\(name) (\(widthMM)x\(heightMM) mm)" }
}

public enum Orientation: String, CaseIterable, Sendable {
    /// Rotate the content when its aspect does not match the paper.
    case auto
    case portrait
    /// Content rotated 90° so its top edge runs along the left side of the paper.
    case landscape
}

public enum Scaling: Equatable, Hashable, Sendable {
    /// Whole page visible, as large as possible.
    case fit
    /// Paper area completely covered; overflow is cropped.
    case fill
    /// 100 % – 1 PDF point = 1/72".
    case actual
    case percent(Double)

    public static func parse(_ s: String) -> Scaling? {
        switch s.lowercased() {
        case "fit": return .fit
        case "fill": return .fill
        case "actual", "100", "100%": return .actual
        default:
            let v = Double(s.hasSuffix("%") ? String(s.dropLast()) : s)
            return v.flatMap { $0 > 0 ? .percent($0) : nil }
        }
    }
}

/// Where the content goes on the paper, in device dots (origin bottom-left, CoreGraphics convention).
public struct PlacedContent: Equatable {
    /// Content is rotated 90° (landscape on portrait paper).
    public var rotated: Bool
    /// Canvas size: paper size, swapped when rotated.
    public var canvas: CGSize
    /// Content rectangle in canvas coordinates.
    public var rect: CGRect
    /// Printable area in canvas coordinates (content is clipped to it).
    public var clip: CGRect
    /// Dots per PDF point.
    public var scale: CGFloat
}

public enum LayoutEngine {
    /// - Parameters:
    ///   - content: page size in PDF points, after the page's own /Rotate.
    ///   - paper: paper size in dots (width, height).
    ///   - marginDots: uniform margin.
    public static func place(content: CGSize, paper: CGSize, marginDots: CGFloat,
                             orientation: Orientation, scaling: Scaling) -> PlacedContent {
        let contentLandscape = content.width > content.height
        let paperLandscape = paper.width > paper.height
        let rotated: Bool
        switch orientation {
        case .portrait: rotated = false
        case .landscape: rotated = !paperLandscape
        case .auto: rotated = contentLandscape != paperLandscape
        }
        let canvas = rotated ? CGSize(width: paper.height, height: paper.width) : paper
        let clip = CGRect(origin: .zero, size: canvas).insetBy(dx: marginDots, dy: marginDots)
        let fitScale = min(clip.width / content.width, clip.height / content.height)
        let scale: CGFloat
        switch scaling {
        case .fit: scale = fitScale
        case .fill: scale = max(clip.width / content.width, clip.height / content.height)
        case .actual: scale = CGFloat(printerDPI / 72)
        case .percent(let p): scale = CGFloat(printerDPI / 72 * p / 100)
        }
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        // Centre horizontally; align to top vertically when the content is smaller than the area,
        // so "actual size" pages start at the top of the sheet like a normal printer.
        let x = clip.midX - size.width / 2
        let y = size.height <= clip.height && scaling != .fit && scaling != .fill
            ? clip.maxY - size.height
            : clip.midY - size.height / 2
        return PlacedContent(rotated: rotated, canvas: canvas,
                             rect: CGRect(origin: CGPoint(x: x, y: y), size: size),
                             clip: clip, scale: scale)
    }
}
