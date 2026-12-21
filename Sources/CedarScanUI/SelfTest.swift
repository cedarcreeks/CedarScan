import AppKit
import Foundation
import CedarScanKit

/// `CedarScan --self-test REPORT.json`: drives the app the way a person does, through the same model calls as the
/// window's controls, on the real scanner with film in the holder: preview, frames, a hand-drawn area, one frame
/// scanned at 300 ppi and 48 bits. Writes what it saw to REPORT.json (and window captures next to it) and quits with 0
/// only if every step did what it should. Restores the settings it changed.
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

        await m.setSource(.rawFilm)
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
        await m.runPreview()
        try? await Task.sleep(nanoseconds: 500_000_000)
        capture(dir.appendingPathComponent("selftest_preview.png"))
        let found = m.marquees.filter { !$0.manual }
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
        m.focusStep(1)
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
        await m.runScan()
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
        step("host_hook", hookFiles.map(\.url) == m.lastFiles && !hookFiles.isEmpty && m.message == "host got 1",
             ["files": hookFiles.map(\.url.path), "message": m.message])
        finish(report, steps, ok)
    }

    /// The window's content as drawn, on the window's background (the view leaves it transparent: without it, white
    /// text in dark mode is invisible in the capture).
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
