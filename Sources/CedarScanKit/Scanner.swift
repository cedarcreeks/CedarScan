import CoreGraphics
import Foundation
import ImageCaptureCore
import IOKit

/// Errors a scan can end with, each saying what to do.
public enum ScanError: Error, CustomStringConvertible {
    case driverMissing(EpsonModel?)
    /// An Epson scanner on USB, its driver installed, and Image Capture not offering it.
    case hidden(EpsonModel?)
    case notConnected
    /// It was in use and went away: switched off or unplugged.
    case lost
    case session(String)
    case unit(String)
    case scan(String)
    case invalid(String)
    case timeout(String)
    /// CedarScan's driver: more of the glass's width than it takes at that resolution.
    case tooWide

    /// -47: the scanner is busy, most often finishing a scan that was stopped.
    public static func finishingScan(_ s: String) -> Bool { s.contains("Code=4294967249") || s.contains("Code=-47") }

    public var description: String {
        switch self {
        case .driverMissing(let m):
            return "The \(m?.name ?? "Epson scanner") is connected but macOS has no driver for it. Install Epson's free "
                + "\"ICA Scanner Driver\" (ESICA, v5.8.23 or later) from \(Scanner.driverPage(productID: m?.productID)) and try again."
        case .hidden(let m):
            return "The \(m?.name ?? "Epson scanner") is connected and its driver is installed, but macOS does not offer it: "
                + "another program may have it open. Close it, or switch the scanner off and on."
        case .notConnected: return "No scanner found. Connect the scanner by USB and switch it on."
        case .lost: return "The scanner was switched off or unplugged."
        case .session(let s):
            // -21345: the driver could not reach the scanner, which is what another program holding it looks like
            if s.contains("-21345") {
                return "Could not open the scanner: \(s). Another app may be using the scanner (Image Capture, Preview, "
                    + "another CedarScan): close it. If nothing else has it open, switch the scanner off and on again."
            }
            if ScanError.finishingScan(s) {
                return "Could not open the scanner: \(s). The scanner is busy, most likely finishing a scan that was "
                    + "stopped: it goes on to the end of its pass. Wait and try again in a few minutes."
            }
            return "Could not open the scanner: \(s)"
        case .unit(let s): return "Could not select that part of the scanner: \(s)"
        case .scan(let s): return "The scan failed: \(s)"
        case .invalid(let s): return "Invalid settings: \(s)"
        case .tooWide: return "CedarScan's driver does not take that width at that resolution: choose a lower one, draw a narrower area, or use Epson's driver."
        case .timeout(let s): return "The scanner did not answer in time (\(s))."
        }
    }
}

/// What a functional unit (glass, film) offers, as the driver reports it.
public struct UnitInfo: Sendable, Equatable {
    public var unit: UInt
    public var resolutions: [Int]
    public var preferredResolutions: [Int]
    public var bitDepths: [Int]
    /// The scannable area, in centimetres (the driver's measurement unit on the V100), origin top-left.
    public var areaCM: CGSize
    public var previewResolution: Int
    public var vendorFeatures: [String]

    public init(unit: UInt, resolutions: [Int], preferredResolutions: [Int], bitDepths: [Int], areaCM: CGSize,
                previewResolution: Int, vendorFeatures: [String]) {
        self.unit = unit
        self.resolutions = resolutions
        self.preferredResolutions = preferredResolutions
        self.bitDepths = bitDepths
        self.areaCM = areaCM
        self.previewResolution = previewResolution
        self.vendorFeatures = vendorFeatures
    }
}

/// One scan done: the file and the frame it came from.
public struct ScannedFile: Sendable {
    public var url: URL
    public var areaCM: CGRect
    /// The resolution the driver scanned at: below the file's when CedarScan enlarged it (`Upsampling`).
    public var driverPPI: Int
}

/// An Epson scanner through Epson's ICA driver (made with the Perfection V100; any scanner macOS's Image Capture sees),
/// driven through ImageCaptureCore.
/// Every call is on the main actor: ImageCaptureCore calls its delegates on the main thread.
@MainActor
public final class Scanner: NSObject, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    public nonisolated static let driverPage = "https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V100-Photo/s/SPT_B11B184051"
    /// Where to get the driver: the V100's page, else Epson's support home (each model's page offers the same driver).
    public nonisolated static func driverPage(productID: Int?) -> String {
        productID == v100ProductID ? driverPage : "https://epson.com/Support/sl/s"
    }
    public nonisolated static let epsonVendorID = 0x04B8
    public nonisolated static let v100ProductID = 0x012D

    public private(set) var device: ICScannerDevice?
    public var name: String { device?.name ?? "" }
    public var isV100: Bool { device.map { $0.usbVendorID == Self.epsonVendorID && $0.usbProductID == Self.v100ProductID } ?? false }
    /// The Epson model, when the scanner is one Epson's ICA driver lists.
    public var model: EpsonModel? {
        device.flatMap { Int($0.usbVendorID) == EpsonModels.vendorID ? EpsonModels.model(productID: Int($0.usbProductID)) : nil }
    }
    private var signalSources: [DispatchSourceSignal] = []
    /// The resolutions the driver listed when the last scan started (they can change with the unit's settings).
    public private(set) var lastSupportedResolutions: [Int] = []

    /// The scanner in use went away (or, with no session open, some scanner did); and one came while none was in use.
    public var onLost: (() -> Void)?
    public var onFound: (() -> Void)?

    private let browser = ICDeviceBrowser()
    private var found: CheckedContinuation<ICScannerDevice?, Never>?
    private var search = 0
    private var opened: CheckedContinuation<Void, Error>?
    private var selected: CheckedContinuation<ICScannerFunctionalUnit, Error>?
    private var overview: CheckedContinuation<CGImage, Error>?
    private var scanned: CheckedContinuation<URL?, Error>?
    private var lastFile: URL?
    private var firstUnitArrived = false
    private var firstUnitWaiters: [CheckedContinuation<Void, Never>] = []

    public override init() {
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.scanner.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
    }

    // MARK: - Finding and opening

    /// The Epson scanner on the USB bus, driver or not (IOKit registry, read only): one Epson's ICA driver lists.
    public nonisolated static func epsonScannerOnUSB() -> EpsonModel? {
        usbDevices().lazy.filter { $0.vendor == EpsonModels.vendorID }.compactMap { EpsonModels.model(productID: $0.product) }.first
    }

    /// Every device on the USB bus. Asked for one by one and sorted out here: macOS answers «none» to a search by `idVendor`
    /// alone (measured, 22-dec), and so the window said «no scanner» to whoever only lacked Epson's driver.
    public nonisolated static func usbDevices() -> [(vendor: Int, product: Int)] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [(vendor: Int, product: Int)] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let id = { (key: String) in IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int }
            if let v = id("idVendor"), let p = id("idProduct") { out.append((v, p)) }
        }
        return out
    }

    /// What a scan does to its file once the driver has written it: enlarge (Epson Scan's way above the driver's
    /// resolutions), then turn.
    /// Runs on its own thread: turning a frame at 3200 ppi takes ~1 s and enlarging one to 12800 ppi ~40 s, and on the
    /// window's thread the window stopped answering for all of it (measured, 21-dec).
    public nonisolated static func finishFile(_ url: URL, factor: Int?, ppi: Int, rotation: Rotation) async throws {
        try await Task.detached(priority: .userInitiated) {
            if let factor { try Upsampling.enlarge(url, factor: factor, ppi: ppi) }
            try FileRotation.rotate(url, rotation)
        }.value
    }

    /// Where Epson's ICA driver lives once installed.
    public nonisolated static let driverPath = "/Library/Image Capture/Devices/EPSON Scanner.app"
    public nonisolated static var driverInstalled: Bool { FileManager.default.fileExists(atPath: driverPath) }

    /// Why Image Capture offers no scanner: nothing on USB, an Epson without its driver, or one with it that it hides.
    public nonisolated static func unseen(onUSB m: EpsonModel?, driverInstalled: Bool) -> ScanError {
        if let m { return driverInstalled ? .hidden(m) : .driverMissing(m) }
        return .notConnected
    }

    /// Looks for a scanner for up to `seconds`; prefers an Epson film scanner. Throws `.driverMissing` when an Epson
    /// scanner is on USB but Image Capture does not see it.
    public func find(seconds: Double = 10) async throws {
        // One already seen and still plugged in: Image Capture announces each scanner once, so waiting to hear of it again
        // ended in «No scanner found» with the scanner there, every time «Try again» was pressed (21-dec).
        let known = (browser.devices ?? []).compactMap { $0 as? ICScannerDevice }
        if let d = known.first(where: Self.isEpsonFilm) ?? known.first {
            device = d
            d.delegate = self
            return
        }
        search += 1
        let mine = search
        let d: ICScannerDevice? = await withCheckedContinuation { c in
            found = c
            browser.start()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                // only its own search: a later one has its own time
                if mine == self.search, let f = self.found { self.found = nil; f.resume(returning: nil) }
            }
        }
        guard let d else { throw Self.unseen(onUSB: Self.epsonScannerOnUSB(), driverInstalled: Self.driverInstalled) }
        device = d
        d.delegate = self
    }

    public func open() async throws {
        guard let d = device else { throw ScanError.notConnected }
        if d.hasOpenSession { return }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            opened = c
            d.requestOpenSession()
        }
        // The driver picks a unit as the session opens; asking for another before that fails (-9922).
        if !firstUnitArrived {
            await withCheckedContinuation { c in firstUnitWaiters.append(c) }
        }
    }

    /// The resolution of a preview: 300 ppi, or the closest below that the driver offers, or its lowest. Never the
    /// driver's own `overviewResolution`: Epson's driver offers its last resolution as the preview's (`defXYResolutionKey`
    /// in its preferences), and on 21-dec, at 6400 ppi, a preview of the whole film area went on for more than 4 minutes
    /// and left the scanner refusing every program. `driverDefault` is what the driver offered, ignored on purpose.
    public nonisolated static func previewResolution(supported: [Int], driverDefault: Int) -> Int {
        let target = 300
        return supported.filter { $0 <= target }.max() ?? supported.min() ?? target
    }

    /// Closes the session and goes on looking for scanners. With the browser stopped too, macOS did not open the scanner again
    /// in this process, however long it waited (-21345 after 30 s; 4 s with the browser running; measured, 22-dec): the window
    /// could not go back from CedarScan's driver to Epson's.
    public func close() {
        device?.requestCloseSession()
    }

    /// On SIGTERM or SIGINT (a time limit, Ctrl-C): cancel the scan and close the session before exiting. Killed outright,
    /// Epson's driver went on scanning for nobody and the scanner refused every program until it was switched off and on
    /// (21-dec: a self-test cut by its time limit).
    public func closeOnTermination() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.cancel()
                    self?.close()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(128 + sig) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Units

    @discardableResult
    public func select(_ source: Source) async throws -> UnitInfo {
        guard let d = device else { throw ScanError.notConnected }
        let want = ICScannerFunctionalUnitType(rawValue: source.functionalUnit)!
        let u: ICScannerFunctionalUnit
        if d.selectedFunctionalUnit.type == want {
            u = d.selectedFunctionalUnit
        } else {
            u = try await withCheckedThrowingContinuation { c in
                selected = c
                d.requestSelect(want)
            }
        }
        return Self.info(u)
    }

    static func info(_ u: ICScannerFunctionalUnit) -> UnitInfo {
        UnitInfo(
            unit: u.type.rawValue,
            resolutions: u.supportedResolutions.map { $0 },
            preferredResolutions: u.preferredResolutions.map { $0 },
            bitDepths: u.supportedBitDepths.map { $0 },
            areaCM: u.physicalSize,
            previewResolution: u.overviewResolution,
            vendorFeatures: (u.vendorFeatures ?? []).compactMap(\.internalName)
        )
    }

    // MARK: - Preview and scan

    /// The whole area of the selected unit at the driver's preview resolution (300 ppi on the V100).
    public func preview(_ settings: ScanSettings) async throws -> CGImage {
        guard let d = device else { throw ScanError.notConnected }
        let u = d.selectedFunctionalUnit
        let r = Self.previewResolution(supported: u.supportedResolutions.map { $0 }, driverDefault: u.overviewResolution)
        u.overviewResolution = r
        try apply(settings, to: u, area: CGRect(origin: .zero, size: u.physicalSize), resolution: r)
        d.transferMode = .fileBased
        return try await withCheckedThrowingContinuation { c in
            overview = c
            d.requestOverviewScan()
        }
    }

    /// Scans each area (centimetres, origin top-left of the unit) into `folder`, named as `settings` says; returns the
    /// files in the same order. `progress(i, n)` is called before each scan.
    public func scan(
        areas: [CGRect], settings: ScanSettings, into folder: URL, progress: ((Int, Int) -> Void)? = nil
    ) async throws -> [ScannedFile] {
        guard let d = device else { throw ScanError.notConnected }
        let u = d.selectedFunctionalUnit
        let supported = u.supportedResolutions.map { $0 }, optical = model?.opticalResolution
        lastSupportedResolutions = supported
        // with no list, `problem` lets any resolution through (it is also used before connecting): never send one blind
        guard !supported.isEmpty else { throw ScanError.invalid("the driver reported no resolutions for this part of the scanner") }
        if let p = settings.problem(supportedResolutions: supported, optical: optical) { throw ScanError.invalid(p) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = FileNames.next(
            count: areas.count, prefix: settings.prefix, start: settings.startNumber, format: settings.format,
            existing: FileNames.existing(in: folder))
        var out: [ScannedFile] = []
        // above what the driver offers, Epson Scan's way: scan at the base resolution and enlarge the file
        let factor = Upsampling.factor(resolution: settings.resolution, supported: supported, optical: optical)
        let driverResolution = factor == nil ? settings.resolution : (Upsampling.base(supported: supported, optical: optical) ?? settings.resolution)
        for (i, area) in areas.enumerated() {
            progress?(i, areas.count)
            try apply(settings, to: u, area: area, resolution: driverResolution)
            d.transferMode = .fileBased
            d.downloadsDirectory = folder
            d.documentName = names[i]
            d.documentUTI = settings.format.uti
            lastFile = nil
            let url: URL?
            do {
                url = try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL?, Error>) in
                    scanned = c
                    d.requestScan()
                }
            } catch ScanError.lost {
                // the name is new in the folder (`FileNames.next`): what carries it is this scan, half made
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(names[i]).appendingPathExtension(settings.format.fileExtension))
                throw ScanError.lost
            }
            guard let url else { throw ScanError.scan("the driver did not write a file") }
            try await Self.finishFile(url, factor: factor, ppi: settings.resolution, rotation: settings.rotation)
            out.append(ScannedFile(url: url, areaCM: area, driverPPI: driverResolution))
        }
        progress?(areas.count, areas.count)
        return out
    }

    public func cancel() { device?.cancelScan() }

    private func apply(_ s: ScanSettings, to u: ICScannerFunctionalUnit, area: CGRect, resolution: Int) throws {
        u.measurementUnit = .centimeters
        // Only a resolution the driver lists at this moment (when scanning, Epson's driver lists every one up to 9600 ppi on
        // the V100, not the 19 it shows when a unit is selected).
        guard u.supportedResolutions.contains(resolution) else {
            throw ScanError.invalid("the driver does not offer \(resolution) ppi for this part of the scanner")
        }
        u.resolution = resolution
        switch s.imageType.bitsPerChannel {
        case 16: u.bitDepth = .depth16Bits
        case 8: u.bitDepth = .depth8Bits
        default: u.bitDepth = .depth1Bit
        }
        u.pixelDataType = s.imageType.isColor ? .RGB : (s.imageType == .blackAndWhite ? .BW : .gray)
        u.scanArea = area.intersection(CGRect(origin: .zero, size: u.physicalSize))
        var want = s.corrections.vendorValues
        for f in u.vendorFeatures ?? [] {
            guard let k = f.internalName, let v = want.removeValue(forKey: k) else { continue }
            if let e = f as? ICScannerFeatureEnumeration {
                // `currentValue` is an unretained (assign) property: it must point at one of the feature's own `values`,
                // which the feature keeps alive. A fresh NSNumber would be freed as soon as it was set.
                guard let choice = e.values.first(where: { $0.intValue == v }) else {
                    throw ScanError.invalid("\(f.humanReadableName ?? f.internalName ?? "a setting") cannot be \(v) (the driver offers \(e.values.map(\.intValue)))")
                }
                e.currentValue = choice
                guard (e.currentValue as? NSNumber)?.intValue == v else {
                    throw ScanError.invalid("the driver did not take \(f.humanReadableName ?? f.internalName ?? "a setting") = \(v)")
                }
            } else if let b = f as? ICScannerFeatureBoolean {
                b.value = v != 0
                guard b.value == (v != 0) else { throw ScanError.invalid("the driver did not take \(f.humanReadableName ?? f.internalName ?? "a setting")") }
            }
        }
        // a correction asked for that this unit does not have is an error, not a silent no-op
        if let (k, _) = want.first(where: { $0.value != 0 }) {
            throw ScanError.invalid("this part of the scanner has no \(k) (it offers \((u.vendorFeatures ?? []).compactMap(\.internalName)))")
        }
    }

    // MARK: - Delegates (main thread)

    private nonisolated static func isEpsonFilm(_ s: ICScannerDevice) -> Bool {
        Int(s.usbVendorID) == EpsonModels.vendorID && (EpsonModels.model(productID: Int(s.usbProductID))?.film ?? false)
    }
    public nonisolated func deviceBrowser(_ b: ICDeviceBrowser, didAdd d: ICDevice, moreComing: Bool) {
        MainActor.assumeIsolated {
            guard let s = d as? ICScannerDevice else { return }
            guard let f = found else {
                if device == nil { onFound?() }
                return
            }
            if Self.isEpsonFilm(s) || !moreComing { found = nil; f.resume(returning: s) }
        }
    }
    public nonisolated func deviceBrowser(_ b: ICDeviceBrowser, didRemove d: ICDevice, moreGoing: Bool) {
        MainActor.assumeIsolated { gone(d) }
    }
    public nonisolated func didRemove(_ d: ICDevice) {
        MainActor.assumeIsolated { gone(d) }
    }
    /// Epson's driver does not answer a scan whose scanner went away: whoever waits for it is told here, or would wait for ever.
    private func gone(_ d: ICDevice) {
        guard let mine = device, mine === d else {
            // with CedarScan's driver no session is open here: whoever listens asks the USB bus
            if device == nil { onLost?() }
            return
        }
        device = nil
        firstUnitArrived = false
        let o = opened, s = selected, v = overview, c = scanned, w = firstUnitWaiters
        opened = nil; selected = nil; overview = nil; scanned = nil; firstUnitWaiters = []
        o?.resume(throwing: ScanError.lost)
        s?.resume(throwing: ScanError.lost)
        v?.resume(throwing: ScanError.lost)
        c?.resume(throwing: ScanError.lost)
        w.forEach { $0.resume() }
        onLost?()
    }
    public nonisolated func device(_ d: ICDevice, didOpenSessionWithError e: Error?) {
        MainActor.assumeIsolated {
            guard let c = opened else { return }
            opened = nil
            if let e { c.resume(throwing: ScanError.session(String(describing: e))) } else { c.resume() }
        }
    }
    public nonisolated func device(_ d: ICDevice, didCloseSessionWithError e: Error?) {}
    public nonisolated func scannerDevice(_ s: ICScannerDevice, didSelect u: ICScannerFunctionalUnit, error: Error?) {
        MainActor.assumeIsolated {
            if !firstUnitArrived {
                firstUnitArrived = true
                let w = firstUnitWaiters
                firstUnitWaiters = []
                w.forEach { $0.resume() }
                if selected == nil { return }
            }
            guard let c = selected else { return }
            selected = nil
            if let error { c.resume(throwing: ScanError.unit(String(describing: error))) } else { c.resume(returning: u) }
        }
    }
    public nonisolated func scannerDevice(_ s: ICScannerDevice, didCompleteOverviewScanWithError e: Error?) {
        MainActor.assumeIsolated {
            guard let c = overview else { return }
            overview = nil
            if let img = s.selectedFunctionalUnit.overviewImage, e == nil {
                c.resume(returning: img)
            } else {
                c.resume(throwing: ScanError.scan(e.map { String(describing: $0) } ?? "no preview image"))
            }
        }
    }
    public nonisolated func scannerDevice(_ s: ICScannerDevice, didScanTo url: URL) {
        MainActor.assumeIsolated { lastFile = url }
    }
    public nonisolated func scannerDevice(_ s: ICScannerDevice, didCompleteScanWithError e: Error?) {
        MainActor.assumeIsolated {
            guard let c = scanned else { return }
            scanned = nil
            if let e { c.resume(throwing: ScanError.scan(String(describing: e))) } else { c.resume(returning: lastFile) }
        }
    }
    public nonisolated func scannerDeviceDidBecomeAvailable(_ s: ICScannerDevice) {}
}

extension CGRect {
    /// A rectangle in preview pixels to centimetres on the unit, given the preview's resolution.
    public func previewPixelsToCM(ppi: Double) -> CGRect {
        let k = 2.54 / CGFloat(ppi)
        return CGRect(x: minX * k, y: minY * k, width: width * k, height: height * k)
    }
}

extension UnitInfo {
    /// The preview's real resolution, from its pixels and the unit's area. The driver's `overviewResolution` is not
    /// always what it delivers: in a windowed app the V100 previews at 600 ppi while reporting 300 (measured).
    public func previewPPI(imageSize: CGSize) -> Double {
        guard areaCM.width > 0, areaCM.height > 0 else { return Double(previewResolution) }
        let byW = Double(imageSize.width) / (Double(areaCM.width) / 2.54)
        let byH = Double(imageSize.height) / (Double(areaCM.height) / 2.54)
        // the longer side gives the finer estimate
        return areaCM.height >= areaCM.width ? byH : byW
    }
}

/// The apps that open scanners, by bundle identifier, in the order a message names them. Another CedarScan counts too
/// (a second copy, or the one inside CedarLabs).
public enum ScannerHolders {
    public static let bundleIDs = ["com.apple.Image_Capture", "com.apple.Preview", "com.cedarcreeks.CedarLabs",
                                   "io.github.cedarcreeks.CedarScan"]

    /// Of the running apps, the ones that may hold the scanner, without this process.
    public static func among(_ running: [(bundleID: String?, pid: Int32)], ownPID: Int32) -> [String] {
        let open = Set(running.filter { $0.pid != ownPID }.compactMap(\.bundleID))
        return bundleIDs.filter(open.contains)
    }
}
