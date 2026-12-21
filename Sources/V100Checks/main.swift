// The checks of V100Kit that need no scanner: `swift run V100Checks` (bash scripts/verify.sh runs them).
// Command Line Tools have no XCTest, so this is a plain executable that counts failures and exits non-zero.
import CoreGraphics
import Foundation
import V100Kit

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(what())") }
}

/// A small, seeded generator, so a failing case can be replayed (SplitMix64).
struct Rng {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ r: ClosedRange<Double>) -> Double { r.lowerBound + unit() * (r.upperBound - r.lowerBound) }
    mutating func int(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.count)) }
}

// MARK: - Settings

for s in Source.allCases {
    let st = ScanSettings(source: s)
    check(st.problem(supportedResolutions: [50, 300, 2400, 3200]) == nil, "defaults of \(s) are valid")
    check(s.imageTypes.contains(s.defaultImageType), "default image type of \(s) is offered")
}
check(Source.flatbed.functionalUnit == 0 && Source.positiveFilm.functionalUnit == 1, "flatbed 0, positive 1")
check(Source.colorNegative.functionalUnit == 2 && Source.bwNegative.functionalUnit == 2, "negatives on unit 2")
check(Source.rawFilm.functionalUnit == 1, "raw film is scanned as a positive (not inverted)")
var st = ScanSettings(source: .colorNegative)
st.imageType = .color48; st.format = .jpeg
check(st.problem(supportedResolutions: []) != nil, "48-bit into JPEG is refused")
st.format = .tiff
check(st.problem(supportedResolutions: []) == nil, "48-bit into TIFF is fine")
st.resolution = 1234
check(st.problem(supportedResolutions: [300, 1200]) != nil, "a resolution the scanner does not offer is refused")
st.resolution = 1200; st.corrections.dustRemoval = 4
check(st.problem(supportedResolutions: [1200]) != nil, "dust removal 4 is out of range")
st.corrections.dustRemoval = 3; st.prefix = "a/b"
check(st.problem(supportedResolutions: [1200]) != nil, "a prefix with / is refused")
var bw = ScanSettings(source: .bwNegative); bw.imageType = .color24
check(bw.problem(supportedResolutions: []) != nil, "colour is not offered for B&W negative")
check(ImageType.color48.bitsPerChannel == 16 && ImageType.gray8.bitsPerChannel == 8 && ImageType.blackAndWhite.bitsPerChannel == 1, "bits per channel")

// MARK: - File names

let names = FileNames.next(count: 3, prefix: "scan", start: 1, format: .tiff,
                           existing: ["scan0001.tif", "SCAN0002.JPG", "other.tif"])
check(names == ["scan0003", "scan0004", "scan0005"], "names skip existing files in any format and case: \(names)")
check(FileNames.next(count: 2, prefix: "f", start: 7, format: .png, existing: []) == ["f0007", "f0008"], "start number")
var rngNames = Rng(s: 7)
for _ in 0..<200 {
    let taken = Set((0..<rngNames.int(0...20)).map { _ in "s" + String(format: "%04d", rngNames.int(0...30)) + ".tif" })
    let got = FileNames.next(count: rngNames.int(1...10), prefix: "s", start: rngNames.int(0...10), format: .tiff, existing: taken)
    check(Set(got).count == got.count, "names are unique")
    check(got.allSatisfy { !taken.contains($0 + ".tif") }, "never an existing name")
}

// MARK: - Frame detection on synthetic strips

/// A V100 film-holder preview: opaque holder, the strip's clear base, frames with image detail, evenly spaced.
struct Strip {
    var img: GrayImage
    var frameStarts: [Double]  // mm along the strip, every frame put on it
    var blank: Set<Int>
}

func makeStrip(_ r: inout Rng, ppmm: Double, horizontal: Bool = false) -> Strip {
    let areaL = 244.3, areaC = 33.0
    let L = Int(areaL * ppmm), C = Int(areaC * ppmm)
    var a = [Float](repeating: 0.04, count: L * C)  // holder: no light through
    let stripStart = r.range(0...30), stripEnd = min(areaL, stripStart + r.range(150...240))
    let pitch = r.range(37.3...39.7)
    let first = stripStart + r.range(0.5...6)
    let base = Float(r.range(0.45...0.8))
    var starts: [Double] = []
    var t = first
    while t + 36 <= stripEnd - 0.3 { starts.append(t); t += pitch }
    var blank = Set<Int>()
    if starts.count > 2, r.unit() < 0.4 { blank.insert(r.int(0...(starts.count - 1))) }
    let cross0 = (areaC - 24) / 2 + r.range(-1.5...1.5)
    for y in 0..<L {
        let mm = Double(y) / ppmm
        if mm < stripStart || mm > stripEnd { continue }
        for x in 0..<C { a[y * C + x] = base }
    }
    // frame content: blocky random texture (like a scene), with a few large flat areas (sky, walls)
    for (k, s) in starts.enumerated() where !blank.contains(k) {
        let y0 = Int(s * ppmm), y1 = Int((s + 36) * ppmm)
        let x0 = Int(cross0 * ppmm), x1 = Int((cross0 + 24) * ppmm)
        let block = max(2, Int(ppmm * r.range(0.5...2)))
        var level = [Int: Float]()
        for y in y0..<min(y1, L) {
            for x in max(x0, 0)..<min(x1, C) {
                let key = (y / block) * 10_000 + x / block
                if level[key] == nil {
                    level[key] = (y - y0) < (y1 - y0) / 5 && r.unit() < 0.5 ? Float(0.3) : Float(r.range(0.1...0.95))
                }
                a[y * C + x] = level[key]!
            }
        }
    }
    for i in 0..<a.count { a[i] = min(1, max(0, a[i] + Float(r.range(-0.012...0.012)))) }
    var img = GrayImage(width: C, height: L, pixels: a)
    if horizontal {
        var b = [Float](repeating: 0, count: L * C)
        for y in 0..<L { for x in 0..<C { b[x * L + y] = a[y * C + x] } }
        img = GrayImage(width: L, height: C, pixels: b)
    }
    return Strip(img: img, frameStarts: starts, blank: blank)
}

var rng = Rng(s: 2026_12_21)
var hits = 0, total = 0
let ppmm = 300 / 25.4  // the V100 previews at 300 ppi
for i in 0..<60 {
    let horizontal = i % 10 == 9
    let s = makeStrip(&rng, ppmm: ppmm, horizontal: horizontal)
    let found = FrameDetection.detect(s.img, pixelsPerMM: ppmm)
    let along: (CGRect) -> Double = { horizontal ? Double($0.minX) / ppmm : Double($0.minY) / ppmm }
    let withContent = found.filter(\.hasContent).map { along($0.rect) }
    let expected = s.frameStarts.enumerated().filter { !s.blank.contains($0.offset) }.map(\.element)
    total += 1
    // every frame with an image is found within 0.75 mm, and nothing else is marked as holding one
    let matched = expected.allSatisfy { e in withContent.contains { abs($0 - e) <= 0.75 } }
    let extra = withContent.filter { w in !expected.contains { abs($0 - w) <= 0.75 } }
    if matched && extra.isEmpty { hits += 1 } else {
        print("  strip \(i): expected \(expected.map { String(format: "%.1f", $0) }) found \(withContent.map { String(format: "%.1f", $0) }) all \(found.map { String(format: "%.1f:%.2f", along($0.rect), $0.content) })")
    }
    for f in found {
        let r = f.rect
        check(r.minX >= 0 && r.minY >= 0 && r.maxX <= CGFloat(s.img.width) && r.maxY <= CGFloat(s.img.height), "frame inside the preview")
    }
}
check(hits == total, "frames found on \(hits) of \(total) synthetic strips")

// a preview with no film at all (only the holder) has no frames
let empty = GrayImage(width: 390, height: 2885, pixels: (0..<(390 * 2885)).map { _ in Float(0.04 + rng.range(-0.01...0.01)) })
check(FrameDetection.detect(empty, pixelsPerMM: ppmm).filter(\.hasContent).isEmpty, "no frames on an empty holder")

// the margin grows each frame by the same amount on each side, inside the preview
var rm = Rng(s: 99)
let sm = makeStrip(&rm, ppmm: ppmm)
let f0 = FrameDetection.detect(sm.img, pixelsPerMM: ppmm), f1 = FrameDetection.detect(sm.img, pixelsPerMM: ppmm, marginMM: 1)
check(f0.count == f1.count && zip(f0, f1).allSatisfy { $1.rect.contains($0.rect) }, "margin contains the frame")

// MARK: - Preview resolution from the preview itself

let film = UnitInfo(unit: 1, resolutions: [], preferredResolutions: [], bitDepths: [8, 16],
                    areaCM: CGSize(width: 3.302, height: 24.4348), previewResolution: 300, vendorFeatures: [])
check(abs(film.previewPPI(imageSize: CGSize(width: 390, height: 2885)) - 300) < 0.5, "a 390×2885 strip preview is 300 ppi")
check(abs(film.previewPPI(imageSize: CGSize(width: 780, height: 5771)) - 600) < 0.5,
      "a 780×5771 strip preview is 600 ppi, whatever the driver says (measured in the app)")
let glass = UnitInfo(unit: 0, resolutions: [], preferredResolutions: [], bitDepths: [8],
                     areaCM: CGSize(width: 21.59, height: 29.718), previewResolution: 300, vendorFeatures: [])
check(abs(glass.previewPPI(imageSize: CGSize(width: 850, height: 1170)) - 100) < 0.5, "a flatbed page at 100 ppi")

// MARK: - Preview geometry and the rotated preview

var rg = Rng(s: 5)
for _ in 0..<300 {
    let img = CGSize(width: rg.int(10...500), height: rg.int(10...3000))
    let view = CGSize(width: rg.int(50...1600), height: rg.int(50...1200))
    let g = PreviewGeometry(imageSize: img, viewSize: view, rotated: rg.unit() < 0.5)
    let p = CGPoint(x: rg.range(0...Double(img.width)), y: rg.range(0...Double(img.height)))
    let back = g.toImage(g.toView(p))
    check(abs(back.x - p.x) < 1e-6 && abs(back.y - p.y) < 1e-6, "view ↔ preview round trip")
    check(g.imageFrame.insetBy(dx: -1e-6, dy: -1e-6).contains(g.toView(p)), "a preview point lands on the shown preview")
    let r = CGRect(x: p.x, y: p.y, width: rg.range(0...50), height: rg.range(0...50))
    let rb = g.toImage(g.toView(r))
    check(abs(rb.minX - r.minX) < 1e-6 && abs(rb.width - r.width) < 1e-6 && abs(rb.height - r.height) < 1e-6, "rect round trip")
}
check(PreviewGeometry.shouldRotate(CGSize(width: 390, height: 2885)) && !PreviewGeometry.shouldRotate(CGSize(width: 2550, height: 3510)),
      "a strip is shown lying down, a flatbed page is not")
// the rotated pixels sit where the geometry says (scale 1, view = rotated image): pixel centres map to pixel centres
var rr = Rng(s: 11)
let (rw, rh) = (7, 19)
let src = RGBAImage(width: rw, height: rh, bytes: (0..<(rw * rh * 4)).map { _ in UInt8(rr.int(0...255)) })
let rot = src.rotatedCCW()
let g1 = PreviewGeometry(imageSize: CGSize(width: rw, height: rh), viewSize: CGSize(width: rh, height: rw), rotated: true)
var same = true
for y in 0..<rh { for x in 0..<rw {
    let v = g1.toView(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
    let (x2, y2) = (Int(v.x.rounded(.down)), Int(v.y.rounded(.down)))
    for k in 0..<4 where src.bytes[(y * rw + x) * 4 + k] != rot.bytes[(y2 * rot.width + x2) * 4 + k] { same = false }
} }
check(same && rot.width == rh && rot.height == rw, "the rotated preview matches the geometry pixel by pixel")
check(src.rotatedCCW().rotatedCCW().rotatedCCW().rotatedCCW() == src, "four quarter turns give the image back")

print("V100Checks: \(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
