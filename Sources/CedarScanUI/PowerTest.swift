import Foundation
import CedarScanKit

/// `CedarScan --power-test REPORT.json`: the scanner switched off halfway through a scan, and on again, by a person who is
/// told when (`scripts/power_off.sh` says it aloud: this prints `OFF` and `ON`). With each driver: the window has to say it,
/// leave no half-made file, find the scanner by itself when it is back, and scan (D26). No film needed: it scans the glass.
extension SelfTest {
    public static func power(_ m: AppModel, report: URL) async {
        let dir = report.deletingLastPathComponent()
        var steps: [[String: Any]] = [], ok = true
        func waited(_ limit: Double, _ done: () -> Bool) async -> Double? {
            let t = Date()
            while !done() {
                if Date().timeIntervalSince(t) > limit { return nil }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return Date().timeIntervalSince(t)
        }
        func tell(_ s: String) { print(s); fflush(stdout) }
        // CEDARSCAN_POWER=own or epson does only that one
        let only = ProcessInfo.processInfo.environment["CEDARSCAN_POWER"]
        for own in m.offersOwnDriver ? [false, true] : [false] where only == nil || (only == "own") == own {
            var d: [String: Any] = ["step": own ? "own driver" : "Epson's driver"]
            if m.usesOwnDriver != own { await m.setOwnDriver(own) }
            _ = await waited(30) { m.phase == .ready }
            m.folder = dir.appendingPathComponent(own ? "own" : "epson")
            await m.setSource(.flatbed)
            m.settings.imageType = .color24
            m.settings.format = .tiff
            // long enough to be caught halfway; ours does not do the whole width of the glass at 1200 ppi
            m.settings.resolution = own ? 600 : 1200
            let scan = Task { await m.runScan() }
            // past the calibration, with the carriage on its way
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            d["scanning"] = m.phase == .busy
            guard m.phase == .busy else { d["message"] = m.message; steps.append(d); ok = false; continue }
            tell("OFF")
            d["off_after_s"] = await waited(90) { m.findOnUSB() == nil } ?? -1
            let told = await waited(40) { m.phase != .busy }
            d["told_after_s"] = told ?? -1
            d["phase"] = "\(m.phase)"
            d["message"] = m.message
            let left = (try? FileManager.default.contentsOfDirectory(atPath: m.folder.path)) ?? []
            d["files_left"] = left
            tell("ON")
            d["on_after_s"] = await waited(120) { m.findOnUSB() != nil } ?? -1
            if told == nil { m.cancel() } else { await scan.value }
            let back = await waited(45) { m.phase == .ready }
            d["ready_by_itself_after_s"] = back ?? -1
            if back == nil { await m.connect(); d["ready_with_try_again"] = m.phase == .ready; d["message_then"] = m.message }
            m.settings.resolution = own ? 150 : 75
            await m.runScan()
            d["scan_after"] = m.lastFiles.map(\.lastPathComponent)
            d["message_after"] = m.message
            let pass = told != nil && d["phase"] as? String == "notConnected" && left.isEmpty && back != nil && m.lastFiles.count == 1 && m.phase == .ready
            d["pass"] = pass
            ok = ok && pass
            steps.append(d)
        }
        tell("END")
        finish(report, steps, ok)
    }
}
