// cedarscan-cli: the scanner from the command line, for scripts and for checking the app's pieces on a real scanner.
//   cedarscan-cli info
//   cedarscan-cli preview --source color-negative --out preview.png       (prints the frames it finds, in JSON)
//   cedarscan-cli detect preview.png [--ppi 300]
//   cedarscan-cli stats FILE                       (size, bits, mean of each channel in the Mac's RGB, 0–1: to compare scans)
//   cedarscan-cli scan --source color-negative --resolution 2400 --type color48 --out ~/Scans [--frames auto|all|1,3]
//                 [--format tiff|jpeg|png] [--prefix roll12_] [--start 1] [--unsharp 0-3] [--dust 0-3]
//                 [--backlight 0-3] [--descreen 0-4] [--color-restoration] [--rotate none|left|right|upsideDown]
//                 [--crop bordered|tight] [--margin-mm 0] [--area x,y,w,h (cm)]
//   preview and scan take --driver own: CedarScan's own driver for the V100 (experimental), if there is one
import AppKit
import Foundation
import CedarScanKit

let sources: [String: Source] = [
    "flatbed": .flatbed, "positive": .positiveFilm, "color-negative": .colorNegative, "bw-negative": .bwNegative,
    "raw-film": .rawFilm,
]
let usage = """
    usage: cedarscan-cli info | preview --source S --out FILE.png | detect FILE.png [--ppi N] | stats FILE |
           postprocess FILE [--enlarge 2-4 --ppi N] [--rotate R]   (in place, as after a scan; prints the seconds)
           scan --source S --out DIR [--resolution N] [--type color48|color24|gray16|gray8|blackAndWhite] [--frames auto|all|1,2]
                [--format tiff|jpeg|png] [--prefix P] [--start N] [--unsharp N] [--dust N] [--backlight N] [--descreen N]
                [--color-restoration] [--rotate none|left|right|upsideDown] [--crop bordered|tight] [--margin-mm X] [--area x,y,w,h]
           info, preview and scan: [--wait SECONDS], to try again while another program has the scanner
           preview and scan: [--driver epson|own], own being CedarScan's driver for the V100 (experimental)
    sources: \(sources.keys.sorted().joined(separator: ", "))
    """

var args = Array(CommandLine.arguments.dropFirst())
func value(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }
func json(_ o: Any) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted]), encoding: .utf8)!
}
func rect(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map { (Double($0) * 1000).rounded() / 1000 } }

func settings() -> ScanSettings {
    guard let s = value("--source").flatMap({ sources[$0] }) else { fail("--source is required\n" + usage) }
    var st = ScanSettings(source: s)
    if let v = value("--type") { guard let t = ImageType(rawValue: v) else { fail("unknown --type \(v)") }; st.imageType = t }
    if let v = value("--resolution") { guard let r = Int(v) else { fail("bad --resolution") }; st.resolution = r }
    if let v = value("--format") { guard let f = FileFormat(rawValue: v) else { fail("unknown --format \(v)") }; st.format = f }
    if let v = value("--prefix") { st.prefix = v }
    if let v = value("--start") { guard let n = Int(v) else { fail("bad --start") }; st.startNumber = n }
    if let v = value("--unsharp") { st.corrections.unsharpMask = Int(v) ?? -1 }
    if let v = value("--dust") { st.corrections.dustRemoval = Int(v) ?? -1 }
    if let v = value("--backlight") { st.corrections.backlightCorrection = Int(v) ?? -1 }
    if let v = value("--descreen") { st.corrections.descreening = Int(v) ?? -1 }
    if args.contains("--color-restoration") { st.corrections.colorRestoration = true }
    if let v = value("--rotate") { guard let r = Rotation(rawValue: v) else { fail("unknown --rotate \(v)") }; st.rotation = r }
    return st
}

func savePNG(_ img: CGImage, _ url: URL) throws {
    guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw ScanError.invalid("cannot write \(url.path)")
    }
    CGImageDestinationAddImage(d, img, nil)
    guard CGImageDestinationFinalize(d) else { throw ScanError.invalid("cannot write \(url.path)") }
}

func frames(_ img: CGImage, ppi: Double, marginMM: Double, crop: FrameCrop) -> [DetectedFrame] {
    guard let g = GrayImage(cgImage: img) else { return [] }
    return FrameDetection.detect(g, pixelsPerMM: ppi / 25.4, marginMM: marginMM, crop: crop)
}

func framesJSON(_ f: [DetectedFrame], ppi: Double) -> [[String: Any]] {
    f.enumerated().map { i, x in
        ["number": i + 1, "has_content": x.hasContent, "content": (x.content * 100).rounded() / 100,
         "preview_px": rect(x.rect), "cm": rect(x.rect.previewPixelsToCM(ppi: ppi))]
    }
}

/// Mean of each channel, 0–1, after drawing the image into the Mac's RGB (colour-managed, 8 bits): for comparing scans
/// with each other, not for absolute values.
func channelMeans(_ img: CGImage) -> [Double] {
    let (w, h) = (img.width, img.height)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let data = { ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); return ctx.data }() else { return [] }
    let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
    var sum = [0.0, 0.0, 0.0]
    for i in 0..<(w * h) { for k in 0..<3 { sum[k] += Double(p[i * 4 + k]) } }
    return sum.map { $0 / Double(w * h) / 255 }
}

@MainActor
func run() async throws {
    guard let cmd = args.first else { fail(usage) }
    let margin = value("--margin-mm").flatMap(Double.init) ?? 0
    // the whole frame with a border by default: nothing of the picture is cut (tight: the nominal 36 × 24 mm)
    guard let crop = FrameCrop(rawValue: value("--crop") ?? "bordered") else { fail("--crop is bordered or tight") }
    switch cmd {
    case "postprocess":
        // what a scan does to its file afterwards (enlarge, then turn), timed: in the app it runs while the window waits
        guard args.count > 1 else { fail(usage) }
        let url = URL(fileURLWithPath: args[1])
        let t0 = Date()
        if let f = value("--enlarge").flatMap(Int.init) {
            try Upsampling.enlarge(url, factor: f, ppi: value("--ppi").flatMap(Int.init) ?? 300 * f)
        }
        let t1 = Date()
        let rotations: [String: Rotation] = ["none": .none, "left": .left, "right": .right, "upsideDown": .upsideDown]
        try FileRotation.rotate(url, value("--rotate").flatMap { rotations[$0] } ?? .none)
        let t2 = Date()
        print(json(["file": url.path, "enlarge_s": (t1.timeIntervalSince(t0) * 1000).rounded() / 1000,
                    "rotate_s": (t2.timeIntervalSince(t1) * 1000).rounded() / 1000]))
        return
    case "detect":
        guard args.count > 1, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("cannot read the image") }
        let ppi = value("--ppi").flatMap(Double.init) ?? 300
        print(json(["frames": framesJSON(frames(img, ppi: ppi, marginMM: margin, crop: crop), ppi: ppi)]))
        return
    case "positive":
        // a frame of a saved preview, large and positive, as the window shows it
        guard args.count > 1, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let rgba = RGBAImage(cgImage: img),
              let out = value("--out") else { fail("usage: positive PREVIEW.png --frame N --out FILE.png [--ppi N] [--look L] [--rotate R]") }
        let ppi = value("--ppi").flatMap(Double.init) ?? 300
        let n = value("--frame").flatMap(Int.init) ?? 1
        let f = frames(img, ppi: ppi, marginMM: margin, crop: crop)
        guard n >= 1, n <= f.count else { fail("frame \(n) of \(f.count)") }
        guard let look = PositivePreview.Look(rawValue: value("--look") ?? "colourPositive") else {
            fail("--look is \(PositivePreview.Look.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let rot = Rotation(rawValue: value("--rotate") ?? "none") ?? .none
        let base = PositivePreview.filmBase(rgba)
        let v = PositivePreview.frame(rgba, rect: f[n - 1].rect, base: base, look: look, rotation: rot)
        guard let cg = v.cgImage else { fail("cannot make the image") }
        try savePNG(cg, URL(fileURLWithPath: out))
        print(json(["frame": n, "size_px": [v.width, v.height],
                    "film_base": base.map { [$0.x, $0.y, $0.z].map { ($0 * 1000).rounded() / 1000 } } ?? []]))
        return
    case "stats":
        guard args.count > 1, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("cannot read the image") }
        print(json(["size_px": [img.width, img.height], "bits_per_channel": img.bitsPerComponent,
                    "mean": channelMeans(img).map { ($0 * 10000).rounded() / 10000 }]))
        return
    case "info", "preview", "scan": break
    default: fail(usage)
    }
    let which = value("--driver") ?? "epson"
    guard which == "epson" || (which == "own" && cmd != "info") else { fail("--driver is epson or own, for preview and scan") }
    let own = which == "own" ? OwnDriver.bundled().map(OwnDriver.init) : nil
    if which == "own" && own == nil { fail("this build has no cedar-v100 (CEDAR_V100 can name one)") }
    let scanner = Scanner()
    if let own {
        try await scanning(cmd, unit: { OwnDriver.unit(for: $0) }, preview: own.preview, optical: OwnDriver.model?.opticalResolution, supported: { [] }) { areas, st, folder, step in
            try await own.scan(areas: areas, settings: st, into: folder, progress: step)
        }
        return
    }
    scanner.closeOnTermination()
    // --wait N: with the scanner open in another program, or not there yet, try again for up to N seconds
    let limit = Date().addingTimeInterval(value("--wait").flatMap(Double.init) ?? 0)
    var refusals: [String] = []
    while true {
        do {
            try await scanner.find()
            try await scanner.open()
            break
        } catch {
            guard Date() < limit else { throw error }
            refusals.append("\(error)")
            FileHandle.standardError.write("waiting for the scanner: \(error)\n".data(using: .utf8)!)
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
    defer { scanner.close() }
    if cmd == "info" {
        var units: [[String: Any]] = []
        for s in [Source.flatbed, .positiveFilm, .colorNegative] {
            let u = try await scanner.select(s)
            units.append(["unit": u.unit, "area_cm": [u.areaCM.width, u.areaCM.height], "preview_ppi": u.previewResolution,
                          "resolutions": u.preferredResolutions, "bit_depths": u.bitDepths, "vendor_features": u.vendorFeatures])
        }
        print(json(["scanner": scanner.name, "is_v100": scanner.isV100, "model": scanner.model?.name ?? "",
                    "usb_product_id": scanner.device.map { String(format: "%04x", $0.usbProductID) } ?? "", "units": units,
                    "refusals": refusals]))
        return
    }
    try await scanning(cmd, unit: scanner.select, preview: scanner.preview, optical: scanner.model?.opticalResolution,
                       supported: { scanner.lastSupportedResolutions }) { areas, st, folder, step in
        try await scanner.scan(areas: areas, settings: st, into: folder) { step($0, $1, 0) }
    }
}

typealias Step = (Int, Int, Double) -> Void

/// `preview` and `scan`, with whichever driver.
@MainActor
func scanning(_ cmd: String, unit: (Source) async throws -> UnitInfo, preview: (ScanSettings) async throws -> CGImage, optical: Int?,
              supported: () -> [Int], scan: ([CGRect], ScanSettings, URL, @escaping Step) async throws -> [ScannedFile]) async throws {
    let margin = value("--margin-mm").flatMap(Double.init) ?? 0
    guard let crop = FrameCrop(rawValue: value("--crop") ?? "bordered") else { fail("--crop is bordered or tight") }
    switch cmd {
    case "preview":
        let st = settings()
        guard let out = value("--out") else { fail("--out FILE.png is required") }
        let u = try await unit(st.source)
        let img = try await preview(st)
        try savePNG(img, URL(fileURLWithPath: out))
        let ppi = u.previewPPI(imageSize: CGSize(width: img.width, height: img.height))
        let f = st.source.isFilm ? frames(img, ppi: ppi, marginMM: margin, crop: crop) : []
        print(json(["preview": out, "size_px": [img.width, img.height], "ppi": ppi, "driver_ppi": u.previewResolution,
                    "frames": framesJSON(f, ppi: ppi)]))
    case "scan":
        let st = settings()
        guard let out = value("--out") else { fail("--out DIR is required") }
        let u = try await unit(st.source)
        if let p = st.problem(supportedResolutions: u.resolutions, optical: optical) { throw ScanError.invalid(p) }
        var areas: [CGRect] = []
        if let a = value("--area") {
            let v = a.split(separator: ",").compactMap { Double($0) }
            guard v.count == 4 else { fail("--area x,y,w,h in cm") }
            areas = [CGRect(x: v[0], y: v[1], width: v[2], height: v[3])]
        } else if st.source.isFilm {
            let img = try await preview(st)
            let ppi = u.previewPPI(imageSize: CGSize(width: img.width, height: img.height))
            let f = frames(img, ppi: ppi, marginMM: margin, crop: crop)
            let which = value("--frames") ?? "auto"
            let chosen: [DetectedFrame]
            switch which {
            case "auto": chosen = f.filter(\.hasContent)
            case "all": chosen = f
            default:
                let n = which.split(separator: ",").compactMap { Int($0) }
                chosen = n.compactMap { $0 >= 1 && $0 <= f.count ? f[$0 - 1] : nil }
            }
            guard !chosen.isEmpty else { fail("no frames to scan (found \(f.count)); use --area or --frames all") }
            areas = chosen.map { $0.rect.previewPixelsToCM(ppi: ppi) }
        } else {
            areas = [CGRect(origin: .zero, size: u.areaCM)]
        }
        let t0 = Date()
        var last = -1
        let files = try await scan(areas, st, URL(fileURLWithPath: out)) { i, n, _ in
            if i < n && i != last { last = i; FileHandle.standardError.write("scanning \(i + 1) of \(n)…\n".data(using: .utf8)!) }
        }
        print(json(["seconds": Int(Date().timeIntervalSince(t0)), "driver_resolutions": supported(),
                    "files": files.map { ["path": $0.url.path, "cm": rect($0.areaCM), "driver_ppi": $0.driverPPI] }]))
    default: break
    }
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { fail("cedarscan-cli: \(error)") }
}
RunLoop.main.run()
