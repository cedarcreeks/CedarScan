import CoreGraphics
import Foundation

/// A greyscale image, 0 (black) … 1 (white), row by row.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [Float]

    public init(width: Int, height: Int, pixels: [Float]) {
        precondition(pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: bytes.map { Float($0) / 255 })
    }

    @inline(__always) public subscript(x: Int, y: Int) -> Float { pixels[y * width + x] }
}

/// A frame size on the film, in millimetres, and how far apart cameras put frames.
public struct FrameFormat: Sendable, Equatable {
    public var length: Double
    public var width: Double
    public var pitch: ClosedRange<Double>

    public init(length: Double, width: Double, pitch: ClosedRange<Double>) {
        self.length = length
        self.width = width
        self.pitch = pitch
    }

    /// 35 mm film, 36 × 24 mm frames. Cameras advance 37–40 mm between frames (a 1–4 mm gap).
    public static let full35 = FrameFormat(length: 36, width: 24, pitch: 37.0...40.0)
}

/// A frame found on a preview: its rectangle in preview pixels (origin top-left) and whether it holds an image.
public struct DetectedFrame: Sendable, Equatable {
    public var rect: CGRect
    /// False for a blank frame (unexposed, or the end of the strip): Epson Scan leaves those unselected.
    public var hasContent: Bool
    /// The share of the frame's rows with image detail, 0…1.
    public var content: Double
}

/// Finds the frames of a film strip on a preview, as Epson Scan's thumbnail view does: frames are evenly spaced along
/// the strip, so the best fit of an evenly spaced row of frame windows to the rows that hold image detail gives them,
/// even when some frames are dark or blank or a gap between two frames is hard to see.
public enum FrameDetection {
    public static func detect(
        _ img: GrayImage, pixelsPerMM: Double, format: FrameFormat = .full35, marginMM: Double = 0
    ) -> [DetectedFrame] {
        let alongIsY = img.height >= img.width
        let L = alongIsY ? img.height : img.width  // along the strip
        let C = alongIsY ? img.width : img.height  // across it
        @inline(__always) func px(_ a: Int, _ c: Int) -> Float { alongIsY ? img[c, a] : img[a, c] }

        let frameLen = Int((format.length * pixelsPerMM).rounded())
        let frameWid = Int((format.width * pixelsPerMM).rounded())
        guard L > frameLen, C >= 4, frameLen > 4 else { return [] }

        // 1. Image detail per row: how much the row varies across the middle of the strip (away from the holder and
        //    the sprocket holes). The clear film base between frames and the holder are flat; an image is not, even a
        //    soft one, because its rows change across the frame.
        let c0 = C / 5, c1 = C - C / 5
        var detail = [Float](repeating: 0, count: L)
        for a in 0..<L {
            var s: Float = 0, s2: Float = 0
            for c in c0..<c1 { let v = px(a, c); s += v; s2 += v * v }
            let n = Float(c1 - c0), m = s / n
            detail[a] = (max(s2 / n - m * m, 0)).squareRoot()
        }
        detail = smooth(detail, radius: max(1, Int(0.4 * pixelsPerMM)))

        // 2. Rows with detail (+1) and without (-1), by a threshold between the quiet rows and the busy ones.
        let sorted = detail.sorted()
        let lo = sorted[Int(Double(L - 1) * 0.10)], hi = sorted[Int(Double(L - 1) * 0.90)]
        guard hi - lo > 0.002 else { return [] }
        let thr = lo + (hi - lo) * 0.2
        var prefix = [Int](repeating: 0, count: L + 1)
        for a in 0..<L { prefix[a + 1] = prefix[a] + (detail[a] > thr ? 1 : -1) }
        func sum(_ a: Int, _ b: Int) -> Int { prefix[min(max(b, 0), L)] - prefix[min(max(a, 0), L)] }

        // 3. Evenly spaced windows: every pitch and offset; the best contiguous run of windows (busy inside, quiet in
        //    the gaps between them) wins.
        var best = (score: Int.min, pitch: 0.0, offset: 0, first: 0, last: -1)
        let step = 0.05
        var pitchMM = format.pitch.lowerBound
        while pitchMM <= format.pitch.upperBound + 1e-9 {
            let p = pitchMM * pixelsPerMM
            let pi = Int(p.rounded())
            for offset in stride(from: -pi, to: pi, by: 1) {
                var run = 0, runFirst = 0
                var k = 0
                while true {
                    let a = offset + Int((Double(k) * p).rounded())
                    if a + frameLen > L { break }
                    if a >= 0 {
                        let next = offset + Int((Double(k + 1) * p).rounded())
                        let gap = a + frameLen + 1 < L ? sum(a + frameLen, min(next, L)) : 0
                        let v = sum(a, a + frameLen) - gap
                        if run <= 0 { run = v; runFirst = k } else { run += v }
                        if run > best.score { best = (run, pitchMM, offset, runFirst, k) }
                    }
                    k += 1
                }
            }
            pitchMM += step
        }
        guard best.last >= best.first, best.score > 0 else { return [] }

        // 4. Across the strip: the frame-wide band with the most detail inside the frames found.
        let p = best.pitch * pixelsPerMM
        var across = [Float](repeating: 0, count: C)
        for k in best.first...best.last {
            let a0 = best.offset + Int((Double(k) * p).rounded())
            for a in stride(from: max(a0, 1), to: min(a0 + frameLen, L - 1), by: 2) {
                for c in 1..<(C - 1) { across[c] += abs(px(a, c + 1) - px(a, c - 1)) }
            }
        }
        let w = min(frameWid, C)
        var cBest = (C - w) / 2, sBest: Float = -1
        var s: Float = across[0..<w].reduce(0, +)
        for c in 0...(C - w) {
            if c > 0 { s += across[c + w - 1] - across[c - 1] }
            if s > sBest { sBest = s; cBest = c }
        }

        // 5. The rectangles, with the margin, inside the preview.
        let m = Int((marginMM * pixelsPerMM).rounded())
        var out: [DetectedFrame] = []
        for k in best.first...best.last {
            let a = best.offset + Int((Double(k) * p).rounded())
            let busy = Double(sum(a, a + frameLen) + frameLen) / Double(2 * frameLen)
            let a0 = max(a - m, 0), a1 = min(a + frameLen + m, L)
            let x0 = max(cBest - m, 0), x1 = min(cBest + w + m, C)
            let r = alongIsY
                ? CGRect(x: x0, y: a0, width: x1 - x0, height: a1 - a0)
                : CGRect(x: a0, y: x0, width: a1 - a0, height: x1 - x0)
            out.append(DetectedFrame(rect: r, hasContent: busy >= 0.35, content: busy))
        }
        return out
    }

    static func smooth(_ v: [Float], radius: Int) -> [Float] {
        guard radius > 0, v.count > 2 * radius else { return v }
        var acc = [Float](repeating: 0, count: v.count + 1)
        for i in 0..<v.count { acc[i + 1] = acc[i] + v[i] }
        return (0..<v.count).map { i in
            let a = max(0, i - radius), b = min(v.count, i + radius + 1)
            return (acc[b] - acc[a]) / Float(b - a)
        }
    }
}
