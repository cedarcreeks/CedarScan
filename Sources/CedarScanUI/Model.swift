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
    /// The document types offered, in this order.
    public let sources: [Source]
    /// Called with the files of each finished scan, before the status line says it is done. A non-nil answer replaces the
    /// status message (say, where the host put them); a thrown error is shown instead.
    public var onScanned: (([ScannedFile], ScanSettings) async throws -> String?)?
    private let defaultsPrefix: String
    private var previewImage: CGImage?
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
    }

    public func save() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(settings), forKey: defaultsPrefix + "settings")
        d.set(folder.path, forKey: defaultsPrefix + "folder")
        d.set(crop.rawValue, forKey: defaultsPrefix + "frameCrop")
    }

    public var problem: String? {
        if !settings.format.supports(settings.imageType) { return Tx.t("jpeg16") }
        return settings.problem(supportedResolutions: unit?.resolutions ?? [], optical: scanner.model?.opticalResolution)
    }

    var resolutions: [Int] {
        ScanSettings.resolutionChoices(supported: unit?.resolutions ?? [], preferred: unit?.preferredResolutions ?? [],
                                       current: settings.resolution, optical: scanner.model?.opticalResolution,
                                       film: settings.source.isFilm)
    }

    func isInterpolated(_ r: Int) -> Bool {
        ScanSettings.isInterpolated(r, supported: unit?.resolutions ?? [], optical: scanner.model?.opticalResolution)
    }

    /// The scanner found on USB without its driver, for the link to the driver.
    @Published public internal(set) var missingDriverFor: EpsonModel?

    public var selectedCount: Int { marquees.filter(\.selected).count }

    // MARK: - Scanner

    public func connect() async {
        phase = .searching
        message = Tx.t("searching")
        do {
            try await scanner.find(seconds: 8)
            try await scanner.open()
            scannerName = scanner.name
            unit = try await scanner.select(settings.source)
            phase = .ready
            message = Tx.t("ready")
        } catch ScanError.driverMissing(let m) {
            missingDriverFor = m
            phase = .noDriver
            message = Tx.t("noDriver")
        } catch ScanError.session(let s) where s.contains("-21345") {
            phase = .failed(Tx.t("busy"))
            message = Tx.t("busy")
        } catch ScanError.session(let s) where ScanError.finishingScan(s) {
            phase = .failed(Tx.t("busyScan"))
            message = Tx.t("busyScan")
        } catch ScanError.notConnected {
            phase = .notConnected
            message = Tx.t("notConnected")
        } catch {
            phase = .failed(String(describing: error))
            message = String(describing: error)
        }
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
            unit = try await scanner.select(s)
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
        guard phase == .ready else { return }
        phase = .busy
        progress = nil
        message = Tx.t("previewing")
        defer { if phase == .busy { phase = .ready } }
        do {
            unit = try await scanner.select(settings.source)
            let img = try await scanner.preview(settings)
            setPreview(img, unit: settings.source.functionalUnit)
            if settings.source.isFilm {
                detectFrames()
                message = String(format: Tx.t("framesFound"), marquees.count)
            } else {
                message = Tx.t("hint.flatbed")
            }
        } catch {
            message = String(describing: error)
        }
    }

    func setPreview(_ img: CGImage, unit u: UInt) {
        previewImage = img
        previewUnit = u
        previewRGBA = RGBAImage(cgImage: img)
        filmBase = previewRGBA.flatMap(PositivePreview.filmBase)
        focused = nil
        detail = nil
        previewSize = CGSize(width: img.width, height: img.height)
        previewPPI = unit?.previewPPI(imageSize: previewSize) ?? 300
        geometryRotated = PreviewGeometry.shouldRotate(previewSize)
        if geometryRotated, let r = RGBAImage(cgImage: img)?.rotatedCCW().cgImage { shown = r } else { shown = img }
        marquees = []
    }

    public func detectFrames() {
        guard let img = previewImage, let g = GrayImage(cgImage: img) else { return }
        let found = FrameDetection.detect(g, pixelsPerMM: previewPPI / 25.4, marginMM: marginMM, crop: crop)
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
        guard phase == .ready, let u = unit else { return }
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
            _ = try await scanner.select(settings.source)
            let files = try await scanner.scan(areas: areas, settings: settings, into: folder) { [weak self] i, n in
                self?.progress = Double(i) / Double(max(n, 1))
                if i < n { self?.message = String(format: Tx.t("scanning"), i + 1, n) }
            }
            lastFiles = files.map(\.url)
            let secs = Int(Date().timeIntervalSince(t0))
            message = String(format: Tx.t("scanned"), files.count, "\(secs / 60) min \(secs % 60) s")
            if let onScanned, let m = try await onScanned(files, settings) { message = m }
        } catch {
            message = cancelled ? Tx.t("cancel") : String(describing: error)
        }
    }

    public func cancel() { cancelled = true; scanner.cancel() }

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
