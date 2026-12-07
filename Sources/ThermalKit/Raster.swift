import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 8-bit grayscale image, row-major, top row first. 0 = black, 255 = white.
public struct GrayBitmap {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height)
        self.width = width; self.height = height; self.pixels = pixels
    }
}

/// 1-bit image in printer format: rows of `widthBytes`, MSB = leftmost dot, 1 = black.
public struct MonoBitmap: Equatable {
    public let widthBytes: Int
    public let height: Int
    public let data: Data
    public var widthDots: Int { widthBytes * 8 }

    public init(widthBytes: Int, height: Int, data: Data) {
        precondition(data.count == widthBytes * height)
        self.widthBytes = widthBytes; self.height = height; self.data = data
    }

    public func isBlack(x: Int, y: Int) -> Bool {
        data[y * widthBytes + x / 8] & (0x80 >> UInt8(x % 8)) != 0
    }

    public var blackDotCount: Int { data.reduce(0) { $0 + $1.nonzeroBitCount } }

    /// Grayscale CGImage for previews.
    public func cgImage() -> CGImage? {
        let w = widthDots
        var px = [UInt8](repeating: 255, count: w * height)
        data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            for y in 0..<height {
                for xb in 0..<widthBytes {
                    let b = src[y * widthBytes + xb]
                    if b == 0 { continue }
                    for bit in 0..<8 where b & (0x80 >> UInt8(bit)) != 0 { px[y * w + xb * 8 + bit] = 0 }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public func writePNG(to url: URL) throws {
        guard let img = cgImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}

public enum DitherMode: String, CaseIterable, Sendable {
    /// Hard black/white cut – crispest text, grays disappear.
    case threshold
    /// Floyd–Steinberg error diffusion – smooth photos.
    case floyd
    /// Atkinson error diffusion – keeps text sharp and still shows grays (default).
    case atkinson
}

public enum Dither {
    /// Converts grayscale to printer 1-bit. `threshold` is the gray level at/below which a dot is black.
    public static func monochrome(_ img: GrayBitmap, mode: DitherMode, threshold: UInt8 = 128) -> MonoBitmap {
        let w = img.width, h = img.height
        let widthBytes = (w + 7) / 8
        var out = [UInt8](repeating: 0, count: widthBytes * h)
        let t = Int(threshold)

        func set(_ x: Int, _ y: Int) { out[y * widthBytes + x / 8] |= 0x80 >> UInt8(x % 8) }

        switch mode {
        case .threshold:
            for y in 0..<h { for x in 0..<w where Int(img.pixels[y * w + x]) <= t { set(x, y) } }
        case .floyd, .atkinson:
            // Error buffer in 1/16 (FS) or 1/8 (Atkinson) units, using Int for speed.
            var buf = img.pixels.map { Int($0) }
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let old = buf[i]
                    let black = old <= t
                    if black { set(x, y) }
                    let err = old - (black ? 0 : 255)
                    if err == 0 { continue }
                    if mode == .floyd {
                        if x + 1 < w { buf[i + 1] += err * 7 / 16 }
                        if y + 1 < h {
                            if x > 0 { buf[i + w - 1] += err * 3 / 16 }
                            buf[i + w] += err * 5 / 16
                            if x + 1 < w { buf[i + w + 1] += err / 16 }
                        }
                    } else {
                        let e = err / 8
                        if e == 0 { continue }
                        if x + 1 < w { buf[i + 1] += e }
                        if x + 2 < w { buf[i + 2] += e }
                        if y + 1 < h {
                            if x > 0 { buf[i + w - 1] += e }
                            buf[i + w] += e
                            if x + 1 < w { buf[i + w + 1] += e }
                        }
                        if y + 2 < h { buf[i + 2 * w] += e }
                    }
                }
            }
        }
        return MonoBitmap(widthBytes: widthBytes, height: h, data: Data(out))
    }
}
