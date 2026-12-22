import CoreGraphics
import Foundation
import ImageIO

/// CedarScan's own driver for the V100: the program `cedar-v100` (Rust, `driver/`), which talks to the scanner over USB
/// without Epson's ICA driver in between. Experimental. On film its files have the tones and colours of Epson's; it does
/// not invert negatives and has none of Epson's corrections, so it is offered only for the settings it can honour
/// (`refusal`). The scanner's firmware still comes from Epson's driver, which has to be installed.
@MainActor
public final class OwnDriver {
    private let program: URL
    private var process: Process?
    private var cancelled = false

    public init(program: URL) { self.program = program }

    /// The only scanner it knows.
    public nonisolated static let model = EpsonModels.model(productID: Scanner.v100ProductID)

    /// The program, next to this executable (inside the app) or where `CEDAR_V100` says; nil if this build has none.
    public nonisolated static func bundled(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let here = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("cedar-v100")
        let candidates = [environment["CEDAR_V100"].map { URL(fileURLWithPath: $0) }, here]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) && runs($0) }
    }

    /// Whether a program runs on this Mac: one built only for Apple Silicon does not start on an Intel Mac, and offering it there would
    /// only fail at the first scan.
    nonisolated static func runs(_ program: URL) -> Bool {
        var arm: Int32 = 0, size = MemoryLayout<Int32>.size
        let appleSilicon = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        guard let f = try? FileHandle(forReadingFrom: program) else { return false }
        defer { try? f.close() }
        return runs(header: (try? f.read(upToCount: 4096)) ?? Data(), appleSilicon: appleSilicon)
    }

    /// The same, from the start of the file. What is not a Mach-O (a script) is not for this to judge.
    public nonisolated static func runs(header: Data, appleSilicon: Bool) -> Bool {
        let b = [UInt8](header)
        func word(_ at: Int, big: Bool) -> UInt32 {
            guard at + 4 <= b.count else { return 0 }
            return (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << UInt32(8 * (big ? 3 - $1 : $1)) }
        }
        let arm64: UInt32 = 0x0100_000c, intel: UInt32 = 0x0100_0007
        let built: [UInt32]
        if word(0, big: false) == 0xfeed_facf {
            built = [word(4, big: false)]
        } else if word(0, big: true) == 0xcafe_babe {
            built = (0..<Int(min(word(4, big: true), 16))).map { word(8 + 20 * $0, big: true) }
        } else {
            return true
        }
        return built.contains(intel) || appleSilicon && built.contains(arm64)
    }

    /// The V100's windows (measured): 8.5 × 11.7 in of glass, 1.3 × 9.6175 in of film.
    public nonisolated static func unit(for s: Source) -> UnitInfo {
        let film = s.isFilm
        let resolutions = film ? [300, 600, 1200, 2400, 3200, 4800, 6400] : [150, 300, 600, 1200, 2400, 3200]
        return UnitInfo(unit: s.functionalUnit, resolutions: resolutions, preferredResolutions: resolutions, bitDepths: [8, 16],
                        areaCM: film ? CGSize(width: 1.3 * 2.54, height: 9.6175 * 2.54) : CGSize(width: 8.5 * 2.54, height: 11.7 * 2.54),
                        previewResolution: film ? 300 : 100, vendorFeatures: [])
    }

    /// What this driver cannot do and Epson's can.
    public enum Refusal: String, CaseIterable, Sendable, CustomStringConvertible {
        case inversion, blackAndWhite, corrections

        public var description: String {
            switch self {
            case .inversion: return "CedarScan's driver does not invert negatives: scan the film raw, or use Epson's driver"
            case .blackAndWhite: return "CedarScan's driver has no black & white: choose greyscale, or use Epson's driver"
            case .corrections: return "the adjustments are Epson's: turn them off, or use Epson's driver"
            }
        }
    }

    /// Why this driver cannot do what these settings ask, or nil. Nothing is dropped in silence.
    public nonisolated static func refusal(_ s: ScanSettings) -> Refusal? {
        if s.source == .colorNegative || s.source == .bwNegative { return .inversion }
        if s.imageType == .blackAndWhite { return .blackAndWhite }
        return s.corrections == Corrections() ? nil : .corrections
    }

    /// What the program is asked for. The area is cut to the window: a frame dragged past its edge is not an error.
    public nonisolated static func arguments(source: Source, type: ImageType, ppi: Int, areaCM: CGRect, out: URL) -> [String] {
        let window = CGRect(origin: .zero, size: unit(for: source).areaCM)
        let a = areaCM.intersection(window)
        let mm = [a.minX, a.minY, a.width, a.height].map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), Double($0) * 10) }
        return ["scan", "--source", source.isFilm ? "film" : "glass", "--ppi", String(ppi), "--type", type.rawValue,
                "--area", mm.joined(separator: ","), "--out", out.path]
    }

    /// The whole window of this source.
    public func preview(_ settings: ScanSettings) async throws -> CGImage {
        // a preview of a negative to invert would come out as a negative
        if let r = Self.refusal(settings) { throw ScanError.invalid(r.description) }
        let u = Self.unit(for: settings.source)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cedarscan-preview-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: file) }
        cancelled = false
        try await run(Self.arguments(source: settings.source, type: .color24, ppi: u.previewResolution,
                                     areaCM: CGRect(origin: .zero, size: u.areaCM), out: file))
        // decoded now: the file goes away
        let now = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, now) else {
            throw ScanError.scan("the preview cannot be read")
        }
        return Self.asEpsonsPreview(img)
    }

    /// Epson's previews have the same values as this driver's but say sRGB, not gamma 1.8. With the file's own profile macOS
    /// converted them: the preview looked paler and the search put the frames up to 1.9 mm from where it does with Epson's (measured
    /// on a V100, 22-dec). The scanned files keep their profile, as Epson's do.
    nonisolated static func asEpsonsPreview(_ img: CGImage) -> CGImage {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap { img.copy(colorSpace: $0) } ?? img
    }

    /// As `Scanner.scan`; `progress` takes the fraction done of the whole job.
    public func scan(areas: [CGRect], settings: ScanSettings, into folder: URL,
                     progress: ((Int, Int, Double) -> Void)? = nil) async throws -> [ScannedFile] {
        if let r = Self.refusal(settings) { throw ScanError.invalid(r.description) }
        let supported = Self.unit(for: settings.source).resolutions, optical = Self.model?.opticalResolution
        if let p = settings.problem(supportedResolutions: supported, optical: optical) { throw ScanError.invalid(p) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = FileNames.next(count: areas.count, prefix: settings.prefix, start: settings.startNumber, format: settings.format,
                                   existing: FileNames.existing(in: folder))
        let factor = Upsampling.factor(resolution: settings.resolution, supported: supported, optical: optical)
        let ppi = factor == nil ? settings.resolution : (Upsampling.base(supported: supported, optical: optical) ?? settings.resolution)
        cancelled = false
        var out: [ScannedFile] = []
        for (i, area) in areas.enumerated() {
            progress?(i, areas.count, 0)
            let url = folder.appendingPathComponent(names[i]).appendingPathExtension(settings.format.fileExtension)
            // finished beside its final name, so that a half-made file never carries it
            let work = folder.appendingPathComponent(".\(names[i])-\(UUID().uuidString).tif")
            defer { try? FileManager.default.removeItem(at: work) }
            try await run(Self.arguments(source: settings.source, type: settings.imageType, ppi: ppi, areaCM: area, out: work)) {
                progress?(i, areas.count, $0)
            }
            try await Scanner.finishFile(work, factor: factor, ppi: settings.resolution, rotation: settings.rotation)
            if settings.format == .tiff { try FileManager.default.moveItem(at: work, to: url) } else {
                try await Task.detached { try Self.convert(work, to: url, format: settings.format) }.value
            }
            out.append(ScannedFile(url: url, areaCM: area, driverPPI: ppi))
        }
        progress?(areas.count, areas.count, 0)
        return out
    }

    /// Stops the scan under way; the program leaves the scanner free before it ends.
    public func cancel() {
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
    }

    nonisolated static func convert(_ from: URL, to: URL, format: FileFormat) throws {
        guard let src = CGImageSourceCreateWithURL(from as CFURL, nil),
              let dst = CGImageDestinationCreateWithURL(to as CFURL, format.uti as CFString, 1, nil) else {
            throw ScanError.scan("cannot write \(to.lastPathComponent)")
        }
        CGImageDestinationAddImageFromSource(dst, src, 0, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw ScanError.scan("cannot write \(to.lastPathComponent)") }
    }

    /// Runs the program to its end. Its lines (`progress 37`) go to `progress` as they come, 0–1.
    private func run(_ arguments: [String], progress: ((Double) -> Void)? = nil) async throws {
        if cancelled { throw ScanError.scan("cancelled") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = program
        p.arguments = arguments
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw ScanError.scan("cannot start CedarScan's driver: \(error.localizedDescription)") }
        process = p
        defer { process = nil }
        async let said = Task.detached { String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "" }.value
        for try await line in out.fileHandleForReading.bytes.lines {
            if line.hasPrefix("progress "), let v = Double(line.dropFirst("progress ".count)) { progress?(v / 100) }
        }
        let why = await said.trimmingCharacters(in: .whitespacesAndNewlines)
        // both pipes are closed: the program is over, or about to be
        await Task.detached { p.waitUntilExit() }.value
        if p.terminationReason == .uncaughtSignal { throw ScanError.scan("CedarScan's driver stopped (signal \(p.terminationStatus))") }
        switch p.terminationStatus {
        case 0: return
        case 2: throw ScanError.invalid(why)
        case 3: throw ScanError.notConnected
        case 8: throw ScanError.tooWide
        default: throw ScanError.scan(why)
        }
    }
}
