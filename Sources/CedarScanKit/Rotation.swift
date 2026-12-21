import CoreGraphics
import Foundation
import ImageIO

/// How to turn each scanned file, as Epson Scan's rotate buttons do. Film in the V100 holder lies along the strip, so a
/// landscape frame comes out standing up.
public enum Rotation: String, CaseIterable, Codable, Sendable {
    case none, left, right, upsideDown

    /// The EXIF/TIFF orientation tag that asks a viewer to show the stored pixels turned this way.
    public var exifOrientation: Int { [1, 6, 3, 8][quarterTurns] }

    /// Quarter turns clockwise.
    public var quarterTurns: Int {
        switch self {
        case .none: return 0
        case .right: return 1
        case .upsideDown: return 2
        case .left: return 3
        }
    }
}

/// Packed pixels, row 0 at the top, any whole number of bytes per pixel (8-bit grey, 16-bit RGB…).
public struct PixelBuffer: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var bytesPerPixel: Int
    public var bytes: [UInt8]

    public init(width: Int, height: Int, bytesPerPixel: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * bytesPerPixel)
        self.width = width
        self.height = height
        self.bytesPerPixel = bytesPerPixel
        self.bytes = bytes
    }

    /// Turned clockwise by quarter turns, exactly (no resampling).
    public func rotated(quarterTurns q: Int) -> PixelBuffer {
        let turns = ((q % 4) + 4) % 4
        if turns == 0 { return self }
        let bpp = bytesPerPixel
        let (W, H) = turns == 2 ? (width, height) : (height, width)
        var out = [UInt8](repeating: 0, count: bytes.count)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    for x in 0..<width {
                        let (x2, y2): (Int, Int)
                        switch turns {
                        case 1: (x2, y2) = (height - 1 - y, x)  // clockwise
                        case 2: (x2, y2) = (width - 1 - x, height - 1 - y)
                        default: (x2, y2) = (y, width - 1 - x)  // counter-clockwise
                        }
                        let s = (y * width + x) * bpp, d = (y2 * W + x2) * bpp
                        for k in 0..<bpp { dst[d + k] = src[s + k] }
                    }
                }
            }
        }
        return PixelBuffer(width: W, height: H, bytesPerPixel: bpp, bytes: out)
    }
}

public enum FileRotation {
    /// Turns the image file in place, keeping its format, bit depth, colour profile and resolution. A no-op for
    /// `.none`. Images whose pixels are not whole bytes (1-bit black & white) get the orientation tag instead.
    public static func rotate(_ url: URL, _ r: Rotation) throws {
        guard r != .none else { return }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw ScanError.invalid("cannot read \(url.lastPathComponent) to rotate it")
        }
        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        let out: CGImage
        if img.bitsPerPixel % 8 == 0, let turned = rotatedImage(img, quarterTurns: r.quarterTurns) {
            out = turned
            props[kCGImagePropertyOrientation] = 1
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
            if r.quarterTurns % 2 == 1 {
                let (dw, dh) = (props[kCGImagePropertyDPIWidth], props[kCGImagePropertyDPIHeight])
                props[kCGImagePropertyDPIWidth] = dh
                props[kCGImagePropertyDPIHeight] = dw
            }
            props[kCGImagePropertyPixelWidth] = nil
            props[kCGImagePropertyPixelHeight] = nil
        } else {
            out = img
            props[kCGImagePropertyOrientation] = r.exifOrientation
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).turning")
        guard let dst = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil) else {
            throw ScanError.invalid("cannot write \(tmp.lastPathComponent)")
        }
        CGImageDestinationAddImage(dst, out, props as CFDictionary)
        guard CGImageDestinationFinalize(dst) else {
            try? FileManager.default.removeItem(at: tmp)
            throw ScanError.invalid("cannot write the rotated \(url.lastPathComponent)")
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// The same image turned, in the same pixel format and colour space.
    public static func rotatedImage(_ img: CGImage, quarterTurns q: Int) -> CGImage? {
        guard img.bitsPerPixel % 8 == 0, let data = img.dataProvider?.data as Data? else { return nil }
        let bpp = img.bitsPerPixel / 8, w = img.width, h = img.height, row = img.bytesPerRow
        var packed = [UInt8](repeating: 0, count: w * h * bpp)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for y in 0..<h {
                let s = y * row
                packed.withUnsafeMutableBytes { dst in
                    dst.baseAddress!.advanced(by: y * w * bpp).copyMemory(from: raw.baseAddress!.advanced(by: s), byteCount: w * bpp)
                }
            }
        }
        let t = PixelBuffer(width: w, height: h, bytesPerPixel: bpp, bytes: packed).rotated(quarterTurns: q)
        guard let provider = CGDataProvider(data: Data(t.bytes) as CFData), let space = img.colorSpace else { return nil }
        return CGImage(
            width: t.width, height: t.height, bitsPerComponent: img.bitsPerComponent, bitsPerPixel: img.bitsPerPixel,
            bytesPerRow: t.width * bpp, space: space, bitmapInfo: img.bitmapInfo, provider: provider, decode: nil,
            shouldInterpolate: false, intent: img.renderingIntent)
    }
}
