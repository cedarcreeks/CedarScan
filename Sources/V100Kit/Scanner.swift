import CoreGraphics
import Foundation
import ImageCaptureCore
import IOKit

/// Errors a scan can end with, each saying what to do.
public enum ScanError: Error, CustomStringConvertible {
    case driverMissing
    case notConnected
    case session(String)
    case unit(String)
    case scan(String)
    case invalid(String)
    case timeout(String)

    public var description: String {
        switch self {
        case .driverMissing:
            return "The V100 is connected but macOS has no driver for it. Install Epson's free \"ICA Scanner Driver\" "
                + "(ESICA, v5.8.23 or later) from \(Scanner.driverPage) and try again."
        case .notConnected: return "No scanner found. Connect the V100 by USB and switch it on."
        case .session(let s): return "Could not open the scanner: \(s)"
        case .unit(let s): return "Could not select that part of the scanner: \(s)"
        case .scan(let s): return "The scan failed: \(s)"
        case .invalid(let s): return "Invalid settings: \(s)"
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
}

/// The Epson Perfection V100 (or any scanner macOS's Image Capture sees), driven through ImageCaptureCore.
/// Every call is on the main actor: ImageCaptureCore calls its delegates on the main thread.
@MainActor
public final class Scanner: NSObject, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    public nonisolated static let driverPage = "https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V100-Photo/s/SPT_B11B184051"
    public nonisolated static let epsonVendorID = 0x04B8
    public nonisolated static let v100ProductID = 0x012D

    public private(set) var device: ICScannerDevice?
    public var name: String { device?.name ?? "" }
    public var isV100: Bool { device.map { $0.usbVendorID == Self.epsonVendorID && $0.usbProductID == Self.v100ProductID } ?? false }

    private let browser = ICDeviceBrowser()
    private var found: CheckedContinuation<ICScannerDevice?, Never>?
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

    /// Whether a V100 is on the USB bus, driver or not (IOKit registry, read only).
    public nonisolated static func v100OnUSB() -> Bool {
        for cls in ["IOUSBHostDevice", "IOUSBDevice"] {
            guard let match = IOServiceMatching(cls) as NSMutableDictionary? else { continue }
            match["idVendor"] = epsonVendorID
            match["idProduct"] = v100ProductID
            var it: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(it) }
            let s = IOIteratorNext(it)
            if s != 0 { IOObjectRelease(s); return true }
        }
        return false
    }

    /// Looks for a scanner for up to `seconds`; prefers the V100. Throws `.driverMissing` when the V100 is on USB but
    /// Image Capture does not see it.
    public func find(seconds: Double = 10) async throws {
        let d: ICScannerDevice? = await withCheckedContinuation { c in
            found = c
            browser.start()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                if let f = self.found { self.found = nil; f.resume(returning: nil) }
            }
        }
        guard let d else { throw Self.v100OnUSB() ? ScanError.driverMissing : ScanError.notConnected }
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

    public func close() {
        device?.requestCloseSession()
        browser.stop()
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
        try apply(settings, to: u, area: CGRect(origin: .zero, size: u.physicalSize), resolution: u.overviewResolution)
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
        if let p = settings.problem(supportedResolutions: u.supportedResolutions.map { $0 }) { throw ScanError.invalid(p) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = FileNames.next(
            count: areas.count, prefix: settings.prefix, start: settings.startNumber, format: settings.format,
            existing: FileNames.existing(in: folder))
        var out: [ScannedFile] = []
        for (i, area) in areas.enumerated() {
            progress?(i, areas.count)
            try apply(settings, to: u, area: area, resolution: settings.resolution)
            d.transferMode = .fileBased
            d.downloadsDirectory = folder
            d.documentName = names[i]
            d.documentUTI = settings.format.uti
            lastFile = nil
            let url = try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL?, Error>) in
                scanned = c
                d.requestScan()
            }
            guard let url else { throw ScanError.scan("the driver did not write a file") }
            try FileRotation.rotate(url, settings.rotation)
            out.append(ScannedFile(url: url, areaCM: area))
        }
        progress?(areas.count, areas.count)
        return out
    }

    public func cancel() { device?.cancelScan() }

    private func apply(_ s: ScanSettings, to u: ICScannerFunctionalUnit, area: CGRect, resolution: Int) throws {
        u.measurementUnit = .centimeters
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
                    throw ScanError.invalid("\(f.humanReadableName) cannot be \(v) (the driver offers \(e.values.map(\.intValue)))")
                }
                e.currentValue = choice
                guard (e.currentValue as? NSNumber)?.intValue == v else {
                    throw ScanError.invalid("the driver did not take \(f.humanReadableName) = \(v)")
                }
            } else if let b = f as? ICScannerFeatureBoolean {
                b.value = v != 0
                guard b.value == (v != 0) else { throw ScanError.invalid("the driver did not take \(f.humanReadableName)") }
            }
        }
        // a correction the user asked for that this unit does not have is an error, not a silent no-op
        if let (k, _) = want.first(where: { $0.value != 0 }) {
            throw ScanError.invalid("this part of the scanner has no \(k) (it offers \((u.vendorFeatures ?? []).compactMap(\.internalName)))")
        }
    }

    // MARK: - Delegates (main thread)

    public nonisolated func deviceBrowser(_ b: ICDeviceBrowser, didAdd d: ICDevice, moreComing: Bool) {
        MainActor.assumeIsolated {
            guard let s = d as? ICScannerDevice, let f = found else { return }
            let isV100 = s.usbVendorID == Self.epsonVendorID && s.usbProductID == Self.v100ProductID
            if isV100 || !moreComing { found = nil; f.resume(returning: s) }
        }
    }
    public nonisolated func deviceBrowser(_ b: ICDeviceBrowser, didRemove d: ICDevice, moreGoing: Bool) {}
    public nonisolated func didRemove(_ d: ICDevice) {}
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
