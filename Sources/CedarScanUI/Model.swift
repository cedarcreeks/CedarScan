import AppKit
import Combine
import Foundation
import CedarScanKit

/// An area to scan, in preview pixels: a frame the app found, or one drawn by hand.
public struct Marquee: Identifiable, Equatable {
    public let id = UUID()
    public var rect: CGRect
    public var selected: Bool
    public var manual: Bool
}

/// The window's state: the scanner, the settings, the preview and the areas on it. Everything runs on the main actor.
/// An app hosting `ScanView` makes one, may narrow the sources and set the folder, and gets the files through `onScanned`.
@MainActor
public final class AppModel: ObservableObject {
    public enum Phase: Equatable { case searching, noDriver, notConnected, ready, busy, failed(String) }

    @Published public internal(set) var phase: Phase = .searching
    @Published public internal(set) var scannerName = ""
    @Published public var settings: ScanSettings {
        didSet { if oldValue.rotation != settings.rotation { refreshDetail() } }
    }
    @Published public internal(set) var unit: UnitInfo?
    @Published var shown: CGImage?
    @Published var geometryRotated = false
    @Published public internal(set) var previewSize = CGSize.zero
    @Published public internal(set) var marquees: [Marquee] = []
    @Published public internal(set) var message = ""
    @Published public internal(set) var progress: Double?
    @Published public var folder: URL
    @Published public internal(set) var lastFiles: [URL] = []
    @Published public var marginMM = 0.0
    /// How much of the film each detected frame takes: by default the whole frame with a border, so nothing is cut.
    @Published public var crop: FrameCrop = .bordered
    /// The frame shown large next to the strip, and how (a negative positive, by default).
    @Published public internal(set) var focused: UUID?
    @Published public var look: PositivePreview.Look = .colourPositive { didSet { refreshDetail() } }
    @Published public internal(set) var detail: CGImage?
    private(set) var previewRGBA: RGBAImage?
    private var filmBase: SIMD3<Float>?
    /// The preview's real resolution (see `UnitInfo.previewPPI`).
    @Published public internal(set) var previewPPI = 300.0

    public let scanner = Scanner()
    /// CedarScan's own driver for the V100, if this build carries it (experimental).
    let ownDriver = OwnDriver.bundled().map(OwnDriver.init)
    /// Scan with it instead of Epson's.
    @Published public private(set) var usesOwnDriver = false
    /// Whether the window lets the person choose: it only knows the V100, so with any other scanner there is nothing to choose.
    @Published public private(set) var offersOwnDriver = false
    private var quitting: NSObjectProtocol?
    /// What is on the USB bus; the checks put a scanner there.
    public var findOnUSB: () -> EpsonModel? = Scanner.epsonScannerOnUSB
    /// The document types offered, in this order.
    public let sources: [Source]
    /// Called with the files of each finished scan, before the status line says it is done. A non-nil answer replaces the
    /// status message (say, where the host put them); a thrown error is shown instead.
    public var onScanned: (([ScannedFile], ScanSettings) async throws -> String?)?
    private let defaultsPrefix: String
    private var previewImage: CGImage?
    /// The newest search for frames: a preview or a later search makes an older one's result stale.
    private(set) var detectionID = 0
    private var detection: Task<Void, Never>?
    /// How long the window's thread took to take in the last film preview (for the self-test).
    private(set) var previewShowMS = 0.0
    private var previewUnit: UInt?
    private var cancelled = false

    /// `sources`: the document types to offer (the first is the default); `folder`: where scans go unless the person
    /// chose another; `defaultsPrefix`: a prefix for the keys the settings are kept under in the host's preferences.
    public init(sources: [Source] = Source.allCases, folder defaultFolder: URL? = nil, defaultsPrefix: String = "") {
        precondition(!sources.isEmpty)
        self.sources = sources
        self.defaultsPrefix = defaultsPrefix
        let d = UserDefaults.standard
        if let data = d.data(forKey: defaultsPrefix + "settings"),
           let s = try? JSONDecoder().decode(ScanSettings.self, from: data), sources.contains(s.source) {
            settings = s
        } else {
            settings = ScanSettings(source: sources[0])
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        folder = d.string(forKey: defaultsPrefix + "folder").map { URL(fileURLWithPath: $0) }
            ?? defaultFolder ?? pictures.appendingPathComponent("CedarScan")
        crop = d.string(forKey: defaultsPrefix + "frameCrop").flatMap(FrameCrop.init(rawValue:)) ?? .bordered
        look = PositivePreview.Look.default(for: settings.source)
        usesOwnDriver = ownDriver != nil && d.bool(forKey: defaultsPrefix + "ownDriver")
        scanner.onLost = { [weak self] in self?.scannerLost() }
        scanner.onFound = { [weak self] in
            guard let self else { return }
            switch phase {
            case .notConnected, .noDriver, .failed: Task { await self.connect() }
            case .searching, .ready, .busy: break
            }
        }
        // its program would go on scanning for nobody
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [ownDriver] _ in
            MainActor.assumeIsolated { ownDriver?.cancel() }
        }
    }

    /// Off in the app's own tests: they end with `exit`, so nothing put back afterwards was ever saved, and the person's
    /// app was left scanning into a test's folder (21-dec).
    public var keepsSettings = true

    public func save() {
        guard keepsSettings else { return }
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(settings), forKey: defaultsPrefix + "settings")
        d.set(folder.path, forKey: defaultsPrefix + "folder")
        d.set(crop.rawValue, forKey: defaultsPrefix + "frameCrop")
        d.set(usesOwnDriver, forKey: defaultsPrefix + "ownDriver")
    }

    private var optical: Int? { usesOwnDriver ? OwnDriver.model?.opticalResolution : scanner.model?.opticalResolution }

    public var problem: String? {
        if usesOwnDriver, let r = OwnDriver.refusal(settings) { return Tx.t("own." + r.rawValue) }
        if !settings.format.supports(settings.imageType) { return Tx.t("jpeg16") }
        return settings.problem(supportedResolutions: unit?.resolutions ?? [], optical: optical)
    }

    var resolutions: [Int] {
        ScanSettings.resolutionChoices(supported: unit?.resolutions ?? [], preferred: unit?.preferredResolutions ?? [],
                                       current: settings.resolution, optical: optical,
                                       film: settings.source.isFilm)
    }

    func isInterpolated(_ r: Int) -> Bool {
        ScanSettings.isInterpolated(r, supported: unit?.resolutions ?? [], optical: optical)
    }

    /// The scanner found on USB without its driver, for the link to the driver.
    @Published public internal(set) var missingDriverFor: EpsonModel?

    public var selectedCount: Int { marquees.filter(\.selected).count }

    // MARK: - Scanner

    private let connecting = OneAtATime()

    /// Finds the scanner and opens it. Asked again while it is at it (a second «Try again», a host app that opens the window
    /// twice), it waits for the same answer; during a preview or a scan it does nothing. Two at once left the window «not
    /// connected» in the middle of a preview: the second found nothing and said so when its time was up (21-dec).
    public func connect() async {
        guard phase != .busy else { return }
        await connecting.run { [weak self] in await self?.connectNow() }
    }

    private func connectNow() async {
        phase = .searching
        message = Tx.t("searching")
        // while it is in use the choice stays, to be able to go back to Epson's
        offersOwnDriver = ownDriver != nil && (usesOwnDriver || findOnUSB() == OwnDriver.model)
        do {
            if usesOwnDriver {
                // it opens the scanner for each scan: Epson's driver must not have it
                scanner.close()
                guard findOnUSB() == OwnDriver.model else { throw ScanError.notConnected }
                scannerName = OwnDriver.model?.name ?? ""
                unit = OwnDriver.unit(for: settings.source)
                phase = .ready
                message = Tx.t("ready")
                return
            }
            try await scanner.find(seconds: 8)
            try await scanner.open()
            scannerName = scanner.name
            unit = try await scanner.select(settings.source)
            phase = .ready
            message = Tx.t("ready")
        } catch {
            if case ScanError.driverMissing(let m) = error { missingDriverFor = m }
            let f = Self.failure(error, holders: ScannerHolders.among(Self.runningApps(), ownPID: getpid()))
            phase = f.phase
            message = f.message
        }
    }

    /// Gone with nothing under way. A preview or a scan ends by itself, and says it (`stopped`).
    private func scannerLost() {
        guard phase == .ready, !usesOwnDriver || findOnUSB() == nil else { return }
        unit = nil
        phase = .notConnected
        message = Tx.t("lost")
    }

    /// What the window says when a preview or a scan ends in an error.
    private func stopped(by error: Error) {
        let lost = if case ScanError.lost = error { true } else { false }
        // CedarScan's driver tells its own error: whether the scanner is still there is asked to the bus
        if lost || (usesOwnDriver && findOnUSB() == nil) {
            unit = nil
            phase = .notConnected
            message = Tx.t("lost")
        } else if case ScanError.tooWide = error {
            message = Tx.t("own.tooWide")
        } else {
            message = String(describing: error)
        }
    }

    private func select(_ s: Source) async throws -> UnitInfo {
        usesOwnDriver ? OwnDriver.unit(for: s) : try await scanner.select(s)
    }

    /// Changes between Epson's driver and CedarScan's. The areas of one are not exactly the other's: a new preview.
    public func setOwnDriver(_ on: Bool) async {
        guard ownDriver != nil, phase != .busy else { return }
        await connecting.run {}  // one under way would be with the other driver: let it end
        guard on != usesOwnDriver, phase != .busy else { return }
        usesOwnDriver = on
        unit = nil
        clearPreview()
        save()
        await connect()
        if let u = unit, !u.resolutions.contains(settings.resolution), problem != nil { settings.resolution = settings.source.defaultResolution }
    }

    static func runningApps() -> [(bundleID: String?, pid: Int32)] {
        NSWorkspace.shared.runningApplications.map { ($0.bundleIdentifier, $0.processIdentifier) }
    }

    /// What the window says when connecting fails, and its state. `holders`: the apps that may have the scanner open
    /// (`ScannerHolders`).
    public nonisolated static func failure(_ error: Error, holders: [String], in d: UserDefaults = .standard) -> (phase: Phase, message: String) {
        guard let e = error as? ScanError else { let m = String(describing: error); return (.failed(m), m) }
        switch e {
        case .driverMissing: return (.noDriver, Tx.t("noDriver", in: d))
        case .notConnected: return (.notConnected, Tx.t("notConnected", in: d))
        case .lost: return (.notConnected, Tx.t("lost", in: d))
        case .hidden(let m):
            let s = String(format: Tx.t("hidden", in: d), m?.name ?? Tx.t("epsonScanner", in: d))
            return (.failed(s), s)
        // -21345 and -47 both come from a scanner open in another program; -47 also from one finishing a stopped scan
        // (measured, 21-dec): name the apps that may have it, and if none, say both causes
        case .session(let s) where s.contains("-21345") || ScanError.finishingScan(s):
            let m = holders.isEmpty ? Tx.t("busy", in: d)
                : String(format: Tx.t("heldBy", in: d), Tx.orList(holders.map { Tx.t("holder." + $0, in: d) }, in: d))
            return (.failed(m), m)
        default: let m = String(describing: e); return (.failed(m), m)
        }
    }

    /// Why a preview or a scan cannot start now, or nil if it can.
    public nonisolated static func blockedReason(phase: Phase, hasUnit: Bool, in d: UserDefaults = .standard) -> String? {
        if phase == .ready && hasUnit { return nil }
        return phase == .busy ? Tx.t("busyWait", in: d) : Tx.t("notReady", in: d)
    }

    public func setSource(_ s: Source) async {
        guard s != settings.source else { return }
        let old = settings
        settings.source = s
        if !s.imageTypes.contains(settings.imageType) { settings.imageType = s.defaultImageType }
        if old.source.isFilm != s.isFilm { settings.resolution = s.defaultResolution }
        if old.source != s { look = PositivePreview.Look.default(for: s) }
        guard phase == .ready || phase == .busy else { return }
        do {
            unit = try await select(s)
            if !(unit?.resolutions.contains(settings.resolution) ?? true) { settings.resolution = s.defaultResolution }
            // a preview of another unit (glass vs film) shows a different area: it no longer applies
            if previewUnit != s.functionalUnit { clearPreview() }
        } catch {
            message = String(describing: error)
        }
        save()
    }

    func clearPreview() {
        previewImage = nil; shown = nil; marquees = []; previewUnit = nil; previewSize = .zero
        previewRGBA = nil; filmBase = nil; focused = nil; detail = nil
    }

    public func runPreview() async {
        guard phase == .ready else {
            if let r = Self.blockedReason(phase: phase, hasUnit: unit != nil) { message = r }
            return
        }
        // Epson's driver previews whatever is asked; this one would show something else than the scan
        if usesOwnDriver, let p = problem { message = p; return }
        phase = .busy
        progress = nil
        message = Tx.t("previewing")
        defer { if phase == .busy { phase = .ready } }
        do {
            unit = try await select(settings.source)
            let img = if usesOwnDriver, let ownDriver { try await ownDriver.preview(settings) } else { try await scanner.preview(settings) }
            await show(img, unit: settings.source.functionalUnit, film: settings.source.isFilm)
            if settings.source.isFilm {
                message = String(format: Tx.t("framesFound"), marquees.count)
            } else {
                message = Tx.t("hint.flatbed")
            }
        } catch {
            stopped(by: error)
        }
    }

    /// Takes in a new preview, with its frames if it is film.
    func show(_ img: CGImage, unit u: UInt, film: Bool) async {
        let ppi = unit?.previewPPI(imageSize: CGSize(width: img.width, height: img.height)) ?? 300
        let margin = marginMM, crop = crop
        // the pixel work on its own thread: on the window's it stopped the window ~120 ms (measured, 21-dec)
        let prepared = await Task.detached(priority: .userInitiated) {
            PreparedPreview(img, ppi: ppi, frames: film, marginMM: margin, crop: crop)
        }.value
        let t = Date()
        setPreview(img, unit: u, prepared: prepared)
        if film { setFrames(prepared.frames ?? []) }
        previewShowMS = Date().timeIntervalSince(t) * 1000
    }

    /// Waits until no search for frames is under way, also those started while waiting.
    func framesSettled() async {
        var seen = -1
        while seen != detectionID { seen = detectionID; await detection?.value }
    }

    func setPreview(_ img: CGImage, unit u: UInt, prepared p: PreparedPreview? = nil) {
        let p = p ?? PreparedPreview(img, ppi: unit?.previewPPI(imageSize: CGSize(width: img.width, height: img.height)) ?? 300,
                                     frames: false, marginMM: marginMM, crop: crop)
        detectionID += 1
        previewImage = img
        previewUnit = u
        previewRGBA = p.rgba
        filmBase = p.filmBase
        focused = nil
        detail = nil
        previewSize = CGSize(width: img.width, height: img.height)
        previewPPI = p.ppi
        geometryRotated = p.rotated
        shown = p.shown
        marquees = []
    }

    /// Finds the frames again (after a change of margin or crop), away from the window's thread: on it, each step stopped
    /// the window ~120 ms (measured, 21-dec). Only the newest request is shown: an older one that ends later is dropped.
    @discardableResult
    public func detectFrames() -> Task<Void, Never>? {
        guard let img = previewImage else { return nil }
        detectionID += 1
        let id = detectionID, ppi = previewPPI, margin = marginMM, crop = crop
        let t = Task {
            let found = await Task.detached(priority: .userInitiated) {
                GrayImage(cgImage: img).map { FrameDetection.detect($0, pixelsPerMM: ppi / 25.4, marginMM: margin, crop: crop) }
            }.value
            if let found, id == detectionID { setFrames(found) }
        }
        detection = t
        return t
    }

    func setFrames(_ found: [DetectedFrame]) {
        marquees = marquees.filter(\.manual) + found.map { Marquee(rect: $0.rect, selected: $0.hasContent, manual: false) }
        focus((marquees.first(where: \.selected) ?? marquees.first)?.id)
    }

    // MARK: - The frame shown large

    /// Shows a frame large next to the strip (nil: none).
    public func focus(_ id: UUID?) {
        focused = id.flatMap { i in marquees.contains(where: { $0.id == i }) ? i : nil }
        refreshDetail()
    }

    /// The next (or previous) frame on the strip, in order.
    public func focusStep(_ d: Int) {
        if let i = FrameFocus.step(from: focusedIndex, count: marquees.count, by: d) { focus(marquees[i].id) }
    }

    public var focusedIndex: Int? { focused.flatMap { f in marquees.firstIndex(where: { $0.id == f }) } }

    /// Redraws the large frame (after a change of frame, look or rotation).
    public func refreshDetail() {
        guard let f = focused, let m = marquees.first(where: { $0.id == f }), let p = previewRGBA else { detail = nil; return }
        detail = PositivePreview.frame(p, rect: m.rect, base: filmBase, look: look, rotation: settings.rotation).cgImage
    }

    public func setSelected(_ id: UUID, _ on: Bool) {
        if let i = marquees.firstIndex(where: { $0.id == id }) { marquees[i].selected = on }
    }

    public func runScan() async {
        await framesSettled()  // a margin just changed: scan the frames it gives, not the ones before
        guard phase == .ready, let u = unit else {
            if let r = Self.blockedReason(phase: phase, hasUnit: unit != nil) { message = r }
            return
        }
        if let p = problem { message = p; return }
        var areas = marquees.filter(\.selected).map { $0.rect.previewPixelsToCM(ppi: previewPPI) }
        if areas.isEmpty {
            if settings.source.isFilm { message = Tx.t("noFrames"); return }
            areas = [CGRect(origin: .zero, size: u.areaCM)]
        }
        phase = .busy
        cancelled = false
        progress = 0
        save()
        let t0 = Date()
        defer { if phase == .busy { phase = .ready }; progress = nil }
        do {
            _ = try await select(settings.source)
            let step = { [weak self] (i: Int, n: Int, done: Double) in
                self?.progress = (Double(i) + done) / Double(max(n, 1))
                if i < n { self?.message = String(format: Tx.t("scanning"), i + 1, n) }
            }
            let files = if usesOwnDriver, let ownDriver {
                try await ownDriver.scan(areas: areas, settings: settings, into: folder, progress: step)
            } else {
                try await scanner.scan(areas: areas, settings: settings, into: folder) { step($0, $1, 0) }
            }
            lastFiles = files.map(\.url)
            let secs = Int(Date().timeIntervalSince(t0))
            message = String(format: Tx.t("scanned"), files.count, "\(secs / 60) min \(secs % 60) s")
            if let onScanned, let m = try await onScanned(files, settings) { message = m }
        } catch {
            if cancelled { message = Tx.t("cancel") } else { stopped(by: error) }
        }
    }

    public func cancel() { cancelled = true; if usesOwnDriver { ownDriver?.cancel() } else { scanner.cancel() } }

    // MARK: - Areas

    public func toggle(_ id: UUID) {
        if let i = marquees.firstIndex(where: { $0.id == id }) { marquees[i].selected.toggle() }
    }

    public func remove(_ id: UUID) {
        marquees.removeAll { $0.id == id }
        if focused == id { focus(marquees.first?.id) }
    }

    public func addManual(_ r: CGRect) {
        let bounds = CGRect(origin: .zero, size: previewSize)
        let c = r.intersection(bounds)
        guard !c.isNull, c.width >= 8, c.height >= 8 else { return }
        marquees.append(Marquee(rect: c, selected: true, manual: true))
    }

    public func selectAll(_ on: Bool) { for i in marquees.indices { marquees[i].selected = on } }
}

/// What the window needs from a new preview, worked out away from the window's thread: the pixels, the film's base
/// colour, the picture as shown (turned if the strip lies across), and the frames found on film.
struct PreparedPreview: Sendable {
    let rgba: RGBAImage?
    let filmBase: SIMD3<Float>?
    let shown: CGImage
    let rotated: Bool
    let ppi: Double
    let frames: [DetectedFrame]?

    init(_ img: CGImage, ppi: Double, frames film: Bool, marginMM: Double, crop: FrameCrop) {
        let rgba = RGBAImage(cgImage: img)
        self.rgba = rgba
        filmBase = rgba.flatMap(PositivePreview.filmBase)
        rotated = PreviewGeometry.shouldRotate(CGSize(width: img.width, height: img.height))
        shown = rotated ? (rgba?.rotatedCCW().cgImage ?? img) : img
        self.ppi = ppi
        frames = film ? GrayImage(cgImage: img).map {
            FrameDetection.detect($0, pixelsPerMM: ppi / 25.4, marginMM: marginMM, crop: crop)
        } : nil
    }
}
