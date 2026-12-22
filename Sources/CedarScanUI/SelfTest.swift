import AppKit
import Combine
import Foundation
import CedarScanKit

/// `CedarScan --self-test REPORT.json`: drives the app the way a person does, through the same model calls as the
/// window's controls, on the real scanner with film in the holder: preview, frames, a hand-drawn area, one frame
/// scanned at 300 ppi and 48 bits. Writes what it saw to REPORT.json (and window captures next to it) and quits with 0
/// only if every step did what it should. The person's saved settings are not touched (`AppModel.keepsSettings`).
@MainActor
public enum SelfTest {
    public static func run(_ m: AppModel, report: URL) async {
        let dir = report.deletingLastPathComponent()
        var steps: [[String: Any]] = []
        var ok = true
        func step(_ name: String, _ pass: Bool, _ detail: [String: Any] = [:]) {
            ok = ok && pass
            var d = detail
            d["step"] = name
            d["pass"] = pass
            steps.append(d)
        }
        let savedSettings = m.settings, savedFolder = m.folder, savedMargin = m.marginMM, savedCrop = m.crop, savedHook = m.onScanned
        defer {
            m.settings = savedSettings; m.folder = savedFolder; m.marginMM = savedMargin; m.crop = savedCrop; m.onScanned = savedHook; m.save()
        }

        step("connected", m.phase == .ready, ["scanner": m.scannerName, "model": m.scanner.model?.name ?? "", "phase": "\(m.phase)"])
        guard m.phase == .ready else { return finish(report, steps, false) }
        // Asked to connect twice at once, as a host app or an impatient «Try again» does: one connection, and nothing left
        // over that says «not connected» in the middle of the preview (21-dec, CedarLabs). Every state, with its second.
        let begun = Date()
        var phases: [String] = []
        let following = m.$phase.sink { phases.append(String(format: "%.1f s \($0)", Date().timeIntervalSince(begun))) }
        defer { following.cancel() }
        async let once: Void = m.connect()
        async let twice: Void = m.connect()
        _ = await (once, twice)
        step("reconnect", m.phase == .ready, ["phase": "\(m.phase)", "seconds": Date().timeIntervalSince(begun)])
        guard m.phase == .ready else { return finish(report, steps, false) }
        // The window's thread, watched from another one (21-dec, the user: «it lags»): first it has to see a stall made on
        // purpose, or its readings say nothing; then the worst wait of each stretch, captures left out.
        let stall = MainStall()
        defer { stall.stop() }
        try? await Task.sleep(nanoseconds: 150_000_000)
        _ = await stall.settled()
        Thread.sleep(forTimeInterval: 0.3)
        let calibration = Double(await stall.settled())
        var stalls: [String: Int] = [:]

        await m.setSource(.rawFilm)
        stalls["select_film"] = await stall.settled()
        // the resolution picker offers a short ladder (not the driver's every value), each step one the driver accepts or
        // CedarScan enlarges to, with the optical resolution among them
        let offered = m.resolutions, accepted = m.unit?.resolutions ?? []
        let optical = m.scanner.model?.opticalResolution
        let doable = offered.allSatisfy { accepted.contains($0) || Upsampling.factor(resolution: $0, supported: accepted, optical: optical) != nil
                                          || $0 == m.settings.resolution }
        step("resolutions", !accepted.isEmpty && doable && offered.count <= 12 && (optical.map { offered.contains($0) } ?? true),
             ["offered": offered, "driver_count": accepted.count])
        m.marginMM = 0
        m.settings.rotation = .none
        _ = await stall.settled()
        await m.runPreview()
        try? await Task.sleep(nanoseconds: 500_000_000)
        stalls["preview"] = await stall.settled()
        capture(dir.appendingPathComponent("selftest_preview.png"))
        _ = await stall.settled()
        let margin = await marginCheck(m, stall)
        stalls["margin_change"] = margin.wait
        step("margin", margin.pass, margin.info)
        let found = m.marquees.filter { !$0.manual }
        step("still_ready", m.phase == .ready, ["phases": phases])
        guard m.phase == .ready else { return finish(report, steps, false) }
        step("preview", m.shown != nil && m.previewSize.height > 2000 && m.geometryRotated,
             ["size": [m.previewSize.width, m.previewSize.height], "rotated": m.geometryRotated, "message": m.message,
              "ppi": m.previewPPI, "driver_ppi": m.unit?.previewResolution ?? -1])
        step("frames", found.count >= 1 && found.contains(where: \.selected), ["found": found.count, "selected": found.filter(\.selected).count])
        guard found.count >= 2 else { return finish(report, steps, false) }

        // the first chosen frame is shown large and positive: its brightness runs against the negative's, on the film (the
        // crop of the first frame reaches into the holder, black in both; the film's densest highlights on the real
        // strip are 0.075 and up, so film is taken as 0.05 and up, by its own rule and not the code's)
        let firstChosen = m.marquees.first(where: \.selected)
        var detailInfo: [String: Any] = ["look": m.look.rawValue]
        var detailOK = m.focused == firstChosen?.id && m.look == .colourPositive
        if let d = m.detail.flatMap(RGBAImage.init(cgImage:)), let f = firstChosen, let p = m.previewRGBA {
            let neg = p.cropped(to: f.rect)
            detailInfo["size"] = [d.width, d.height]
            if neg.width == d.width && neg.height == d.height {
                func lum(_ i: RGBAImage) -> [Float] {
                    (0..<(i.width * i.height)).map { Float(i.bytes[$0 * 4]) + Float(i.bytes[$0 * 4 + 1]) + Float(i.bytes[$0 * 4 + 2]) }
                }
                let ln = lum(neg), ld = lum(d)
                let film = ln.indices.filter { ln[$0] >= 0.05 * 3 * 255 }
                let a = film.map { ln[$0] }, b = film.map { ld[$0] }, n = Float(max(a.count, 1))
                detailInfo["film_fraction"] = (Float(film.count) / Float(neg.width * neg.height) * 1000).rounded() / 1000
                let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
                var sab: Float = 0, saa: Float = 0, sbb: Float = 0
                for k in a.indices { sab += (a[k] - ma) * (b[k] - mb); saa += (a[k] - ma) * (a[k] - ma); sbb += (b[k] - mb) * (b[k] - mb) }
                let r = sab / max((saa * sbb).squareRoot(), 1e-9)
                detailInfo["correlation_with_negative"] = (r * 1000).rounded() / 1000
                // how much of the range it uses, recorded and not judged here: whether a holder band takes the stretch
                // is judged on the real colour strip in fixtures/, with a threshold measured against the defect
                detailInfo["film_99_5th_percentile_rgb"] = (0..<3).map { c -> Int in
                    let v = film.map { Int(d.bytes[$0 * 4 + c]) }.sorted()
                    return v.isEmpty ? 0 : v[v.count * 995 / 1000]
                }
                detailOK = detailOK && r < -0.5
            } else {
                detailOK = false
            }
        } else {
            detailOK = false
        }
        let before = m.focusedIndex
        _ = await stall.settled()
        m.focusStep(1)
        stalls["focus_change"] = await stall.settled()
        detailOK = detailOK && m.focusedIndex == (before ?? -1) + 1 && m.detail != nil
        m.focus(firstChosen?.id)
        step("detail", detailOK, detailInfo)

        // choose only the second frame, as clicking would; a hand-drawn area is added and then removed
        m.selectAll(false)
        m.toggle(found[1].id)
        m.addManual(CGRect(x: 10, y: 10, width: 100, height: 120))
        let manual = m.marquees.first(where: \.manual)
        step("manual_area", manual != nil && m.selectedCount == 2, ["selected": m.selectedCount])
        if let manual { m.remove(manual.id) }
        step("one_selected", m.selectedCount == 1, ["selected": m.selectedCount])

        let out = dir.appendingPathComponent("selftest_scans")
        try? FileManager.default.removeItem(at: out)
        m.folder = out
        m.settings.imageType = .color48
        m.settings.resolution = 300
        m.settings.format = .tiff
        m.settings.prefix = "selftest_"
        m.settings.startNumber = 1
        step("settings_valid", m.problem == nil, ["problem": m.problem ?? ""])
        m.settings.rotation = .none
        // the host's hook gets the files and its answer becomes the status line (what CedarLabs uses to import them)
        var hookFiles: [ScannedFile] = []
        m.onScanned = { files, _ in hookFiles = files; return "host got \(files.count)" }
        let t0 = Date()
        _ = await stall.settled()
        await m.runScan()
        stalls["scan"] = await stall.settled()
        capture(dir.appendingPathComponent("selftest_after_scan.png"))
        let secs = Date().timeIntervalSince(t0)
        var dims: [String: Any] = ["files": m.lastFiles.map(\.path), "seconds": Int(secs), "message": m.message]
        var scanOK = m.lastFiles.count == 1
        if let f = m.lastFiles.first, let src = CGImageSourceCreateWithURL(f as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
            let bits = p[kCGImagePropertyDepth] as? Int ?? 0
            let frameCM = found[1].rect.previewPixelsToCM(ppi: m.previewPPI)
            let ew = Int((frameCM.width / 2.54 * 300).rounded()), eh = Int((frameCM.height / 2.54 * 300).rounded())
            dims["pixels"] = [w, h]; dims["expected"] = [ew, eh]; dims["bits_per_channel"] = bits
            scanOK = scanOK && abs(w - ew) <= 3 && abs(h - eh) <= 3 && bits == 16
        } else {
            scanOK = false
        }
        step("scan", scanOK, dims)
        // The file work after a scan (enlarge, turn), on a file the size of a frame at 3200 ppi, while the window has to
        // keep answering (21-dec: turning one took 1.1 s and 12800 ppi 38 s, all of it with the window stopped).
        var fileWorkSeconds = 0.0
        if let f = m.lastFiles.first {
            let big = dir.appendingPathComponent("selftest_file_work.tiff")
            try? FileManager.default.removeItem(at: big)
            try? FileManager.default.copyItem(at: f, to: big)
            try? Upsampling.enlarge(big, factor: 4, ppi: 1200)  // making it, not measured
            try? Upsampling.enlarge(big, factor: 3, ppi: 3600)
            _ = await stall.settled()
            let t = Date()
            try? await Scanner.finishFile(big, factor: nil, ppi: 3600, rotation: .left)
            fileWorkSeconds = Date().timeIntervalSince(t)
            stalls["file_after_scan"] = await stall.settled()
            try? FileManager.default.removeItem(at: big)
        }
        step("host_hook", hookFiles.map(\.url) == m.lastFiles && !hookFiles.isEmpty && m.message == "host got 1",
             ["files": hookFiles.map(\.url.path), "message": m.message])
        if m.ownDriver != nil {
            let r = await ownDriverCheck(m, epson: m.lastFiles.first, frames: found.count, dir: dir)
            step("own_driver", r.pass, r.info)
        }
        // judged: that the meter sees a stall, and that the file work after a scan does not stop the window (it did, 3 s).
        // The other stretches are written down: they triple when macOS moves the app to the efficiency cores.
        step("main_thread", calibration >= 250 && (stalls["file_after_scan"] ?? .max) <= 100, ["calibration_ms": Int(calibration), "blocked_on_purpose_ms": 300,
                                                 "worst_wait_ms": stalls, "preview_show_ms": Int(m.previewShowMS), "file_work_s": (fileWorkSeconds * 100).rounded() / 100])
        finish(report, steps, ok)
    }

    /// The same frame with CedarScan's own driver, changed in the window as a person would, and back to Epson's: the same
    /// frames, each within 1 mm of Epson's (the search reads another preview: between two of Epson's a frame's side changed
    /// 0.34 mm), a file of the size asked for and the same colour (each channel's mean within 3 % of Epson's, on the file's scale).
    static func ownDriverCheck(_ m: AppModel, epson: URL?, frames: Int, dir: URL) async -> (pass: Bool, info: [String: Any]) {
        var info: [String: Any] = [:]
        func means(_ f: URL?) -> (size: [Int], rgb: [Double])? {
            guard let f, let s = CGImageSourceCreateWithURL(f as CFURL, nil), let c = CGImageSourceCreateImageAtIndex(s, 0, nil),
                  let i = RGBAImage(cgImage: c), i.width * i.height > 0 else { return nil }
            var sum = [0.0, 0.0, 0.0]
            for k in 0..<(i.width * i.height) { for c in 0..<3 { sum[c] += Double(i.bytes[k * 4 + c]) } }
            return ([i.width, i.height], sum.map { $0 / Double(i.width * i.height) })
        }
        let frameCM = { (r: CGRect) in r.previewPixelsToCM(ppi: m.previewPPI) }
        let epsons = m.marquees.filter { !$0.manual }.map { frameCM($0.rect) }
        await m.setOwnDriver(true)
        guard m.usesOwnDriver, m.phase == .ready else { info["phase"] = "\(m.phase)"; await m.setOwnDriver(false); return (false, info) }
        await m.runPreview()
        await m.framesSettled()
        capture(dir.appendingPathComponent("selftest_own_preview.png"))
        let found = m.marquees.filter { !$0.manual }
        info["frames"] = [found.count, frames]
        info["message"] = m.message
        var ok = found.count == frames && epsons.count == frames
        if ok {
            let mm = zip(found.map { frameCM($0.rect) }, epsons).map { own, theirs in
                [own.minX - theirs.minX, own.minY - theirs.minY, own.maxX - theirs.maxX, own.maxY - theirs.maxY].map { abs($0) * 10 }.max() ?? 0
            }
            info["frames_mm_from_epson"] = mm.map { ($0 * 100).rounded() / 100 }
            ok = mm.allSatisfy { $0 <= 1 }
        }
        if found.count > 1 {
            let asked = frameCM(found[1].rect)
            m.selectAll(false)
            m.toggle(found[1].id)
            m.settings.prefix = "selftest_own_"
            await m.runScan()
            info["scan_message"] = m.message
            if m.lastFiles.first != epson, let a = means(m.lastFiles.first), let b = means(epson) {
                let ratio = zip(a.rgb, b.rgb).map { ($0 / max($1, 1) * 1000).rounded() / 1000 }
                let size = [asked.width, asked.height].map { Int(($0 / 2.54 * Double(m.settings.resolution)).rounded()) }
                info["pixels"] = a.size
                info["asked"] = size
                info["mean_ratio_to_epson"] = ratio
                ok = ok && zip(a.size, size).allSatisfy { abs($0 - $1) <= 1 } && ratio.allSatisfy { abs($0 - 1) <= 0.03 }
            } else {
                ok = false
            }
        }
        await m.setOwnDriver(false)
        info["back"] = "\(m.phase)"
        return (ok && !m.usesOwnDriver && m.phase == .ready, info)
    }

    /// The window's content as drawn, on the window's background (the view leaves it transparent: without it, white
    /// text in dark mode is invisible in the capture).
    /// Every step of the margin finds the frames again (the view's onChange calls detectFrames) without stopping the
    /// window; of two changes in a row the last one is what is left; and the crop put back gives the first frames.
    static func marginCheck(_ m: AppModel, _ stall: MainStall) async -> (pass: Bool, wait: Int, info: [String: Any]) {
        // read with no search left: a change of crop or margin also makes the view search a moment later, and that newer
        // search drops the result of the one awaited here (reading at once failed 4 times in 8 with the Mac slow, 21-dec)
        func frames() async -> [CGRect] {
            _ = await stall.settled()
            await m.framesSettled()
            return m.marquees.filter { !$0.manual }.map(\.rect)
        }
        let crop = m.crop, margin = m.marginMM
        let bordered = await frames()
        m.crop = .tight
        m.marginMM = 0
        m.detectFrames()
        let margin0 = await frames()
        _ = await stall.settled()
        m.marginMM = 3
        await m.detectFrames()?.value
        let wait = await stall.settled()
        let margin3 = await frames()
        m.detectFrames()
        m.marginMM = 0
        m.detectFrames()
        let end = await frames()
        m.crop = crop
        m.marginMM = margin
        m.detectFrames()
        let back = await frames()
        let info: [String: Any] = ["margin_changes_frames": margin0 != margin3, "last_one_stays": end == margin0,
                                   "crop_back": back == bordered, "frames": back.count]
        return (margin0 != margin3 && end == margin0 && back == bordered, wait, info)
    }

    /// `CedarScan --lag-test PREVIEW.png REPORT.json`: the window's stalls with a saved film preview, without a scanner, in
    /// seconds: the preview taken in, the margin changed and the frames gone through, ten times. `cpu_ms` is a fixed sum
    /// timed each round: it says how fast the Mac was going.
    public static func lag(_ m: AppModel, image: URL, report: URL) async {
        guard let src = CGImageSourceCreateWithURL(image as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return finish(report, [["step": "image", "pass": false]], false) }
        let saved = (m.settings, m.marginMM, m.crop)
        defer { (m.settings, m.marginMM, m.crop) = saved; m.save() }
        m.settings.source = .rawFilm
        m.crop = .tight
        let stall = MainStall()
        defer { stall.stop() }
        var rounds: [[String: Any]] = []
        try? await Task.sleep(nanoseconds: 500_000_000)
        _ = await stall.settled()
        Thread.sleep(forTimeInterval: 0.3)  // on purpose: a meter that misses this says nothing
        let calibration = await stall.settled()
        for _ in 0..<10 {
            var r: [String: Any] = ["active": NSApp.isActive,
                                    "visible": NSApp.windows.contains { $0.occlusionState.contains(.visible) }]
            let t = Date()
            var x = 1.0
            for i in 1...4_000_000 { x += 1 / (x + Double(i)) }
            r["cpu_ms"] = Int(Date().timeIntervalSince(t) * 1000) + (x < 0 ? 1 : 0)
            _ = await stall.settled()
            await m.show(img, unit: m.settings.source.functionalUnit, film: true)
            r["preview"] = await stall.settled()
            r["show"] = Int(m.previewShowMS)
            let searches = m.detectionID
            m.marginMM = m.marginMM == 1 ? 2 : 1
            r["margin"] = await stall.settled()
            r["searches"] = m.detectionID - searches  // the view starts it, as when a person changes the margin
            await m.framesSettled()
            _ = await stall.settled()
            m.focusStep(1)
            r["focus"] = await stall.settled()
            r["detail"] = m.detail != nil
            let t2 = Date()
            await m.detectFrames()?.value
            r["detect"] = Int(Date().timeIntervalSince(t2) * 1000)
            rounds.append(r)
        }
        var margins: [[String: Any]] = [], marginsPass = true
        m.crop = .bordered
        m.marginMM = 0
        await m.show(img, unit: m.settings.source.functionalUnit, film: true)
        _ = await stall.settled()
        await m.framesSettled()
        for _ in 0..<8 { let r = await marginCheck(m, stall); margins.append(r.info); marginsPass = marginsPass && r.pass }
        finish(report, [["step": "margins", "pass": marginsPass, "rounds": margins], ["step": "lag", "pass": !m.marquees.isEmpty, "calibration_ms": calibration, "frames": m.marquees.count, "rounds": rounds]], true)
    }

    static func capture(_ url: URL) {
        guard let w = NSApp.windows.first(where: \.isVisible), let v = w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let content = rep.cgImage else { return }
        let px = CGSize(width: content.width, height: content.height)
        guard let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        var bg = NSColor.windowBackgroundColor.cgColor
        w.effectiveAppearance.performAsCurrentDrawingAppearance { bg = NSColor.windowBackgroundColor.cgColor }
        ctx.setFillColor(bg)
        ctx.fill(CGRect(origin: .zero, size: px))
        ctx.draw(content, in: CGRect(origin: .zero, size: px))
        guard let out = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(d, out, nil)
        CGImageDestinationFinalize(d)
    }

    static func finish(_ report: URL, _ steps: [[String: Any]], _ ok: Bool) {
        let d: [String: Any] = ["pass": ok && steps.allSatisfy { $0["pass"] as? Bool == true }, "steps": steps]
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: report)
        }
        exit(d["pass"] as? Bool == true ? 0 : 1)
    }
}

/// How long the window's thread takes to answer, at worst, asked from another thread every 20 ms. A wait of more than
/// ~100 ms is a stall a person sees (the window does not answer).
final class MainStall: @unchecked Sendable {
    private let lock = NSLock()
    private var worst = 0.0
    private var on = true

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ on }) {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                lock.withLock { worst = max(worst, ms) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// The worst wait since the last call.
    func take() -> Double { lock.withLock { defer { worst = 0 }; return worst } }

    /// The same, read after a pause: a wait caused by the stretch just ended is only written down once the window's thread
    /// answers it, after the stretch (21-dec: read straight away, 3.9 s of work on that thread read as 0 ms).
    @MainActor func settled() async -> Int {
        try? await Task.sleep(nanoseconds: 150_000_000)
        return Int(take())
    }
    func stop() { lock.withLock { on = false } }
}
