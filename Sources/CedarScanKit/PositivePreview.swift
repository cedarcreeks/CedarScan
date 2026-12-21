import CoreGraphics
import Foundation

/// A negative on a preview, shown as a positive so a person can tell which frames to keep. For looking only: frame
/// detection and the scans use the preview as the driver gave it. Epson's driver gives negative-mode previews as they
/// are on the film (measured on 21-dec: the holder black, the gaps light); only the scans come out inverted.
public enum PositivePreview {
    /// How a frame is shown large next to the strip.
    public enum Look: String, CaseIterable, Codable, Sendable {
        /// A colour negative turned positive.
        case colourPositive
        /// A black-and-white negative turned positive.
        case grayPositive
        /// As the driver gave it (slides, prints, or to see the film itself).
        case asScanned

        /// What suits a document type: negatives positive, the rest as scanned. Film not inverted is most often a
        /// colour negative; for slides scanned that way, choose `asScanned`.
        public static func `default`(for s: Source) -> Look {
            switch s {
            case .colorNegative, .rawFilm: return .colourPositive
            case .bwNegative: return .grayPositive
            case .positiveFilm, .flatbed: return .asScanned
            }
        }
    }

    /// A frame of a preview as it is shown large: cut out, turned positive (with the film base of the whole preview),
    /// and turned the way its scan will be saved.
    public static func frame(_ preview: RGBAImage, rect: CGRect, base: SIMD3<Float>?, look: Look, rotation: Rotation)
        -> RGBAImage {
        var f = preview.cropped(to: rect)
        if let b = base, f.width > 0 {
            switch look {
            case .colourPositive: f = positive(f, base: b)
            case .grayPositive: f = positive(f, base: b, gray: true)
            case .asScanned: break
            }
        }
        return f.rotated(rotation)
    }

    /// Darker than this (mean of the channels, 0…1) is the holder: opaque, no film to read.
    static let holderLevel: Float = 0.08

    /// The film base (the clearest film: the gaps between frames and the edges), per channel, 0…1: what an unexposed
    /// negative lets through. The holder (dark) and open light (white in every channel) are left out; of the rest, the
    /// brightest 3% is the base. Nil when there is no film to see.
    public static func filmBase(_ img: RGBAImage) -> SIMD3<Float>? {
        var film: [(lum: Float, rgb: SIMD3<Float>)] = []
        film.reserveCapacity(img.width * img.height / 4)
        let n = img.width * img.height
        for i in stride(from: 0, to: n, by: 2) {
            let r = Float(img.bytes[i * 4]) / 255, g = Float(img.bytes[i * 4 + 1]) / 255, b = Float(img.bytes[i * 4 + 2]) / 255
            let lum = (r + g + b) / 3
            if lum < holderLevel || min(r, g, b) >= 0.96 { continue }
            film.append((lum, SIMD3(r, g, b)))
        }
        guard film.count >= max(16, n / 200) else { return nil }
        film.sort { $0.lum < $1.lum }
        let top = film[(film.count * 97 / 100)...]
        func median(_ c: Int) -> Float { let v = top.map { $0.rgb[c] }.sorted(); return v[v.count / 2] }
        return SIMD3(median(0), median(1), median(2))
    }

    /// A colour negative as a positive: each channel's density over the film base, stretched between its 0.5th and
    /// 99.5th percentiles in this crop (which takes out the orange mask and most of a colour cast); `gray` does the same
    /// on the luminance, for black-and-white negatives. The crop is a frame with its border (film only, no holder): the
    /// densest highlights of a negative are as dark on a preview as a holder, so darkness cannot tell them apart.
    public static func positive(_ img: RGBAImage, base: SIMD3<Float>, gray: Bool = false) -> RGBAImage {
        let n = img.width * img.height
        guard n > 0 else { return img }
        let e = holderEdges(img)
        func isFilm(_ i: Int) -> Bool {
            let x = i % img.width, y = i / img.width
            return x >= e.left && x < img.width - e.right && y >= e.top && y < img.height - e.bottom
        }
        let lumBase = max((base.x + base.y + base.z) / 3, 1e-3)
        var d = [[Float]](repeating: [Float](repeating: 0, count: n), count: 3)
        for i in 0..<n {
            let r = Float(img.bytes[i * 4]) / 255, g = Float(img.bytes[i * 4 + 1]) / 255, b = Float(img.bytes[i * 4 + 2]) / 255
            if gray {
                let lum = (r + g + b) / 3
                let v = -log10f(max(lum / lumBase, 1e-3))
                d[0][i] = v; d[1][i] = v; d[2][i] = v
            } else {
                d[0][i] = -log10f(max(r / max(base.x, 1e-3), 1e-3))
                d[1][i] = -log10f(max(g / max(base.y, 1e-3), 1e-3))
                d[2][i] = -log10f(max(b / max(base.z, 1e-3), 1e-3))
            }
        }
        var out = [UInt8](repeating: 255, count: n * 4)
        for c in 0..<3 {
            var s = (0..<n).filter(isFilm).map { d[c][$0] }
            if s.isEmpty { s = d[c] }
            s.sort()
            let lo = s[s.count * 5 / 1000], hi = s[min(s.count - 1, s.count * 995 / 1000)]
            let span = max(hi - lo, 1e-4)
            for i in 0..<n {
                out[i * 4 + c] = isFilm(i) ? UInt8((min(max((d[c][i] - lo) / span, 0), 1) * 255).rounded()) : 0
            }
        }
        return RGBAImage(width: img.width, height: img.height, bytes: out)
    }

    /// How many rows and columns at each edge of a crop are holder: dark (mean luminance under 0.05) and flat (its
    /// standard deviation under 0.02), counted inwards from the edge until a line of film. The crop of a frame with its
    /// border can reach past the end of the strip (on the real strip of 21-dec, 15 rows at 0.007–0.018 with deviation
    /// 0.006 or less; the densest highlights of its frames, 0.075 at the 0.1th percentile). At most half of each side.
    static func holderEdges(_ img: RGBAImage) -> (top: Int, bottom: Int, left: Int, right: Int) {
        let w = img.width, h = img.height
        func lum(_ x: Int, _ y: Int) -> Float {
            let i = (y * w + x) * 4
            return (Float(img.bytes[i]) + Float(img.bytes[i + 1]) + Float(img.bytes[i + 2])) / (3 * 255)
        }
        func isHolder(_ v: [Float]) -> Bool {
            let m = v.reduce(0, +) / Float(v.count)
            let sd = (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(v.count)).squareRoot()
            return m < 0.05 && sd < 0.02
        }
        func count(_ lines: Int, _ line: (Int) -> [Float]) -> Int {
            var k = 0
            while k < lines / 2 && isHolder(line(k)) { k += 1 }
            return k
        }
        let top = count(h) { y in (0..<w).map { lum($0, y) } }
        let bottom = count(h) { y in (0..<w).map { lum($0, h - 1 - y) } }
        let left = count(w) { x in (0..<h).map { lum(x, $0) } }
        let right = count(w) { x in (0..<h).map { lum(w - 1 - x, $0) } }
        return (top, bottom, left, right)
    }
}

/// Moving the frame shown large along the strip.
public enum FrameFocus {
    /// The frame `by` places from `current` on a strip of `count` frames, kept on the strip; from none, the first
    /// (or the last, going back). Nil when there are no frames.
    public static func step(from current: Int?, count: Int, by: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let c = current else { return by >= 0 ? 0 : count - 1 }
        return min(max(c + by, 0), count - 1)
    }
}
