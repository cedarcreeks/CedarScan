// The checks of CedarScanKit that need no scanner: `swift run CedarScanChecks` (bash scripts/verify.sh runs them).
// Command Line Tools have no XCTest, so this is a plain executable that counts failures and exits non-zero.
import CoreGraphics
import Foundation
import ImageIO
import CedarScanUI
import CedarScanKit

// Everything the checks write, preferences included, goes in here and is removed at the end: they used to leave a folder and a
// preferences file behind on every run. Not a `defer`: the program ends with `exit`, which skips it.
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cedarscan-checks-\(getpid())")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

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
    check(st.problem(supportedResolutions: [50, 300, 2400, 3200], optical: nil) == nil, "defaults of \(s) are valid")
    check(s.imageTypes.contains(s.defaultImageType), "default image type of \(s) is offered")
}
check(Source.flatbed.functionalUnit == 0 && Source.positiveFilm.functionalUnit == 1, "flatbed 0, positive 1")
check(Source.colorNegative.functionalUnit == 2 && Source.bwNegative.functionalUnit == 2, "negatives on unit 2")
check(Source.rawFilm.functionalUnit == 1, "raw film is scanned as a positive (not inverted)")
var st = ScanSettings(source: .colorNegative)
st.imageType = .color48; st.format = .jpeg
check(st.problem(supportedResolutions: [], optical: nil) != nil, "48-bit into JPEG is refused")
st.format = .tiff
check(st.problem(supportedResolutions: [], optical: nil) == nil, "48-bit into TIFF is fine")
st.resolution = 1234
check(st.problem(supportedResolutions: [300, 1200], optical: nil) != nil, "a resolution the scanner does not offer is refused")
st.resolution = 1200; st.corrections.dustRemoval = 4
check(st.problem(supportedResolutions: [1200], optical: nil) != nil, "dust removal 4 is out of range")
st.corrections.dustRemoval = 3; st.prefix = "a/b"
check(st.problem(supportedResolutions: [1200], optical: nil) != nil, "a prefix with / is refused")
var bw = ScanSettings(source: .bwNegative); bw.imageType = .color24
check(bw.problem(supportedResolutions: [], optical: nil) != nil, "colour is not offered for B&W negative")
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

// MARK: - Bordered frames: nothing of the picture is cut

/// A strip closer to real film: frames 36–37.5 mm long and 24–24.8 mm wide (cameras differ), the holder covering the
/// film's edges across, the picture off-centre across the film.
struct Film {
    var img: GrayImage
    var frames: [(start: Double, length: Double)]  // mm along
    var blank: Set<Int>
    var band: ClosedRange<Double>  // mm across: the picture
    var film: ClosedRange<Double>  // mm across: the film the holder shows
}

func makeFilm(_ r: inout Rng, ppmm: Double, horizontal: Bool) -> Film {
    let areaL = 244.3, areaC = 33.0
    let L = Int(areaL * ppmm), C = Int(areaC * ppmm)
    var a = [Float](repeating: 0.03, count: L * C)
    let f0 = r.range(0...3), f1 = areaC - r.range(0...3)  // the holder covers 0–3 mm of each side
    let wid = r.range(24...24.8)
    let b0 = f0 + r.range(0.5...max(0.6, (f1 - f0) - wid - 0.5))
    let stripStart = r.range(0...20), stripEnd = min(areaL, stripStart + r.range(170...240))
    let base = Float(r.range(0.45...0.8))
    var frames: [(Double, Double)] = []
    var t = stripStart + r.range(0.5...5)
    // one camera per strip: its frame length (36–37.5 mm) and gap (0.6–2.6 mm), each within ±0.2 mm frame to frame
    let len0 = r.range(36.2...37.3), gap0 = r.range(0.8...2.4)
    while true {
        let len = len0 + r.range(-0.2...0.2)
        if t + len > stripEnd - 0.3 { break }
        frames.append((t, len))
        t += len + gap0 + r.range(-0.2...0.2)
    }
    var blank = Set<Int>()
    if frames.count > 2, r.unit() < 0.3 { blank.insert(r.int(0...(frames.count - 1))) }
    let fc0 = Int(f0 * ppmm), fc1 = min(C, Int(f1 * ppmm))
    for y in 0..<L {
        let mm = Double(y) / ppmm
        if mm < stripStart || mm > stripEnd { continue }
        for x in fc0..<fc1 { a[y * C + x] = base }
    }
    for (k, f) in frames.enumerated() where !blank.contains(k) {
        let y0 = Int(f.0 * ppmm), y1 = min(L, Int((f.0 + f.1) * ppmm))
        let x0 = Int(b0 * ppmm), x1 = min(fc1, Int((b0 + wid) * ppmm))
        let block = max(2, Int(ppmm * r.range(0.5...2)))
        var level = [Int: Float]()
        for y in y0..<y1 {
            for x in x0..<x1 {
                let key = (y / block) * 10_000 + x / block
                if level[key] == nil { level[key] = Float(r.range(0.1...0.95)) }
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
    return Film(img: img, frames: frames.map { (start: $0.0, length: $0.1) }, blank: blank, band: b0...(b0 + wid),
                film: f0...f1)
}

var rf = Rng(s: 2026_12_22)
var whole = 0, wholeTotal = 0
for i in 0..<60 {
    let horizontal = i % 6 == 5
    var s = makeFilm(&rf, ppmm: ppmm, horizontal: horizontal)
    if i % 4 == 2 { s.img.pixels = s.img.pixels.map { 1 - $0 } }  // inverted by the driver (negative mode)
    let found = FrameDetection.detect(s.img, pixelsPerMM: ppmm, crop: .bordered).filter(\.hasContent)
    func along(_ r: CGRect) -> ClosedRange<Double> {
        horizontal ? Double(r.minX) / ppmm...Double(r.maxX) / ppmm : Double(r.minY) / ppmm...Double(r.maxY) / ppmm
    }
    func across(_ r: CGRect) -> ClosedRange<Double> {
        horizontal ? Double(r.minY) / ppmm...Double(r.maxY) / ppmm : Double(r.minX) / ppmm...Double(r.maxX) / ppmm
    }
    let px = 1.0 / ppmm
    var ok = true, why = ""
    let pictures = s.frames.enumerated().filter { !s.blank.contains($0.offset) }
    // every picture is inside one frame's rectangle, whole: along and across
    for (k, f) in pictures {
        let fits = found.contains { r in
            let al = along(r.rect), ac = across(r.rect)
            return al.lowerBound <= f.start + px && al.upperBound >= f.start + f.length - px
                && ac.lowerBound <= s.band.lowerBound + px && ac.upperBound >= min(s.band.upperBound, s.film.upperBound) - px
        }
        if !fits { ok = false; why += " picture \(k) at \(String(format: "%.1f+%.1f", f.start, f.length)) not whole;" }
    }
    for r in found {
        let al = along(r.rect), ac = across(r.rect)
        // no more than 2.5 mm of a neighbour's picture, and nothing of the holder beyond a pixel
        for f in s.frames {
            let overlap = min(al.upperBound, f.start + f.length) - max(al.lowerBound, f.start)
            if overlap > 2.5 && overlap < f.length - 2.5 { ok = false; why += " \(String(format: "%.1f", overlap)) mm of a neighbour;" }
        }
        if ac.lowerBound < s.film.lowerBound - 2 * px || ac.upperBound > s.film.upperBound + 2 * px {
            ok = false; why += " holder across (\(String(format: "%.1f-%.1f", ac.lowerBound, ac.upperBound)) vs film \(String(format: "%.1f-%.1f", s.film.lowerBound, s.film.upperBound)));"
        }
    }
    wholeTotal += 1
    if ok { whole += 1 } else { print("  film \(i):\(why)") }
}
check(whole == wholeTotal, "bordered frames hold the whole picture on \(whole) of \(wholeTotal) films")

// the nominal 36 × 24 mm sits on the picture across: at least 22.5 of its 24 mm on the picture, on films and on
// holders (the step from holder to film must not pull it off), raw and inverted
var tightOK = 0, tightTotal = 0
var rt = Rng(s: 2026_12_24)
for i in 0..<60 {
    var bands: [ClosedRange<Double>] = []
    var img: GrayImage
    if i % 2 == 0 {
        let s = makeFilm(&rt, ppmm: ppmm, horizontal: false); img = s.img; bands = [s.band]
    } else {
        let h = makeHolder(&rt, ppmm: ppmm); img = h.img; bands = h.strips.map(\.band)
    }
    if i % 4 >= 2 { img.pixels = img.pixels.map { 1 - $0 } }
    let found = FrameDetection.detect(img, pixelsPerMM: ppmm, crop: .tight).filter(\.hasContent)
    let bad = found.filter { f in
        let x0 = Double(f.rect.minX) / ppmm, x1 = Double(f.rect.maxX) / ppmm
        return !bands.contains { min(x1, $0.upperBound) - max(x0, $0.lowerBound) >= 22.5 }
    }
    tightTotal += 1
    if bad.isEmpty && !found.isEmpty { tightOK += 1 } else {
        print("  tight \(i): \(bad.count) of \(found.count) off the picture, e.g. \(bad.first.map { String(format: "%.1f-%.1f", Double($0.rect.minX) / ppmm, Double($0.rect.maxX) / ppmm) } ?? "-") vs \(bands.map { String(format: "%.1f-%.1f", $0.lowerBound, $0.upperBound) })")
    }
}
check(tightOK == tightTotal, "the nominal frame sits on the picture across on \(tightOK) of \(tightTotal) films and holders")

// MARK: - Several strips side by side (the holders of the V500, V550/V600, V700/V750, V800/V850)

/// A holder with 2–4 slots across, separated by opaque bars 3–8 mm wide; each slot holds a strip (its own camera), or is
/// empty (light straight through, no picture), or is covered.
struct Holder {
    var img: GrayImage
    var strips: [(film: ClosedRange<Double>, band: ClosedRange<Double>, frames: [(start: Double, length: Double)], blank: Set<Int>)]
    var emptySlots: [ClosedRange<Double>]
}

func makeHolder(_ r: inout Rng, ppmm: Double) -> Holder {
    let areaL = 228.0
    let n = r.int(2...4)
    var x = r.range(2...6)
    var slots: [ClosedRange<Double>] = []
    for _ in 0..<n { let w = r.range(25.5...31); slots.append(x...(x + w)); x += w + r.range(3...8) }
    let areaC = x + r.range(1...4)
    let L = Int(areaL * ppmm), C = Int(areaC * ppmm)
    var a = [Float](repeating: 0.03, count: L * C)
    let empty = n > 2 && r.unit() < 0.4 ? r.int(0...(n - 1)) : -1
    var strips: [(ClosedRange<Double>, ClosedRange<Double>, [(start: Double, length: Double)], Set<Int>)] = []
    var empties: [ClosedRange<Double>] = []
    for (si, s) in slots.enumerated() {
        let c0 = Int(s.lowerBound * ppmm), c1 = min(C, Int(s.upperBound * ppmm))
        if si == empty {
            for y in Int(4 * ppmm)..<Int((areaL - 4) * ppmm) { for c in c0..<c1 { a[y * C + c] = 0.97 } }
            empties.append(s)
            continue
        }
        let base = Float(r.range(0.45...0.8))
        let stripStart = r.range(2...15), stripEnd = min(areaL - 2, stripStart + r.range(150...215))
        let wid = r.range(24...24.8)
        let b0 = s.lowerBound + r.range(0.3...max(0.4, s.upperBound - s.lowerBound - wid - 0.3))
        let len0 = r.range(36.2...37.3), gap0 = r.range(0.8...2.4)
        var frames: [(start: Double, length: Double)] = []
        var tt = stripStart + r.range(0.5...4)
        while true {
            let len = len0 + r.range(-0.2...0.2)
            if tt + len > stripEnd - 0.3 { break }
            frames.append((start: tt, length: len)); tt += len + gap0 + r.range(-0.2...0.2)
        }
        var blank = Set<Int>()
        if frames.count > 2, r.unit() < 0.3 { blank.insert(r.int(0...(frames.count - 1))) }
        for y in Int(stripStart * ppmm)..<min(L, Int(stripEnd * ppmm)) { for c in c0..<c1 { a[y * C + c] = base } }
        for (k, f) in frames.enumerated() where !blank.contains(k) {
            let y0 = Int(f.start * ppmm), y1 = min(L, Int((f.start + f.length) * ppmm))
            let x0 = Int(b0 * ppmm), x1 = min(c1, Int((b0 + wid) * ppmm))
            let block = max(2, Int(ppmm * r.range(0.5...2)))
            var level = [Int: Float]()
            for y in y0..<y1 {
                for xx in x0..<x1 {
                    let key = (y / block) * 10_000 + xx / block
                    if level[key] == nil { level[key] = Float(r.range(0.1...0.95)) }
                    a[y * C + xx] = level[key]!
                }
            }
        }
        strips.append((s, b0...(b0 + wid), frames, blank))
    }
    for i in 0..<a.count { a[i] = min(1, max(0, a[i] + Float(r.range(-0.012...0.012)))) }
    return Holder(img: GrayImage(width: C, height: L, pixels: a),
                  strips: strips.map { (film: $0.0, band: $0.1, frames: $0.2, blank: $0.3) }, emptySlots: empties)
}

var rHolder = Rng(s: 2026_12_23)
var holdersOK = 0, holdersTotal = 0
for i in 0..<40 {
    var h = makeHolder(&rHolder, ppmm: ppmm)
    // in negative mode the driver inverts the preview: the holder comes out light, the film base dark
    if i % 4 == 3 { h.img.pixels = h.img.pixels.map { 1 - $0 } }
    let found = FrameDetection.detect(h.img, pixelsPerMM: ppmm, crop: .bordered).filter(\.hasContent)
    let px = 1.0 / ppmm
    var ok = true, why = ""
    var expected = 0
    for (si, s) in h.strips.enumerated() {
        for (k, f) in s.frames.enumerated() where !s.blank.contains(k) {
            expected += 1
            let fits = found.filter { r in
                Double(r.rect.minY) / ppmm <= f.start + px && Double(r.rect.maxY) / ppmm >= f.start + f.length - px
                    && Double(r.rect.minX) / ppmm <= s.band.lowerBound + px && Double(r.rect.maxX) / ppmm >= s.band.upperBound - px
                    && Double(r.rect.minX) / ppmm >= s.film.lowerBound - 2 * px && Double(r.rect.maxX) / ppmm <= s.film.upperBound + 2 * px
            }
            if fits.count != 1 { ok = false; why += " strip \(si) picture \(k): \(fits.count) frames hold it;" }
        }
    }
    // nothing in an empty slot, and no more frames than pictures
    for e in h.emptySlots where found.contains(where: { Double($0.rect.midX) / ppmm > e.lowerBound && Double($0.rect.midX) / ppmm < e.upperBound }) {
        ok = false; why += " a frame in the empty slot at \(String(format: "%.0f", e.lowerBound)) mm;"
    }
    if found.count != expected { ok = false; why += " \(found.count) frames with a picture for \(expected) pictures;" }
    // numbered strip by strip, left to right, then along
    let order = found.map { [Double($0.strip), Double($0.rect.minY)] }
    if order != order.sorted(by: { $0[0] != $1[0] ? $0[0] < $1[0] : $0[1] < $1[1] }) { ok = false; why += " not in strip order;" }
    holdersTotal += 1
    if ok { holdersOK += 1 } else {
        print("  holder \(i) (\(h.strips.count) strips, \(h.emptySlots.count) empty):\(why)")
        if ProcessInfo.processInfo.environment["CEDARSCAN_DEBUG"] != nil {
            for (si, s) in h.strips.enumerated() {
                print("    strip \(si) film \(String(format: "%.1f-%.1f", s.film.lowerBound, s.film.upperBound)) band \(String(format: "%.1f-%.1f", s.band.lowerBound, s.band.upperBound)) frames \(s.frames.map { String(format: "%.1f+%.1f", $0.start, $0.length) })")
            }
            let all = FrameDetection.detect(h.img, pixelsPerMM: ppmm, crop: .bordered)
            for f in all { print("    found strip \(f.strip) x \(String(format: "%.1f-%.1f", Double(f.rect.minX) / ppmm, Double(f.rect.maxX) / ppmm)) y \(String(format: "%.1f-%.1f", Double(f.rect.minY) / ppmm, Double(f.rect.maxY) / ppmm)) content \(String(format: "%.2f", f.content))") }
        }
    }
}
check(holdersOK == holdersTotal, "every picture whole, once, on \(holdersOK) of \(holdersTotal) holders with 2–4 strips")

// A real preview: a 35 mm colour negative in the V100's holder, 300 ppi (fixtures/, 21-dec). Frame 2's picture,
// measured on the preview (the gaps on either side, the film's edge against the holder, the clear rebate), is rows
// 575–1005 and columns 59–349; the nominal 36 × 24 mm cut 1.4 mm off one end and 1.6 mm off one side.
let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("fixtures/v100_strip_preview_300ppi.png")
if let src = CGImageSourceCreateWithURL(fixture as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
   let g = GrayImage(cgImage: cg) {
    let picture = CGRect(x: 59, y: 575, width: 349 - 59, height: 1005 - 575)
    let realPPMM = 299.896 / 25.4
    let bordered = FrameDetection.detect(g, pixelsPerMM: realPPMM, crop: .bordered).filter(\.hasContent)
    let tight = FrameDetection.detect(g, pixelsPerMM: realPPMM, crop: .tight).filter(\.hasContent)
    check(bordered.count == 6 && bordered.contains { $0.rect.insetBy(dx: -1, dy: -1).contains(picture) },
          "real strip: a bordered frame holds frame 2's whole picture (\(bordered.map(\.rect)))")
    check(!tight.contains { $0.rect.contains(picture) }, "real strip: the nominal 36 × 24 mm cuts frame 2 (the defect)")
} else {
    check(false, "fixture not readable: \(fixture.path)")
}

// MARK: - Positive view of a negative frame

/// A negative made from a known positive scene: density proportional to the scene's brightness (a negative's highlights
/// are dense), over an orange base: v = base · 10^(−k·scene). k = 0.8 puts the densest areas at 0.76 over the base, as
/// on the real strip of 21-dec (99th percentile of frame 2: 0.52–0.75 in raw and in colour-negative previews; 1.6, the
/// first value tried, doubled it and left the blue channel 2–3 levels of 8 bits).
func negativeOf(scene: [SIMD3<Float>], width: Int, height: Int, base: SIMD3<Float>, k: Float = 0.8) -> RGBAImage {
    var b = [UInt8](repeating: 255, count: width * height * 4)
    for (i, s) in scene.enumerated() {
        for c in 0..<3 { b[i * 4 + c] = UInt8(max(0, min(255, (base[c] * powf(10, -k * s[c]) * 255).rounded()))) }
    }
    return RGBAImage(width: width, height: height, bytes: b)
}

func correlation(_ x: [Float], _ y: [Float]) -> Float {
    let n = Float(x.count), mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
    var sxy: Float = 0, sxx: Float = 0, syy: Float = 0
    for i in x.indices { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx); syy += (y[i] - my) * (y[i] - my) }
    return sxy / max((sxx * syy).squareRoot(), 1e-9)
}

var rp = Rng(s: 2026_12_25)
var positivesOK = 0
for i in 0..<20 {
    let w = 120, h = 80
    let base = SIMD3<Float>(Float(rp.range(0.75...0.95)), Float(rp.range(0.45...0.65)), Float(rp.range(0.25...0.45)))
    let neutral = i % 4 == 0
    var scene = [SIMD3<Float>](repeating: .zero, count: w * h)
    let block = 6
    var level = [Int: SIMD3<Float>]()
    for y in 0..<h {
        for x in 0..<w {
            let key = (y / block) * 1000 + x / block
            if level[key] == nil {
                let g = Float(rp.range(0.05...0.95))
                level[key] = neutral ? SIMD3(g, g, g) : SIMD3(g, Float(rp.range(0.05...0.95)), Float(rp.range(0.05...0.95)))
            }
            scene[y * w + x] = level[key]!
        }
    }
    let neg = negativeOf(scene: scene, width: w, height: h, base: base)
    let pos = PositivePreview.positive(neg, base: base)
    var ok = true
    for c in 0..<3 {
        let got = (0..<(w * h)).map { Float(pos.bytes[$0 * 4 + c]) / 255 }
        let r = correlation(got, scene.map { $0[c] })
        if r < 0.98 { ok = false; print("  positive \(i) channel \(c): correlation \(r) with the scene") }
    }
    if neutral {
        // a grey scene comes out grey: the orange mask is gone
        let worst = (0..<(w * h)).map { j -> Int in
            let r = Int(pos.bytes[j * 4]), g = Int(pos.bytes[j * 4 + 1]), b = Int(pos.bytes[j * 4 + 2])
            return max(abs(r - g), abs(g - b), abs(r - b))
        }.sorted()[w * h * 99 / 100]
        if worst > 12 { ok = false; print("  positive \(i): a grey scene is not grey (99th percentile channel spread \(worst)/255)") }
    }
    if ok { positivesOK += 1 }
}
check(positivesOK == 20, "a negative's positive follows the scene, and grey stays grey, on \(positivesOK) of 20")

// the first frame's crop, with its border, reaches past the end of the strip into the holder (real strip of 21-dec: 15
// rows of 469, luminance 0.007–0.018, flat). Measured as density the holder is the densest thing in the crop, and it
// took the top of the stretch: the frame came out dark under a band of bright noise.
do {
    var rh = Rng(s: 4)
    var holderOK = 0
    for i in 0..<10 {
        let w = 100, h = 150, band = 6 + i % 4 * 3
        let base = SIMD3<Float>(0.6, 0.33, 0.22)
        var scene = [SIMD3<Float>](repeating: .zero, count: w * h)
        for k in scene.indices { let g = Float(rh.range(0.05...0.95)); scene[k] = SIMD3(g, Float(rh.range(0.05...0.95)), g) }
        var img = negativeOf(scene: scene, width: w, height: h, base: base)
        let top = i % 2 == 0
        for y in 0..<band {
            let row = top ? y : h - 1 - y
            for x in 0..<w { for c in 0..<3 { img.bytes[(row * w + x) * 4 + c] = UInt8(rh.range(1...5)) } }
        }
        let pos = PositivePreview.positive(img, base: base)
        let filmRows = top ? band..<h : 0..<(h - band)
        var top99: [Float] = [], holder: [Float] = []
        for y in 0..<h {
            let inFilm = filmRows.contains(y)
            for x in 0..<w {
                let v = Float(pos.bytes[(y * w + x) * 4 + 1])
                if inFilm { top99.append(v) } else { holder.append(v) }
            }
        }
        top99.sort()
        let filmTop = top99[top99.count * 99 / 100], holderMean = holder.reduce(0, +) / Float(holder.count)
        if filmTop >= 240 && holderMean < 16 { holderOK += 1 } else {
            print("  holder \(i): film 99th percentile \(filmTop)/255, holder mean \(holderMean)/255")
        }
    }
    check(holderOK == 10, "a holder band in the crop is left out of the stretch and shown black, on \(holderOK) of 10")
}

// the same on a real strip in colour (raw preview of 21-dec, fixtures/): frame 1's crop holds 15 rows of holder
// (preview rows 108–122, measured), and with them in the stretch each channel's 99th percentile on the film was 49–75
// and the holder rows came out at 163 on average; with them out, 209–227 and 0. The thresholds sit in that gap.
let colourFixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("fixtures/v100_strip_preview_raw_colour_300ppi.png")
if let src = CGImageSourceCreateWithURL(colourFixture as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
   let g = GrayImage(cgImage: cg), let rgba = RGBAImage(cgImage: cg) {
    let frames = FrameDetection.detect(g, pixelsPerMM: 299.896 / 25.4, crop: .bordered)
    let first = frames.first?.rect ?? .zero
    check(frames.count == 6 && abs(first.minY - 108) <= 1 && abs(first.minX - 59) <= 1,
          "real colour strip: 6 frames, the first from row 108 (\(first))")
    let pos = PositivePreview.frame(rgba, rect: first, base: PositivePreview.filmBase(rgba), look: .colourPositive, rotation: .none)
    let holderRows = 123 - Int(first.minY)
    var tops: [Int] = [], holderSum = 0, holderN = 0
    for c in 0..<3 {
        var v: [Int] = []
        for y in 0..<pos.height {
            for x in 0..<pos.width {
                let b = Int(pos.bytes[(y * pos.width + x) * 4 + c])
                if y < holderRows { holderSum += b; holderN += 1 } else { v.append(b) }
            }
        }
        v.sort()
        tops.append(v.isEmpty ? 0 : v[v.count * 99 / 100])
    }
    let holderMean = holderN > 0 ? holderSum / holderN : 255
    check(tops.allSatisfy { $0 >= 140 } && holderMean < 40,
          "real colour strip, frame 1: the holder band is out of the stretch (99th percentiles \(tops), holder rows \(holderMean))")
} else {
    check(false, "fixture not readable: \(colourFixture.path)")
}

// the film base, measured on a strip: the holder (black), open light (white), gaps of clear film, frames
do {
    let w = 60, h = 400
    let base = SIMD3<Float>(0.86, 0.55, 0.34)
    var scene = [SIMD3<Float>](repeating: SIMD3(0, 0, 0), count: w * h)
    var rb = Rng(s: 7)
    for y in 0..<h { for x in 0..<w { let g = Float(rb.range(0.1...0.95)); scene[y * w + x] = SIMD3(g, g, g) } }
    var img = negativeOf(scene: scene, width: w, height: h, base: base)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            let gap = y % 100 < 8, holder = x < 6 || x >= w - 6, open = y >= h - 20
            if gap { for c in 0..<3 { img.bytes[i + c] = UInt8((base[c] * 255).rounded()) } }
            if holder { for c in 0..<3 { img.bytes[i + c] = 4 } }
            if open { for c in 0..<3 { img.bytes[i + c] = 255 } }
        }
    }
    let got = PositivePreview.filmBase(img)
    check(got.map { abs($0.x - base.x) < 0.03 && abs($0.y - base.y) < 0.03 && abs($0.z - base.z) < 0.03 } == true,
          "the film base is read from the gaps, past the holder and the open light: \(String(describing: got))")
    let holderOnly = RGBAImage(width: 20, height: 20, bytes: [UInt8](repeating: 4, count: 20 * 20 * 4))
    check(PositivePreview.filmBase(holderOnly) == nil, "no film, no base")
}

// crops and turns
do {
    let w = 5, h = 3
    let img = RGBAImage(width: w, height: h, bytes: (0..<(w * h)).flatMap { i -> [UInt8] in [UInt8(i), 0, 0, 255] })
    let c = img.cropped(to: CGRect(x: 1, y: 1, width: 3, height: 2))
    check(c.width == 3 && c.height == 2 && c.bytes[0] == 6 && c.bytes[(1 * 3 + 2) * 4] == 13, "a crop takes the pixels inside")
    let r = img.rotated(.right)
    // clockwise: the top-left pixel goes to the top-right
    check(r.width == 3 && r.height == 5 && r.bytes[(0 * 3 + 2) * 4] == 0 && r.bytes[(4 * 3 + 2) * 4] == 4, "turned right is clockwise")
    check(img.rotated(.right).rotated(.left) == img && img.rotated(.upsideDown).rotated(.upsideDown) == img
          && img.rotated(.none) == img, "turns undo each other")
    check(PositivePreview.Look.default(for: .colorNegative) == .colourPositive && PositivePreview.Look.default(for: .bwNegative) == .grayPositive
          && PositivePreview.Look.default(for: .positiveFilm) == .asScanned, "negatives are shown positive, slides as they are")
}

// moving along the strip
check(FrameFocus.step(from: nil, count: 6, by: 1) == 0 && FrameFocus.step(from: nil, count: 6, by: -1) == 5,
      "from no frame, next is the first and previous the last")
check(FrameFocus.step(from: 2, count: 6, by: 1) == 3 && FrameFocus.step(from: 2, count: 6, by: -1) == 1, "next and previous")
check(FrameFocus.step(from: 5, count: 6, by: 1) == 5 && FrameFocus.step(from: 0, count: 6, by: -1) == 0, "the ends stay on the strip")
check(FrameFocus.step(from: nil, count: 0, by: 1) == nil, "no frames, nothing to show")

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

// MARK: - Turning the scanned files

// a 3×2 image with one byte per pixel, turned a quarter clockwise, by hand:
//   a b c        d a
//   d e f   →    e b
//                f c
let abc = PixelBuffer(width: 3, height: 2, bytesPerPixel: 1, bytes: Array("abcdef".utf8))
check(abc.rotated(quarterTurns: 1) == PixelBuffer(width: 2, height: 3, bytesPerPixel: 1, bytes: Array("daebfc".utf8)),
      "a quarter turn clockwise puts the bottom-left pixel at the top-left")
check(abc.rotated(quarterTurns: 2).bytes == Array("fedcba".utf8), "half a turn reverses the pixels")
check(abc.rotated(quarterTurns: 3) == PixelBuffer(width: 2, height: 3, bytesPerPixel: 1, bytes: Array("cfbead".utf8)),
      "a quarter turn counter-clockwise puts the top-right pixel at the top-left")
var tr = Rng(s: 23)
for _ in 0..<200 {
    let (w, h, bpp) = (tr.int(1...17), tr.int(1...17), [1, 2, 3, 4, 6, 8][tr.int(0...5)])
    let p = PixelBuffer(width: w, height: h, bytesPerPixel: bpp, bytes: (0..<(w * h * bpp)).map { _ in UInt8(tr.int(0...255)) })
    let q = tr.int(-5...9)
    check(p.rotated(quarterTurns: q).rotated(quarterTurns: -q) == p, "a turn and its opposite give the image back")
    check(p.rotated(quarterTurns: 1).rotated(quarterTurns: 1) == p.rotated(quarterTurns: 2), "two quarter turns are half a turn")
    if bpp == 4 {
        let r = RGBAImage(width: w, height: h, bytes: p.bytes).rotatedCCW()
        check(p.rotated(quarterTurns: 3).bytes == r.bytes, "the file turn and the preview turn agree (counter-clockwise)")
    }
}
check(Rotation.allCases.map(\.exifOrientation) == [1, 8, 6, 3], "orientation tags: none 1, left 8, right 6, 180° 3")

/// The image's pixels, rows packed (no padding).
func packedPixels(_ img: CGImage) -> [UInt8] {
    let data = img.dataProvider!.data! as Data
    let rowBytes = img.width * img.bitsPerPixel / 8
    var out: [UInt8] = []
    for y in 0..<img.height { out += data[(y * img.bytesPerRow)..<(y * img.bytesPerRow + rowBytes)] }
    return out
}
func readImage(_ url: URL) -> (CGImage, [CFString: Any])? {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
        return nil
    }
    return (i, (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]) ?? [:])
}
for (name, uti, bits, channels, space) in [
    ("rgb16.tiff", "public.tiff", 16, 3, CGColorSpace(name: CGColorSpace.sRGB)!),
    ("gray8.png", "public.png", 8, 1, CGColorSpaceCreateDeviceGray()),
] {
    let (w, h) = (13, 29)
    let bpp = bits / 8 * channels
    var fr = Rng(s: UInt64(bits * 31 + channels))
    let bytes = (0..<(w * h * bpp)).map { _ in UInt8(fr.int(0...255)) }
    let info: UInt32 = bits == 16 ? CGBitmapInfo.byteOrder16Big.rawValue : 0
    let img = CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * channels, bytesPerRow: w * bpp,
                      space: space, bitmapInfo: CGBitmapInfo(rawValue: info | CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                      intent: .defaultIntent)!
    let url = tmp.appendingPathComponent(name)
    let d = CGImageDestinationCreateWithURL(url as CFURL, uti as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, [kCGImagePropertyDPIWidth: 600, kCGImagePropertyDPIHeight: 300] as CFDictionary)
    check(CGImageDestinationFinalize(d), "\(name): written")
    let before = try! Data(contentsOf: url)
    try? FileRotation.rotate(url, .none)
    check(try! Data(contentsOf: url) == before, "\(name): no rotation leaves the file as it was")
    guard let (orig, _) = readImage(url) else { check(false, "\(name): readable"); continue }
    let origPx = packedPixels(orig)
    do { try FileRotation.rotate(url, .right) } catch { check(false, "\(name): turned right (\(error))") }
    guard let (r, props) = readImage(url) else { check(false, "\(name): readable after turning"); continue }
    check(r.width == h && r.height == w && r.bitsPerComponent == bits && r.bitsPerPixel == bits * channels,
          "\(name): turned right keeps the format and swaps the sides (\(r.width)×\(r.height), \(r.bitsPerPixel) bits)")
    check(packedPixels(r) == PixelBuffer(width: w, height: h, bytesPerPixel: bpp, bytes: origPx).rotated(quarterTurns: 1).bytes,
          "\(name): every pixel lands where a clockwise turn puts it")
    check((props[kCGImagePropertyDPIWidth] as? Double).map { Int($0.rounded()) } == 300
          && (props[kCGImagePropertyDPIHeight] as? Double).map { Int($0.rounded()) } == 600,
          "\(name): the resolution turns with the image (\(props[kCGImagePropertyDPIWidth] ?? "?")×\(props[kCGImagePropertyDPIHeight] ?? "?"))")
    check((props[kCGImagePropertyOrientation] as? Int ?? 1) == 1, "\(name): no orientation tag left to turn it twice")
    try? FileRotation.rotate(url, .left)
    check(readImage(url).map { packedPixels($0.0) } == origPx, "\(name): right then left gives the scan back")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path).filter { $0.hasSuffix(".turning") }) ?? []
    check(leftovers.isEmpty, "\(name): no temporary file left behind \(leftovers)")
}

// settings saved before the rotation existed still load
let old = #"{"source":"colorNegative","imageType":"color48","resolution":2400,"format":"tiff","prefix":"roll","startNumber":7,"corrections":{"unsharpMask":1,"descreening":0,"backlightCorrection":0,"dustRemoval":2,"colorRestoration":false}}"#
let oldS = try? JSONDecoder().decode(ScanSettings.self, from: Data(old.utf8))
check(oldS?.rotation == Rotation.none && oldS?.prefix == "roll" && oldS?.startNumber == 7 && oldS?.corrections.dustRemoval == 2,
      "settings saved by 0.1 load, with no rotation")
var newS = ScanSettings(source: .rawFilm)
newS.rotation = .left
newS.corrections.unsharpMask = 3
check((try? JSONDecoder().decode(ScanSettings.self, from: JSONEncoder().encode(newS))) == newS, "settings survive saving")

// the resolution picker offers a ladder that makes sense for the original, not every value the driver accepts: the
// V100's driver reports 19 resolutions for each unit (measured on 21-dec-2026), among them 72, 96, 266, 350 or 720,
// which a person scanning film has no use for. Before 0.4.0 this check asked for the driver's whole list, the fix for a picker that showed only one.
let v100Resolutions = [50, 72, 96, 150, 200, 240, 266, 300, 350, 360, 400, 600, 720, 800, 1200, 1600, 2400, 3200, 4800]
let choices = ScanSettings.resolutionChoices(supported: v100Resolutions, preferred: [], current: 2400, optical: 3200, film: true)
check(choices == [300, 600, 1200, 2400, 3200, 4800, 6400, 9600, 12800],
      "film on the V100: 300 to its optical 3200 ppi, doubling, then 4800–12800: \(choices)")
// the window, after a preview: the driver then lists every resolution from 50 to 9600, one by one (the
// picker stepped 50, 51, 52…, 21-dec)
let afterPreview = ScanSettings.resolutionChoices(supported: Array(50...9600), preferred: [], current: 2400, optical: 3200, film: true)
check(afterPreview == [300, 600, 1200, 2400, 3200, 4800, 6400, 9600, 12800],
      "with the driver's every-value list the picker still offers the ladder: \(afterPreview.count) values")
let onGlass = ScanSettings.resolutionChoices(supported: v100Resolutions, preferred: [], current: 300, optical: 3200, film: false)
check(onGlass == [150, 300, 600, 1200, 2400, 3200, 4800, 6400, 9600, 12800], "prints and documents start at 150 ppi: \(onGlass)")
check(ScanSettings.resolutionChoices(supported: [], preferred: [], current: 2400, optical: nil, film: true).contains(3200),
      "before connecting the picker still offers 3200 ppi")
let odd = ScanSettings.resolutionChoices(supported: v100Resolutions, preferred: [], current: 1000, optical: 3200, film: true)
check(odd.contains(1000) && odd == odd.sorted(), "a saved resolution the driver does not list still shows, in order: \(odd)")
let kept = ScanSettings.resolutionChoices(supported: v100Resolutions, preferred: [], current: 720, optical: 3200, film: true)
check(kept.contains(720) && kept.count == 10, "a saved resolution off the ladder still shows: \(kept)")
check(ScanSettings.resolutionChoices(supported: [300, 600], preferred: [600], current: 300, optical: nil, film: true) == [300, 600],
      "the supported list wins over a shorter preferred one")
check(ScanSettings.resolutionChoices(supported: [100, 500, 1000], preferred: [], current: 500, optical: nil, film: true) == [100, 500, 1000],
      "a driver with nothing on the ladder: its own list")
// what each step says in the picker, in each language
do {
    let domain = tmp.appendingPathComponent("labels").path, d = UserDefaults(suiteName: domain)!
    d.set("en", forKey: Tx.languageKey)
    check(Tx.resolutionLabel(2400, film: true, interpolated: false, in: d) == "2400 ppi — 7.7 MP (35 mm)"
          && Tx.resolutionLabel(12800, film: true, interpolated: true, in: d) == "12800 ppi — 219 MP (35 mm), interpolated"
          && Tx.resolutionLabel(300, film: false, interpolated: false, in: d) == "300 ppi",
          "resolution labels in English: \(Tx.resolutionLabel(12800, film: true, interpolated: true, in: d)) | \(Tx.resolutionLabel(300, film: false, interpolated: false, in: d))")
    d.set("es", forKey: Tx.languageKey)
    check(Tx.resolutionLabel(2400, film: true, interpolated: false, in: d) == "2400 ppp — 7,7 MP (35 mm)"
          && Tx.resolutionLabel(4800, film: true, interpolated: true, in: d) == "4800 ppp — 31 MP (35 mm), interpolada",
          "resolution labels in Spanish: \(Tx.resolutionLabel(2400, film: true, interpolated: false, in: d))")
    d.removePersistentDomain(forName: domain)
}
// what each step gives on a 35 mm frame (36 × 24 mm)
check(abs(ScanSettings.megapixels35mm(2400) - 7.71) < 0.01 && abs(ScanSettings.megapixels35mm(3200) - 13.71) < 0.01,
      "2400 ppi is 7.7 MP and 3200 ppi 13.7 MP on 35 mm")

// above the optical 3200 ppi, Epson Scan's 6400, 9600 and 12800 ppi: scanned at 3200 and enlarged ×2, ×3, ×4
check(Upsampling.factor(resolution: 6400, supported: v100Resolutions, optical: 3200) == 2
      && Upsampling.factor(resolution: 9600, supported: v100Resolutions, optical: 3200) == 3
      && Upsampling.factor(resolution: 12800, supported: v100Resolutions, optical: 3200) == 4, "6400, 9600 and 12800 ppi enlarge a 3200 scan")
check(Upsampling.factor(resolution: 4800, supported: v100Resolutions, optical: 3200) == nil, "4800 ppi is the driver's own")
check(Upsampling.factor(resolution: 6400, supported: [300, 600, 1200], optical: 3200) == nil, "no enlargement without 3200 ppi to start from")
let withUp = ScanSettings.resolutionChoices(supported: v100Resolutions, preferred: [], current: 2400, optical: 3200, film: true)
check(withUp.suffix(4) == [4800, 6400, 9600, 12800], "the picker offers up to 12800 ppi: \(withUp.suffix(5))")
var s12800 = ScanSettings(source: .rawFilm)
s12800.resolution = 12800
check(s12800.problem(supportedResolutions: v100Resolutions, optical: 3200) == nil, "12800 ppi is a valid setting on the V100")
var bw12800 = ScanSettings(source: .flatbed)
bw12800.imageType = .blackAndWhite
bw12800.resolution = 12800
check(bw12800.problem(supportedResolutions: v100Resolutions, optical: 3200) != nil, "black & white (1 bit) is not enlarged")

// every scanner Epson's ICA driver lists, not only the V100 (scripts/epson_models.py, from ICA Scanner Driver 5.8.23)
check(EpsonModels.all.count == 226 && Set(EpsonModels.all.map(\.productID)).count == 226,
      "226 Epson models, each USB id once: \(EpsonModels.all.count)")
check(EpsonModels.all.filter(\.film).count == 48, "48 of them with a film unit")
check(EpsonModels.model(productID: 0x012D).map { $0.film && $0.opticalResolution == 3200 && $0.name == "Perfection V100" } == true,
      "the V100: film unit, optical 3200 ppi")
check(EpsonModels.model(productID: 0x013A).map { $0.film && $0.name == "Perfection V600" } == true, "the V600 is in the list")
check(EpsonModels.model(productID: 0x9999) == nil, "an unknown id is not a model")

// enlargement starts from the model's optical resolution when known, else from the driver's highest; ×2 to ×4 only
// what the V100's driver lists while scanning (measured): every resolution from 50 to 9600, so 6400 and 9600 are its own
// and only 12800 is enlarged, ×4 from the optical 3200
let v100Scanning = Array(50...9600)
check(Upsampling.factor(resolution: 6400, supported: v100Scanning, optical: 3200) == nil
      && Upsampling.factor(resolution: 9600, supported: v100Scanning, optical: 3200) == nil
      && Upsampling.factor(resolution: 12800, supported: v100Scanning, optical: 3200) == 4,
      "while scanning, the V100's driver does 6400 and 9600 itself; 12800 is a 3200 scan ×4")
let v600Like = [50, 300, 600, 1200, 2400, 3200, 4800, 6400]
check(Upsampling.factor(resolution: 12800, supported: v600Like, optical: nil) == 2, "a 6400 ppi scanner: 12800 is a 6400 scan ×2")
check(Upsampling.factor(resolution: 9600, supported: v600Like, optical: nil) == nil, "9600 is not a whole multiple of 6400")
check(Upsampling.factor(resolution: 6400, supported: v600Like, optical: nil) == nil, "6400 is that driver's own")
check(Upsampling.factor(resolution: 12800, supported: [300, 600, 1200], optical: nil) == nil, "no ×10 enlargement of a 1200 ppi scan")
check(Upsampling.factor(resolution: 9600, supported: [300, 2400, 4800], optical: nil) == 2, "a 4800 ppi driver, optical unknown: 9600 is ×2")
check(Upsampling.factor(resolution: 12800, supported: [300, 2400, 4800], optical: nil) == nil, "12800 is not a whole multiple of 4800")
check(Upsampling.factor(resolution: 6400, supported: [300, 800], optical: nil) == nil, "never more than ×4 (6400 from 800 would be ×8)")
let v600Choices = ScanSettings.resolutionChoices(supported: v600Like, preferred: [], current: 2400, optical: nil, film: true)
check(v600Choices.suffix(2) == [6400, 12800], "a 6400 ppi scanner is offered 12800 enlarged, not 9600: \(v600Choices.suffix(3))")
check(ScanSettings.isInterpolated(4800, supported: v100Resolutions, optical: 3200)
      && !ScanSettings.isInterpolated(3200, supported: v100Resolutions, optical: 3200)
      && ScanSettings.isInterpolated(6400, supported: v100Resolutions, optical: 3200), "the V100: above 3200 ppi is interpolated")
check(!ScanSettings.isInterpolated(6400, supported: v600Like, optical: nil)
      && ScanSettings.isInterpolated(12800, supported: v600Like, optical: nil),
      "optical unknown: only what CedarScan enlarges is marked interpolated")

// messages for any scanner, not the V100's
check(Scanner.driverPage(productID: 0x012D).contains("V100") && Scanner.driverPage(productID: 0x013A) == "https://epson.com/Support/sl/s"
      && Scanner.driverPage(productID: nil) == "https://epson.com/Support/sl/s", "the driver page: the V100's, else Epson's support home")
let busy = ScanError.session("Error Domain=com.apple.ImageCaptureCore Code=-21345 \"Failed to open a connection to the device\"").description
check(busy.contains("Another app may be using the scanner") && busy.contains("switch the scanner off and on"),
      "a scanner in use by another program says so: \(busy)")
// -47 (4294967249 as ImageCaptureCore prints it): measured on 21-dec right after a scan was stopped with SIGTERM: the
// driver goes on to the end of its pass and the scanner is free again 2–4 minutes later, without switching it off
let finishing = "Error Domain=com.apple.imagecapture Code=4294967249 \"(null)\""
check(ScanError.finishingScan(finishing) && ScanError.finishingScan("Code=-47") && !ScanError.finishingScan("Code=-21345"),
      "a busy scanner (-47) is told apart from one held by another program")
check(ScanError.session(finishing).description.contains("try again in a few minutes"),
      "a scanner busy finishing a stopped scan says to wait: \(ScanError.session(finishing).description)")
for key in Tx.en.keys.sorted() where key != "about.what" {
    check(!(Tx.en[key] ?? "").contains("V100") && !(Tx.es[key] ?? "").contains("V100"), "\(key) does not name the V100")
}

// the preview is always at a low resolution of its own: Epson's driver offers its last resolution as the preview's
// (`defXYResolutionKey` in its preferences, 6400 on 21-dec), and a whole-strip preview at 6400 ppi never ended
check(Scanner.previewResolution(supported: v100Resolutions, driverDefault: 6400) == 300, "the V100 previews at 300 ppi, not the driver's 6400")
check(Scanner.previewResolution(supported: v100Resolutions, driverDefault: 300) == 300, "and at 300 when the driver says 300")
check(Scanner.previewResolution(supported: [50, 72, 96, 150, 400, 800], driverDefault: 800) == 150, "the closest below 300 the driver offers")
check(Scanner.previewResolution(supported: [600, 1200], driverDefault: 1200) == 600, "the lowest when none is 300 or below")
check(Scanner.previewResolution(supported: [], driverDefault: 6400) == 300, "300 when the driver lists none")

/// A small 16-bit RGB TIFF at 3200 ppi: a horizontal ramp in red, constant green, blue by row.
func enlargeFixture(_ url: URL, gray8: Bool) {
    let (w, h) = (8, 6)
    let space = gray8 ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.adobeRGB1998)!
    let bpc = gray8 ? 8 : 16, ch = gray8 ? 1 : 3
    var data = Data(count: w * h * ch * bpc / 8)
    data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
        for y in 0..<h { for x in 0..<w {
            if gray8 { p.storeBytes(of: UInt8(20 + x * 25), toByteOffset: y * w + x, as: UInt8.self) } else {
                let o = (y * w + x) * 6
                p.storeBytes(of: UInt16(1000 + x * 7000).bigEndian, toByteOffset: o, as: UInt16.self)
                p.storeBytes(of: UInt16(30000).bigEndian, toByteOffset: o + 2, as: UInt16.self)
                p.storeBytes(of: UInt16(5000 + y * 9000).bigEndian, toByteOffset: o + 4, as: UInt16.self)
            }
        } }
    }
    let img = CGImage(width: w, height: h, bitsPerComponent: bpc, bitsPerPixel: bpc * ch, bytesPerRow: w * ch * bpc / 8,
                      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false,
                      intent: .defaultIntent)!
    let d = CGImageDestinationCreateWithURL(url as CFURL, (gray8 ? "public.png" : "public.tiff") as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, [kCGImagePropertyDPIWidth: 3200, kCGImagePropertyDPIHeight: 3200] as CFDictionary)
    _ = CGImageDestinationFinalize(d)
}
/// The pixels of an image file as host-order numbers per channel, row by row.
func samples(_ url: URL) -> (CGImage, [Int], [CFString: Any])? {
    guard let (img, props) = readImage(url), let data = img.dataProvider?.data as Data? else { return nil }
    let bpc = img.bitsPerComponent, ch = img.bitsPerPixel / bpc
    let little = img.bitmapInfo.contains(.byteOrder16Little)
    var v: [Int] = []
    data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
        for y in 0..<img.height { for i in 0..<(img.width * ch) {
            let o = y * img.bytesPerRow + i * bpc / 8
            if bpc == 8 { v.append(Int(p[o])) } else {
                let raw = p.loadUnaligned(fromByteOffset: o, as: UInt16.self)
                v.append(Int(little ? UInt16(littleEndian: raw) : UInt16(bigEndian: raw)))
            }
        } }
    }
    return (img, v, props)
}
let upDir = tmp.appendingPathComponent("up")
try? FileManager.default.createDirectory(at: upDir, withIntermediateDirectories: true)
for (name, gray8, factor, ppi) in [("rgb16.tiff", false, 2, 6400), ("gray8.png", true, 4, 12800)] {
    let url = upDir.appendingPathComponent(name)
    enlargeFixture(url, gray8: gray8)
    let before = samples(url)
    do { try Upsampling.enlarge(url, factor: factor, ppi: ppi) } catch { check(false, "\(name): enlarge threw \(error)") }
    guard let (img, v, props) = samples(url), let (img0, v0, _) = before else { check(false, "\(name): unreadable"); continue }
    let ch = img.bitsPerPixel / img.bitsPerComponent
    check(img.width == img0.width * factor && img.height == img0.height * factor,
          "\(name): \(img0.width)×\(img0.height) becomes \(img.width)×\(img.height) (×\(factor))")
    check(img.bitsPerComponent == img0.bitsPerComponent && ch == img0.bitsPerPixel / img0.bitsPerComponent,
          "\(name): same bit depth and channels (\(img.bitsPerComponent) bits, \(ch) channels)")
    check((props[kCGImagePropertyDPIWidth] as? Double).map(Int.init) == ppi
          && (props[kCGImagePropertyDPIHeight] as? Double).map(Int.init) == ppi,
          "\(name): the file says \(ppi) ppi: \(props[kCGImagePropertyDPIWidth] ?? "-")")
    check(img.colorSpace?.name == img0.colorSpace?.name, "\(name): colour profile kept (\(img.colorSpace?.name as String? ?? "-"))")
    // each channel's mean stays (Lanczos keeps the average), a constant channel stays exactly constant, and the ramp
    // keeps rising from left to right along a row
    for c in 0..<ch {
        let a = stride(from: c, to: v0.count, by: ch).map { v0[$0] }, b = stride(from: c, to: v.count, by: ch).map { v[$0] }
        let ma = Double(a.reduce(0, +)) / Double(a.count), mb = Double(b.reduce(0, +)) / Double(b.count)
        check(abs(ma - mb) <= max(1, ma * 0.02), "\(name) channel \(c): mean \(Int(ma)) stays \(Int(mb))")
        if Set(a).count == 1 { check(Set(b) == Set(a), "\(name) channel \(c): a constant stays exactly \(a[0])") }
    }
    let row = img.height / 2, first = (0..<img.width).map { v[(row * img.width + $0) * ch] }
    check(first[img.width - 1] > first[0] + (first.max()! - first.min()!) / 2, "\(name): the ramp still rises: \(first.first!)…\(first.last!)")
    check((try? FileManager.default.contentsOfDirectory(atPath: upDir.path).filter { $0.hasPrefix(".") }) == [],
          "\(name): no temporary file left behind")
}
try? FileManager.default.removeItem(at: upDir)

// the app speaks English unless the person chooses Spanish, whatever the Mac's language
let langDomain = tmp.appendingPathComponent("language").path
if let d = UserDefaults(suiteName: langDomain) {
    check(Tx.language(in: d) == .en && Tx.t("resolution", in: d) == "Resolution",
          "English by default, also on a Mac in Spanish: \(Tx.t("resolution", in: d))")
    d.set("es", forKey: Tx.languageKey)
    check(Tx.language(in: d) == .es && Tx.t("resolution", in: d) == "Resolución", "Spanish when chosen")
    d.set("fr", forKey: Tx.languageKey)
    check(Tx.language(in: d) == .en, "an unknown language falls back to English")
    d.removePersistentDomain(forName: langDomain)
}
check(Set(Tx.en.keys) == Set(Tx.es.keys),
      "every text exists in both languages: only English \(Set(Tx.en.keys).subtracting(Tx.es.keys).sorted()), only Spanish \(Set(Tx.es.keys).subtracting(Tx.en.keys).sorted())")

// MARK: - The scanner open in another program (21-dec: «no scanner» while CedarLabs had it)

// Measured on the V100 (21-dec): with the scanner open in another app or in the command line, Image Capture still offers
// it and opening it fails with -47, the same code as a scanner finishing a stopped scan; the app said only the latter.
do {
    let running: [(bundleID: String?, pid: Int32)] = [("com.apple.Preview", 10), ("com.cedarcreeks.CedarLabs", 11),
        ("io.github.cedarcreeks.CedarScan", 12), ("io.github.cedarcreeks.CedarScan", 13), ("com.apple.Safari", 14),
        (nil, 15), ("com.apple.Preview", 16)]
    let found = ScannerHolders.among(running, ownPID: 12)
    check(found == ["com.apple.Preview", "com.cedarcreeks.CedarLabs", "io.github.cedarcreeks.CedarScan"],
          "the apps that may hold the scanner, once each, in order, without this one: \(found)")
    check(ScannerHolders.among([("io.github.cedarcreeks.CedarScan", 12), ("com.apple.Safari", 14)], ownPID: 12) == [],
          "this CedarScan alone holds nothing")
}
let failDomain = tmp.appendingPathComponent("failure").path
if let d = UserDefaults(suiteName: failDomain) {
    let busy47 = ScanError.session("Error Domain=com.apple.ImageCaptureCore Code=-47 \"(null)\"")
    let busy47u = ScanError.session("Error Domain=com.apple.ImageCaptureCore Code=4294967249 \"(null)\"")
    let busy21345 = ScanError.session("Error Domain=com.apple.ImageCaptureCore Code=-21345 \"(null)\"")
    let v100 = EpsonModels.model(productID: 0x012D)
    d.set("en", forKey: Tx.languageKey)
    var f = AppModel.failure(busy47, holders: ["com.cedarcreeks.CedarLabs"], in: d)
    check(f.message == "The scanner is open in CedarLabs. Close it there, or let it finish, and press Try again."
          && f.phase == .failed(f.message), "-47 with CedarLabs open names CedarLabs: \(f.message)")
    f = AppModel.failure(busy21345, holders: ["com.apple.Image_Capture", "com.apple.Preview"], in: d)
    check(f.message == "The scanner is open in Image Capture or Preview. Close it there, or let it finish, and press Try again.",
          "-21345 with two apps open names both: \(f.message)")
    f = AppModel.failure(busy47u, holders: ["io.github.cedarcreeks.CedarScan"], in: d)
    check(f.message == "The scanner is open in another CedarScan. Close it there, or let it finish, and press Try again.",
          "another CedarScan, also with -47 as an unsigned code: \(f.message)")
    for e in [busy47, busy21345] {
        f = AppModel.failure(e, holders: [], in: d)
        check(f.message == "The scanner is busy: another program has it open, or it is finishing a scan that was stopped "
              + "(it goes on to the end of its pass). Close the other program, or wait a few minutes, and press Try again. "
              + "If it goes on, switch the scanner off and on.", "with no app to name, both causes: \(f.message)")
    }
    f = AppModel.failure(ScanError.hidden(v100), holders: [], in: d)
    check(f.message == "Your Perfection V100 is connected and its driver is installed, but macOS does not offer it: another "
          + "program may have it open. Close it, or switch the scanner off and on, and press Try again.",
          "an Epson on USB with its driver, not offered: \(f.message)")
    f = AppModel.failure(ScanError.notConnected, holders: ["com.apple.Preview"], in: d)
    check(f.phase == .notConnected && f.message == "No scanner. Connect it by USB and switch it on.",
          "nothing on USB is still «no scanner»: \(f.message)")
    f = AppModel.failure(ScanError.lost, holders: [], in: d)
    check(f.phase == .notConnected && f.message == "The scanner was switched off or unplugged. Switch it on and this window will find it again.",
          "gone in the middle: \(f.message)")
    f = AppModel.failure(ScanError.driverMissing(v100), holders: [], in: d)
    check(f.phase == .noDriver, "an Epson without its driver is still «no driver»: \(f.phase)")
    check(AppModel.blockedReason(phase: .ready, hasUnit: true, in: d) == nil, "ready: nothing stops a scan")
    check(AppModel.blockedReason(phase: .busy, hasUnit: true, in: d) == "Wait: a preview or a scan is under way.",
          "busy: a scan does not start in silence: \(AppModel.blockedReason(phase: .busy, hasUnit: true, in: d) ?? "nil")")
    for p in [AppModel.Phase.searching, .notConnected, .noDriver, .failed("x")] {
        check(AppModel.blockedReason(phase: p, hasUnit: false, in: d) == "The scanner is not ready: press Try again.",
              "\(p): a scan does not start in silence: \(AppModel.blockedReason(phase: p, hasUnit: false, in: d) ?? "nil")")
    }
    check(AppModel.blockedReason(phase: .ready, hasUnit: false, in: d) == "The scanner is not ready: press Try again.",
          "ready but no unit chosen: says so")
    d.set("es", forKey: Tx.languageKey)
    f = AppModel.failure(busy47, holders: ["com.apple.Image_Capture", "com.apple.Preview"], in: d)
    check(f.message == "El escáner está abierto en Captura de Imagen o Vista Previa. Ciérralo allí, o deja que termine, y pulsa Reintentar.",
          "en español, con dos: \(f.message)")
    f = AppModel.failure(busy47, holders: ["com.apple.Preview", "io.github.cedarcreeks.CedarScan"], in: d)
    check(f.message == "El escáner está abierto en Vista Previa u otro CedarScan. Ciérralo allí, o deja que termine, y pulsa Reintentar.",
          "«u» ante «otro»: \(f.message)")
    f = AppModel.failure(busy47, holders: ["io.github.cedarcreeks.CedarScan"], in: d)
    check(f.message == "El escáner está abierto en otro CedarScan. Ciérralo allí, o deja que termine, y pulsa Reintentar.",
          "en español, otro CedarScan: \(f.message)")
    f = AppModel.failure(busy47, holders: [], in: d)
    check(f.message == "El escáner está ocupado: lo tiene abierto otro programa, o está terminando un escaneo que se paró "
          + "(sigue hasta el final de su pasada). Cierra el otro programa, o espera unos minutos, y pulsa Reintentar. "
          + "Si sigue, apaga y enciende el escáner.", "en español, sin nadie a quien nombrar: \(f.message)")
    f = AppModel.failure(ScanError.hidden(v100), holders: [], in: d)
    check(f.message == "Tu Perfection V100 está conectado y su driver instalado, pero macOS no lo ofrece: puede que lo tenga "
          + "abierto otro programa. Ciérralo, o apaga y enciende el escáner, y pulsa Reintentar.", "en español, oculto: \(f.message)")
    check(AppModel.blockedReason(phase: .busy, hasUnit: true, in: d) == "Espera: hay una vista previa o un escaneo en curso."
          && AppModel.blockedReason(phase: .notConnected, hasUnit: false, in: d) == "El escáner no está listo: pulsa Reintentar.",
          "en español, por qué no empieza")
    d.removePersistentDomain(forName: failDomain)
}
do {
    let v100 = EpsonModels.model(productID: 0x012D)
    if case .hidden = Scanner.unseen(onUSB: v100, driverInstalled: true) {} else {
        check(false, "an Epson on USB with the driver installed is hidden, not missing its driver: \(Scanner.unseen(onUSB: v100, driverInstalled: true))")
    }
    if case .driverMissing = Scanner.unseen(onUSB: v100, driverInstalled: false) {} else {
        check(false, "an Epson on USB without the driver: its driver is missing")
    }
    // the USB bus as `ioreg` lists it, whatever is plugged in: the search has to see the same devices
    let ioreg = Process(), listed = Pipe()
    ioreg.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
    ioreg.arguments = ["-r", "-c", "IOUSBHostDevice", "-d", "1", "-l"]
    ioreg.standardOutput = listed
    try? ioreg.run()
    let bus = String(decoding: listed.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let ids = { (key: String) in bus.matches(of: try! Regex("\"\(key)\" = ([0-9]+)", as: (Substring, Substring).self)).compactMap { Int($0.output.1) }.sorted() }
    let seen = Scanner.usbDevices()
    check(seen.map(\.vendor).sorted() == ids("idVendor") && seen.map(\.product).sorted() == ids("idProduct"),
          "the USB devices are ioreg's: \(seen) against \(ids("idVendor")), \(ids("idProduct"))")
    let epson = seen.first { $0.vendor == EpsonModels.vendorID && EpsonModels.model(productID: $0.product) != nil }
    check(Scanner.epsonScannerOnUSB() == epson.flatMap { EpsonModels.model(productID: $0.product) }, "and the Epson scanner, if there is one")
    print("USB: \(seen.count) devices, Epson scanner: \(epson.map { "\($0.product)" } ?? "none")")
    if case .notConnected = Scanner.unseen(onUSB: nil, driverInstalled: true) {} else { check(false, "nothing on USB, with driver: not connected") }
    if case .notConnected = Scanner.unseen(onUSB: nil, driverInstalled: false) {} else { check(false, "nothing on USB: not connected") }
    check(Scanner.driverPath == "/Library/Image Capture/Devices/EPSON Scanner.app", "where Epson's driver lives (measured)")
}
MainActor.assumeIsolated {
    // One connection at a time: three ask at once and one runs; once it is over, the next one runs again.
    final class Count { var runs = 0, done = 0 }
    let one = OneAtATime(), n = Count()
    func ask(_ times: Int) {
        for _ in 0..<times {
            Task { @MainActor in
                await one.run { n.runs += 1; try? await Task.sleep(nanoseconds: 50_000_000) }
                n.done += 1
            }
        }
    }
    func wait(_ done: Int) {
        let limit = Date().addingTimeInterval(5)
        while n.done < done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    ask(3); wait(3)
    check(n.runs == 1 && n.done == 3, "three at once: one run and three answers (\(n.runs) runs, \(n.done) answers)")
    ask(1); wait(4)
    check(n.runs == 2 && n.done == 4, "asked again afterwards: it runs again (\(n.runs) runs, \(n.done) answers)")
}

// MARK: - CedarScan's own driver, with a stand-in for its program: it writes down what it is asked and copies a real TIFF
do {
    let dir = tmp.appendingPathComponent("own")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // a 60 × 90 image of 16 bits at 1200 ppi
    let sample = dir.appendingPathComponent("sample.tif")
    let ctx = CGContext(data: nil, width: 60, height: 90, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.5, blue: 0.3, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
    let d = CGImageDestinationCreateWithURL(sample as CFURL, "public.tiff" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImagePropertyDPIWidth: 1200, kCGImagePropertyDPIHeight: 1200] as CFDictionary)
    check(CGImageDestinationFinalize(d), "the sample is written")

    /// `does`: what the stand-in does once it has written its arguments down; `$out` is the file it was asked for.
    func standIn(_ does: String) -> URL {
        let u = dir.appendingPathComponent("cedar-v100-\(UUID().uuidString)")
        try! """
        #!/bin/bash
        echo "$*" >> '\(dir.path)/asked'
        out="${@: -1}"
        \(does)
        """.write(to: u, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return u
    }
    let works = "echo 'progress 0'; echo 'progress 40'; echo 'progress 100'; echo saving; cp '\(sample.path)' \"$out\"; echo \"done 60x90 $out\""
    func asked() -> [String] {
        let s = (try? String(contentsOf: dir.appendingPathComponent("asked"), encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("asked"))
        return s.split(separator: "\n").map(String.init)
    }
    @MainActor final class Box<T> { var r: Result<T, Error>? }
    @MainActor func wait<T>(_ what: String, _ job: @escaping @MainActor () async throws -> T) -> Result<T, Error> {
        let b = Box<T>()
        Task { @MainActor in do { b.r = .success(try await job()) } catch { b.r = .failure(error) } }
        let limit = Date().addingTimeInterval(20)
        while b.r == nil && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return b.r ?? .failure(ScanError.timeout(what))
    }
    func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("scans").path)) ?? []).sorted() }

    MainActor.assumeIsolated {
        let scans = dir.appendingPathComponent("scans")
        var s = ScanSettings(source: .rawFilm)
        s.resolution = 1200
        s.prefix = "own_"
        s.rotation = .left
        let areas = [CGRect(x: 0.5, y: 4.9, width: 2.3, height: 3.5), CGRect(x: 1.302, y: 20, width: 9, height: 9)]
        final class Seen { var steps: [String] = [] }
        let seen = Seen()
        let two = wait("two frames") {
            try await OwnDriver(program: standIn(works)).scan(areas: areas, settings: s, into: scans) { seen.steps.append("\($0)/\($1) \($2)") }
        }
        let a = asked()
        check(a.count == 2 && a[0].hasPrefix("scan --source film --ppi 1200 --type color48 --area 5.0000,49.0000,23.0000,35.0000 --out "),
              "the program is asked in millimetres: \(a)")
        check(a.count == 2 && a[1].contains("--area 13.0200,200.0000,20.0000,44.2845 "), "an area past the edge is cut to the window: \(a)")
        if case .success(let f) = two {
            check(f.map(\.url.lastPathComponent) == ["own_0001.tif", "own_0002.tif"] && files() == ["own_0001.tif", "own_0002.tif"],
                  "named like the others, and nothing else left: \(files())")
            let src = f.first.flatMap { CGImageSourceCreateWithURL($0.url as CFURL, nil) }
            let img = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            check(img?.width == 90 && img?.height == 60 && img?.bitsPerComponent == 16, "turned, and still 16 bits")
        } else { check(false, "two frames: \(two)") }
        check(seen.steps == ["0/2 0.0", "0/2 0.0", "0/2 0.4", "0/2 1.0", "1/2 0.0", "1/2 0.0", "1/2 0.4", "1/2 1.0", "2/2 0.0"],
              "how far it is, as it goes: \(seen.steps)")

        s.source = .positiveFilm; s.format = .jpeg; s.imageType = .color24; s.rotation = .none
        let jpeg = wait("a jpeg") { try await OwnDriver(program: standIn(works)).scan(areas: [areas[0]], settings: s, into: scans) }
        if case .success(let f) = jpeg, let u = f.first?.url, let src = CGImageSourceCreateWithURL(u as CFURL, nil) {
            let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            check(u.lastPathComponent == "own_0003.jpg" && CGImageSourceGetType(src) == "public.jpeg" as CFString, "a real JPEG: \(u.lastPathComponent)")
            check(p?[kCGImagePropertyDPIWidth] as? Double == 1200, "with its resolution: \(String(describing: p?[kCGImagePropertyDPIWidth]))")
        } else { check(false, "a jpeg: \(jpeg)") }
        _ = asked()

        s = ScanSettings(source: .rawFilm)
        s.resolution = 12800
        _ = wait("12800") { try await OwnDriver(program: standIn(works)).scan(areas: [areas[0]], settings: s, into: scans) }
        let big = asked()
        check(big.first?.contains("--ppi 3200 ") == true, "12800 is enlarged from the optical resolution: \(big)")

        let preview = wait("a preview") { try await OwnDriver(program: standIn(works)).preview(ScanSettings(source: .flatbed)) }
        if case .success(let i) = preview { check(i.width == 60, "the preview is the program's image") } else { check(false, "a preview: \(preview)") }
        // like Epson's: the file's values as they are, said to be sRGB (with the file's profile macOS converts them, and the search of
        // frames saw other tones)
        let wide = dir.appendingPathComponent("wide.tif")
        let other = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.adobeRGB1998)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        other.setFillColor(CGColor(colorSpace: other.colorSpace!, components: [0.6, 0.3, 0.15, 1])!); other.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let w8 = CGImageDestinationCreateWithURL(wide as CFURL, "public.tiff" as CFString, 1, nil)!
        CGImageDestinationAddImage(w8, other.makeImage()!, nil)
        check(CGImageDestinationFinalize(w8), "the sample with a profile is written")
        let labelled = wait("a preview with a profile") {
            try await OwnDriver(program: standIn("cp '\(wide.path)' \"$out\"")).preview(ScanSettings(source: .rawFilm))
        }
        if case .success(let i) = labelled {
            let v = RGBAImage(cgImage: i).map { Array($0.bytes[0..<3]) } ?? []
            check(i.colorSpace?.name == CGColorSpace.sRGB && v == [153, 77, 38], "a preview has the file's values, as sRGB: \(v) \(String(describing: i.colorSpace?.name))")
        } else { check(false, "a preview with a profile: \(labelled)") }
        let whole = asked()
        check(whole.first?.hasPrefix("scan --source glass --ppi 100 --type color24 --area 0.0000,0.0000,215.9000,297.1800 ") == true, "of the whole glass: \(whole)")

        // how it fails: what the program says reaches the person, and no file is left
        let before = files()
        s = ScanSettings(source: .rawFilm)
        for (does, wants) in [("echo 'bad area' >&2; exit 2", "Invalid settings: bad area"), ("exit 3", "No scanner found"),
                              ("echo 'lamp' >&2; exit 5", "The scan failed: lamp"), ("echo 'close it' >&2; exit 7", "The scan failed: close it"), ("touch \"$out\"; kill -9 $$", "stopped (signal 9)")] {
            let r = wait(does) { try await OwnDriver(program: standIn(does)).scan(areas: [areas[0]], settings: s, into: scans) }
            if case .failure(let e) = r { check("\(e)".contains(wants), "«\(does)» says «\(wants)»: \(e)") } else { check(false, "«\(does)» fails") }
        }
        let missing = wait("no program") { try await OwnDriver(program: dir.appendingPathComponent("none")).scan(areas: [areas[0]], settings: s, into: scans) }
        if case .failure(let e) = missing { check("\(e)".contains("cannot start"), "without the program it says so: \(e)") } else { check(false, "no program fails") }
        check(files() == before, "a failed scan leaves no file: \(files())")
        _ = asked()

        // cancelling: the program gets SIGTERM, the frames after it are not scanned
        let slow = OwnDriver(program: standIn("trap 'echo cancelled >&2; exit 4' TERM; echo 'progress 1'; for i in $(seq 200); do sleep 0.05; done; cp '\(sample.path)' \"$out\""))
        let t0 = Date()
        let stopped = wait("cancelling") {
            try await slow.scan(areas: areas, settings: s, into: scans) { _, _, f in if f > 0 { slow.cancel() } }
        }
        if case .failure(let e) = stopped { check("\(e)".contains("cancelled"), "cancelled: \(e)") } else { check(false, "a cancelled scan fails") }
        check(Date().timeIntervalSince(t0) < 5 && asked().count == 1 && files() == before, "at once, and nothing more is scanned")

        // the window with it: connect, preview, scan, and back to saying what it cannot do
        let real = ProcessInfo.processInfo.environment["CEDAR_V100"]
        setenv("CEDAR_V100", standIn(works).path, 1)
        let w = AppModel(sources: [.rawFilm, .flatbed, .colorNegative], folder: dir.appendingPathComponent("window"), defaultsPrefix: "own-checks-\(getpid())-")
        w.keepsSettings = false
        w.folder = dir.appendingPathComponent("window")
        w.findOnUSB = { nil }
        _ = wait("nothing on USB") { await w.setOwnDriver(true) }
        check(w.usesOwnDriver && w.phase == .notConnected, "with nothing on USB it says so: \(w.phase)")
        check(w.offersOwnDriver, "while it is in use, the window lets the person go back to Epson's")
        w.findOnUSB = { EpsonModels.all.first { $0.productID != Scanner.v100ProductID } }
        _ = wait("another Epson") { await w.connect() }
        check(w.phase == .notConnected, "nor does it take another Epson for a V100")
        w.findOnUSB = { OwnDriver.model }
        _ = wait("a V100") { await w.connect() }
        check(w.phase == .ready && w.scannerName.contains("V100") && w.unit == OwnDriver.unit(for: .rawFilm), "a V100 on USB: ready")
        _ = asked()
        _ = wait("the glass") { await w.setSource(.flatbed); w.settings.resolution = 300; await w.runPreview(); await w.runScan() }
        let q = asked()
        check(q.count == 2 && q[0].contains("--source glass --ppi 100") && q[1].contains("--source glass --ppi 300 --type color48"), "previewed and scanned with it: \(q)")
        check(w.phase == .ready && w.lastFiles.count == 1 && FileManager.default.fileExists(atPath: w.lastFiles[0].path), "and the file is there: \(w.message)")
        _ = wait("a negative") { await w.setSource(.colorNegative); await w.runPreview() }
        check(asked().isEmpty && w.message == Tx.t("own.inversion") && w.phase == .ready, "a negative to invert is not previewed: \(w.message)")
        _ = wait("ready again") { await w.connect() }
        _ = wait("a negative") { await w.runScan() }
        check(asked().isEmpty && w.message == Tx.t("own.inversion") && w.phase == .ready, "nor scanned: \(w.message)")

        // with Epson's in use, the choice is offered only with a V100 on USB (the connection itself is not judged: it depends on the scanner)
        for (found, offered) in [(OwnDriver.model, true), (EpsonModels.all.first { $0.productID != Scanner.v100ProductID }, false), (nil, false)] {
            let e = AppModel(sources: [.rawFilm], folder: dir.appendingPathComponent("window"), defaultsPrefix: "own-checks-\(getpid())-")
            e.keepsSettings = false
            e.findOnUSB = { found }
            Task { await e.connect() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            check(e.offersOwnDriver == offered, "\(found?.name ?? "nothing") on USB: offered \(e.offersOwnDriver)")
        }

        setenv("CEDAR_V100", standIn("trap 'exit 4' TERM; echo 'progress 1'; for i in $(seq 100); do sleep 0.05; done; cp '\(sample.path)' \"$out\"").path, 1)
        let halted = AppModel(sources: [.flatbed], folder: dir.appendingPathComponent("halted"), defaultsPrefix: "own-checks-\(getpid())-")
        halted.keepsSettings = false
        halted.folder = dir.appendingPathComponent("halted")
        halted.findOnUSB = { OwnDriver.model }
        let t1 = Date()
        _ = wait("cancel in the window") {
            await halted.setOwnDriver(true)
            let scan = Task { await halted.runScan() }
            while (halted.progress ?? 0) == 0 && Date().timeIntervalSince(t1) < 4 { try await Task.sleep(nanoseconds: 10_000_000) }
            halted.cancel()
            await scan.value
        }
        check(halted.phase == .ready && halted.message == Tx.t("cancel") && halted.lastFiles.isEmpty && Date().timeIntervalSince(t1) < 4,
              "cancelled from the window: \(halted.message)")
        _ = asked()
        // too wide for that resolution: the window says what to do, in its language, and not what the program said
        setenv("CEDAR_V100", standIn("echo 'at 1200 ppi an area of 10200 pixels is 13824 columns' >&2; exit 8").path, 1)
        let wideGlass = AppModel(sources: [.flatbed], folder: dir.appendingPathComponent("off"), defaultsPrefix: "own-checks-\(getpid())-")
        wideGlass.keepsSettings = false
        wideGlass.folder = dir.appendingPathComponent("off")
        wideGlass.findOnUSB = { OwnDriver.model }
        _ = wait("too wide") { await wideGlass.setOwnDriver(true); await wideGlass.runScan() }
        check(wideGlass.phase == .ready && wideGlass.message == Tx.t("own.tooWide") && Tx.t("own.tooWide") != "own.tooWide", "too wide: \(wideGlass.message)")

        // the scanner switched off halfway: the window says so, keeps no file, and goes on by itself when it is back (D26)
        setenv("CEDAR_V100", standIn("echo 'progress 1'; sleep 0.3; touch \"$out\"; echo 'the device is gone' >&2; exit 6").path, 1)
        let off = AppModel(sources: [.flatbed], folder: dir.appendingPathComponent("off"), defaultsPrefix: "own-checks-\(getpid())-")
        off.keepsSettings = false
        off.folder = dir.appendingPathComponent("off")
        off.findOnUSB = { OwnDriver.model }
        _ = wait("switched off") {
            await off.setOwnDriver(true)
            let scan = Task { await off.runScan() }
            while (off.progress ?? 0) == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
            off.findOnUSB = { nil }
            await scan.value
        }
        check(off.phase == .notConnected && off.message == Tx.t("lost"), "switched off halfway, it says so: \(off.phase) \(off.message)")
        check(((try? FileManager.default.contentsOfDirectory(atPath: off.folder.path)) ?? []).isEmpty, "and leaves no file")
        off.findOnUSB = { OwnDriver.model }
        off.scanner.onFound?()
        _ = wait("back on") { while off.phase != .ready { try await Task.sleep(nanoseconds: 5_000_000) } }
        check(off.phase == .ready, "switched on again, it is ready without touching anything: \(off.phase)")
        off.scanner.onLost?()
        check(off.phase == .ready, "another scanner gone, with this one on USB: nothing to say: \(off.phase)")
        off.findOnUSB = { nil }
        off.scanner.onLost?()
        check(off.phase == .notConnected && off.message == Tx.t("lost"), "switched off while idle, it says so too: \(off.phase)")
        _ = asked()
        for r in OwnDriver.Refusal.allCases { check(Tx.t("own." + r.rawValue) != "own." + r.rawValue, "the window can say \(r.rawValue)") }
        unsetenv("CEDAR_V100")
        check(AppModel(defaultsPrefix: "own-checks-\(getpid())-").usesOwnDriver == false, "a build without it scans with Epson's")
        if let real { setenv("CEDAR_V100", real, 1) }
    }

    // what it cannot do it refuses, instead of doing something else
    check(OwnDriver.refusal(ScanSettings(source: .rawFilm)) == nil && OwnDriver.refusal(ScanSettings(source: .flatbed)) == nil
          && OwnDriver.refusal(ScanSettings(source: .positiveFilm)) == nil, "raw film, slides and prints are offered")
    check(OwnDriver.refusal(ScanSettings(source: .colorNegative)) == .inversion && OwnDriver.refusal(ScanSettings(source: .bwNegative)) == .inversion,
          "negatives to invert are Epson's")
    var c = ScanSettings(source: .flatbed); c.corrections.dustRemoval = 1
    check(OwnDriver.refusal(c) == .corrections, "and so are the corrections")
    c.corrections = Corrections(); c.imageType = .blackAndWhite
    check(OwnDriver.refusal(c) == .blackAndWhite, "and black & white")
    check(OwnDriver.bundled(environment: ["CEDAR_V100": "/bin/ls"])?.path == "/bin/ls" && OwnDriver.bundled(environment: ["CEDAR_V100": "/none"]) == nil,
          "the program is the one the environment names, if it is there")

    // built only for Apple Silicon, it is not offered on an Intel Mac; the bytes are those of <mach-o/loader.h> and <mach-o/fat.h>
    let arm: [UInt8] = [0x0c, 0, 0, 1], intel: [UInt8] = [0x07, 0, 0, 1], thin: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
    func fat(_ archs: [[UInt8]]) -> Data {
        Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, UInt8(archs.count)] + archs.flatMap { $0.reversed() + [UInt8](repeating: 0, count: 16) })
    }
    for (header, onIntel, what) in [(Data(thin + arm), false, "Apple Silicon only"), (Data(thin + intel), true, "Intel only"), (fat([intel, arm]), true, "both"),
                                    (fat([arm]), false, "Apple Silicon in a fat file"), (Data("#!/bin/bash".utf8), true, "a script")] {
        check(OwnDriver.runs(header: header, appleSilicon: false) == onIntel && OwnDriver.runs(header: header, appleSilicon: true), "a program for \(what)")
    }

    // the real program, when there is one: it takes every area and resolution offered here. It never reaches the scanner:
    // the folder does not exist, and it looks at that first (6); with an area or a resolution it cannot do, it would say 2
    if let real = OwnDriver.bundled() {
        for source in [Source.flatbed, .rawFilm] {
            let u = OwnDriver.unit(for: source)
            for ppi in u.resolutions + [u.previewResolution] {
                // above 600 ppi the scanner takes no more than part of the glass's width
                let area = ppi <= 600 || source.isFilm ? CGRect(origin: .zero, size: u.areaCM) : CGRect(x: 3, y: 4, width: 7, height: 10)
                let p = Process(); p.executableURL = real; p.standardError = FileHandle.nullDevice
                p.arguments = OwnDriver.arguments(source: source, type: .color48, ppi: ppi, areaCM: area, out: URL(fileURLWithPath: "/none/a.tif"))
                try! p.run(); p.waitUntilExit()
                check(p.terminationStatus == 6, "the program takes \(source.rawValue) at \(ppi) ppi (it said \(p.terminationStatus))")
            }
        }
    } else { print("own driver: no cedar-v100 here (set CEDAR_V100), its contract was not checked") }
}

print("CedarScanChecks: \(checks) checks, \(failures) failures")
try? FileManager.default.removeItem(at: tmp)
exit(failures == 0 ? 0 : 1)
