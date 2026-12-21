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

    /// The part of the image between two positions across (columns when the strip runs down the image, rows otherwise).
    func slice(across r: Range<Int>, alongIsY: Bool) -> GrayImage {
        if alongIsY {
            var p = [Float](); p.reserveCapacity(r.count * height)
            for y in 0..<height { p.append(contentsOf: pixels[(y * width + r.lowerBound)..<(y * width + r.upperBound)]) }
            return GrayImage(width: r.count, height: height, pixels: p)
        }
        return GrayImage(width: width, height: r.count, pixels: Array(pixels[(r.lowerBound * width)..<(r.upperBound * width)]))
    }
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

/// How much of the film each frame's rectangle takes.
public enum FrameCrop: String, Sendable, CaseIterable, Codable {
    /// The whole frame and a border: along the strip from the middle of the gap before to the middle of the gap after,
    /// plus 1 mm; across, the film the holder shows, up to 3 mm beyond the frame. Nothing of the picture is cut (cameras
    /// expose 36–37.5 mm, and detection can be a millimetre out); the person crops it afterwards.
    case bordered
    /// The nominal frame (36 × 24 mm) where it was found, plus the margin asked for.
    case tight
}

/// A frame found on a preview: its rectangle in preview pixels (origin top-left) and whether it holds an image.
public struct DetectedFrame: Sendable, Equatable {
    public var rect: CGRect
    /// False for a blank frame (unexposed, or the end of the strip): Epson Scan leaves those unselected.
    public var hasContent: Bool
    /// The share of the frame's rows with image detail, 0…1.
    public var content: Double
    /// Which strip it is on, counted across the holder from 0 (holders with several strips side by side).
    public var strip: Int = 0
}

/// Finds the frames of a film strip on a preview, as Epson Scan's thumbnail view does: frames are evenly spaced along
/// the strip, so the best fit of an evenly spaced row of frame windows to the rows that hold image detail gives them,
/// even when some frames are dark or blank or a gap between two frames is hard to see.
public enum FrameDetection {
    /// The frames on a preview, strip by strip: a holder with several strips side by side (the V500's, V600's,
    /// V700's…) is split across on its opaque bars, and each strip is read on its own; one strip is read whole.
    public static func detect(
        _ img: GrayImage, pixelsPerMM: Double, format: FrameFormat = .full35, marginMM: Double = 0,
        crop: FrameCrop = .tight
    ) -> [DetectedFrame] {
        let alongIsY = img.height >= img.width
        let runs = strips(img, alongIsY: alongIsY, pixelsPerMM: pixelsPerMM, format: format)
        guard runs.count > 1 else {
            return detectStrip(img, pixelsPerMM: pixelsPerMM, format: format, marginMM: marginMM, crop: crop)
        }
        var out: [DetectedFrame] = []
        for (i, r) in runs.enumerated() {
            let sub = img.slice(across: r, alongIsY: alongIsY)
            for var f in detectStrip(sub, pixelsPerMM: pixelsPerMM, format: format, marginMM: marginMM, crop: crop) {
                f.rect = alongIsY ? f.rect.offsetBy(dx: CGFloat(r.lowerBound), dy: 0)
                    : f.rect.offsetBy(dx: 0, dy: CGFloat(r.lowerBound))
                f.strip = i
                out.append(f)
            }
        }
        return out
    }

    /// The holder's level on a preview, if an outer edge shows one: a holder is opaque, so it is flat along the whole
    /// preview, dark on a raw scan and light once the driver has inverted a negative.
    static func holder(_ img: GrayImage, alongIsY: Bool, pixelsPerMM: Double) -> Float? {
        let L = alongIsY ? img.height : img.width, C = alongIsY ? img.width : img.height
        let e = max(2, Int((0.6 * pixelsPerMM).rounded()))
        guard C > 4 * e, L > 8 else { return nil }
        func flat(_ cs: Range<Int>) -> (mean: Float, sd: Float) {
            var s: Float = 0, s2: Float = 0, n: Float = 0
            for a in stride(from: 0, to: L, by: 3) {
                for c in cs { let v = alongIsY ? img[c, a] : img[a, c]; s += v; s2 += v * v; n += 1 }
            }
            let m = s / n
            return (m, max(s2 / n - m * m, 0).squareRoot())
        }
        // one flat edge is enough (the film can reach the other edge of the preview); two that disagree are not a holder
        let l = flat(0..<e), r = flat((C - e)..<C)
        switch (l.sd < 0.03, r.sd < 0.03) {
        case (true, true): return abs(l.mean - r.mean) < 0.06 ? (l.mean + r.mean) / 2 : nil
        case (true, false): return l.mean
        case (false, true): return r.mean
        case (false, false): return nil
        }
    }

    /// The strips across a preview: runs of film (or open slots) between the holder's opaque bars. One run, the whole
    /// width, when the preview is too narrow for two strips or nothing across is as dark as a holder.
    static func strips(_ img: GrayImage, alongIsY: Bool, pixelsPerMM: Double, format: FrameFormat) -> [Range<Int>] {
        let L = alongIsY ? img.height : img.width, C = alongIsY ? img.width : img.height
        let whole = [0..<C]
        // 35 mm film is 35 mm wide; two strips need more than 1.6 of that
        guard Double(C) / pixelsPerMM > 1.6 * (format.width + 11), L > 8 else { return whole }
        // each column's median along the preview: film (or an open slot) over most of the length, holder elsewhere
        var med = [Float](repeating: 0, count: C)
        var col = [Float]()
        col.reserveCapacity(L / 3 + 1)
        for c in 0..<C {
            col.removeAll(keepingCapacity: true)
            for a in stride(from: 0, to: L, by: 3) { col.append(alongIsY ? img[c, a] : img[a, c]) }
            col.sort()
            med[c] = col[col.count / 2]
        }
        guard let h = holder(img, alongIsY: alongIsY, pixelsPerMM: pixelsPerMM) else { return whole }
        let d = med.map { abs($0 - h) }
        let far = d.sorted()[Int(Double(C - 1) * 0.90)]
        guard far > 0.1 else { return whole }
        // close to the holder's level: a dark picture is still well away from an opaque bar
        let thr = max(0.04, 0.12 * far)
        var runs: [Range<Int>] = []
        var c = 0
        while c < C {
            guard d[c] > thr else { c += 1; continue }
            var e = c
            while e < C && d[e] > thr { e += 1 }
            // a bar narrower than 1.5 mm is not a bar
            if let last = runs.last, Double(c - last.upperBound) < 1.5 * pixelsPerMM {
                runs[runs.count - 1] = last.lowerBound..<e
            } else {
                runs.append(c..<e)
            }
            c = e
        }
        let minWidth = 0.6 * format.width * pixelsPerMM
        runs = runs.filter { Double($0.count) >= minWidth }
        return runs.count > 1 ? runs : whole
    }

    /// The frames of one strip (see `detect`).
    static func detectStrip(
        _ img: GrayImage, pixelsPerMM: Double, format: FrameFormat, marginMM: Double, crop: FrameCrop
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

        // 4. Across the strip. First the film the holder shows (see `holder`); then, inside it (the step from holder to
        //    film would pull the frame off the picture, measured on synthetic holders), the frame-wide band with the
        //    most detail inside the frames found.
        let p = best.pitch * pixelsPerMM
        let r0 = max(best.offset + Int((Double(best.first) * p).rounded()), 0)
        let r1 = min(best.offset + Int((Double(best.last) * p).rounded()) + frameLen, L)
        var col = [Float](repeating: 0, count: C)
        var nRows: Float = 0
        for a in stride(from: r0, to: r1, by: 2) { for c in 0..<C { col[c] += px(a, c) }; nRows += 1 }
        if nRows > 0 { col = col.map { $0 / nRows } }
        var f0 = 0, f1 = C
        if let h = holder(img, alongIsY: alongIsY, pixelsPerMM: pixelsPerMM) {
            let d = col.map { abs($0 - h) }
            let far = d.sorted()[Int(Double(C - 1) * 0.9)]
            if far > 0.08 {
                // the widest run of columns well away from the holder's level
                var c = 0, widest = -1
                while c < C {
                    guard d[c] > 0.35 * far else { c += 1; continue }
                    var e = c
                    while e < C && d[e] > 0.35 * far { e += 1 }
                    if e - c > widest { widest = e - c; f0 = c; f1 = e }
                    c = e
                }
            }
        }
        let g0 = max(f0 + 1, 1), g1 = min(f1 - 1, C - 1)
        var across = [Float](repeating: 0, count: C)
        if g0 < g1 {
            for k in best.first...best.last {
                let a0 = best.offset + Int((Double(k) * p).rounded())
                for a in stride(from: max(a0, 1), to: min(a0 + frameLen, L - 1), by: 2) {
                    for c in g0..<g1 { across[c] += abs(px(a, c + 1) - px(a, c - 1)) }
                }
            }
        }
        let w = min(frameWid, C)
        var cBest = max(0, min(C - w, (f0 + f1 - w) / 2))
        if f1 - f0 > w {
            var sBest: Float = -1
            var s: Float = across[f0..<(f0 + w)].reduce(0, +)
            for c in f0...(f1 - w) {
                if c > f0 { s += across[c + w - 1] - across[c - 1] }
                if s > sBest { sBest = s; cBest = c }
            }
        }

        // 5. The rectangles inside the preview: the nominal frame plus the margin, or the whole frame with its border.
        var before = Int((marginMM * pixelsPerMM).rounded()), after = before
        var x0 = max(cBest - before, 0), x1 = min(cBest + w + before, C)
        if crop == .bordered {
            // along: to the middle of the gap on each side, plus 1 mm
            before = Int(((p - Double(frameLen)) / 2 + pixelsPerMM).rounded()); after = before
            // across: the film the holder shows; with no holder to see, 3 mm beyond the frame on each side
            if f0 > 0 || f1 < C {
                x0 = f0; x1 = f1
            } else {
                let reach = Int((3 * pixelsPerMM).rounded())
                x0 = max(0, cBest - reach); x1 = min(C, cBest + w + reach)
            }
        }
        var out: [DetectedFrame] = []
        for k in best.first...best.last {
            let a = best.offset + Int((Double(k) * p).rounded())
            let busy = Double(sum(a, a + frameLen) + frameLen) / Double(2 * frameLen)
            let a0 = max(a - before, 0), a1 = min(a + frameLen + after, L)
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
