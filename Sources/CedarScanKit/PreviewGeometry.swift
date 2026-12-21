import CoreGraphics
import Foundation

/// Where the preview sits in the window. A film strip comes from the V100 standing up (33 × 244 mm); it is shown lying
/// down, frame 1 on the left, as Epson Scan shows thumbnails. All rectangles the app keeps are in preview pixels
/// (origin top-left of the preview as the scanner gives it); this converts to and from the view.
public struct PreviewGeometry: Equatable, Sendable {
    public var imageSize: CGSize
    public var viewSize: CGSize
    public var rotated: Bool

    public init(imageSize: CGSize, viewSize: CGSize, rotated: Bool) {
        self.imageSize = imageSize
        self.viewSize = viewSize
        self.rotated = rotated
    }

    /// Shown lying down when the preview is a strip (much taller than wide).
    public static func shouldRotate(_ s: CGSize) -> Bool { s.height > 2 * s.width }

    public var displaySize: CGSize { rotated ? CGSize(width: imageSize.height, height: imageSize.width) : imageSize }
    public var scale: CGFloat {
        guard displaySize.width > 0, displaySize.height > 0 else { return 1 }
        return min(viewSize.width / displaySize.width, viewSize.height / displaySize.height)
    }
    public var origin: CGPoint {
        CGPoint(x: (viewSize.width - displaySize.width * scale) / 2, y: (viewSize.height - displaySize.height * scale) / 2)
    }
    /// The preview's place in the view.
    public var imageFrame: CGRect { CGRect(origin: origin, size: CGSize(width: displaySize.width * scale, height: displaySize.height * scale)) }

    public func toView(_ p: CGPoint) -> CGPoint {
        let d = rotated ? CGPoint(x: p.y, y: imageSize.width - p.x) : p
        return CGPoint(x: origin.x + d.x * scale, y: origin.y + d.y * scale)
    }

    public func toImage(_ v: CGPoint) -> CGPoint {
        let d = CGPoint(x: (v.x - origin.x) / scale, y: (v.y - origin.y) / scale)
        return rotated ? CGPoint(x: imageSize.width - d.y, y: d.x) : d
    }

    public func toView(_ r: CGRect) -> CGRect { Self.bounds(toView(r.origin), toView(CGPoint(x: r.maxX, y: r.maxY))) }
    public func toImage(_ r: CGRect) -> CGRect { Self.bounds(toImage(r.origin), toImage(CGPoint(x: r.maxX, y: r.maxY))) }

    static func bounds(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

/// RGBA pixels, row 0 at the top, to rotate a preview for display exactly as `PreviewGeometry` maps it.
public struct RGBAImage: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4)
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        var b = [UInt8](repeating: 0, count: w * h * 4)
        let ok = b.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, bytes: b)
    }

    /// A quarter turn counter-clockwise: the top of the strip goes to the left.
    public func rotatedCCW() -> RGBAImage {
        let W = height, H = width
        var out = [UInt8](repeating: 0, count: W * H * 4)
        for y2 in 0..<H {
            for x2 in 0..<W {
                let x = width - 1 - y2, y = x2
                let s = (y * width + x) * 4, d = (y2 * W + x2) * 4
                out[d] = bytes[s]; out[d + 1] = bytes[s + 1]; out[d + 2] = bytes[s + 2]; out[d + 3] = bytes[s + 3]
            }
        }
        return RGBAImage(width: W, height: H, bytes: out)
    }

    /// The pixels inside a rectangle (whole pixels, inside the image).
    public func cropped(to r: CGRect) -> RGBAImage {
        let x0 = max(0, Int(r.minX.rounded(.down))), y0 = max(0, Int(r.minY.rounded(.down)))
        let x1 = min(width, Int(r.maxX.rounded(.up))), y1 = min(height, Int(r.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return RGBAImage(width: 0, height: 0, bytes: []) }
        var out = [UInt8](); out.reserveCapacity((x1 - x0) * (y1 - y0) * 4)
        for y in y0..<y1 { out.append(contentsOf: bytes[((y * width + x0) * 4)..<((y * width + x1) * 4)]) }
        return RGBAImage(width: x1 - x0, height: y1 - y0, bytes: out)
    }

    /// Turned the way a scan with this rotation is saved.
    public func rotated(_ r: Rotation) -> RGBAImage {
        var img = self
        for _ in 0..<((4 - r.quarterTurns) % 4) { img = img.rotatedCCW() }
        return img
    }

    public var cgImage: CGImage? {
        let data = Data(bytes) as CFData
        guard let p = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
