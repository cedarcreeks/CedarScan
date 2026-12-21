import Foundation

/// What is on the scanner, as Epson Scan's "Document Type" / "Film Type" asks it.
public enum Source: String, CaseIterable, Codable, Sendable {
    /// Prints and documents on the glass (reflective).
    case flatbed
    /// Slides and positive film, lit from the lid.
    case positiveFilm
    /// Colour negative film: Epson's driver inverts it and removes the orange mask.
    case colorNegative
    /// Black-and-white negative film: inverted by the driver, scanned as greyscale.
    case bwNegative
    /// Any film scanned as it is, without inverting it: the light that goes through the film, for your own conversion.
    case rawFilm

    /// The ImageCaptureCore functional unit: 0 flatbed, 1 positive transparency, 2 negative transparency.
    public var functionalUnit: UInt {
        switch self {
        case .flatbed: return 0
        case .positiveFilm, .rawFilm: return 1
        case .colorNegative, .bwNegative: return 2
        }
    }

    public var isFilm: Bool { self != .flatbed }

    /// Image types that make sense for this source (Epson Scan offers the same split).
    public var imageTypes: [ImageType] {
        switch self {
        case .bwNegative: return [.gray16, .gray8]
        case .rawFilm: return [.color48, .gray16]
        default: return ImageType.allCases
        }
    }

    public var defaultImageType: ImageType {
        switch self {
        case .bwNegative: return .gray16
        case .rawFilm: return .color48
        default: return .color24
        }
    }

    /// Epson Scan starts film at 2400 ppi and prints at 300 ppi; the V100's optical limit for film is 3200 ppi.
    public var defaultResolution: Int { isFilm ? 2400 : 300 }
}

/// Epson Scan's "Image Type".
public enum ImageType: String, CaseIterable, Codable, Sendable {
    case color48, color24, gray16, gray8, blackAndWhite

    /// Bits per channel and whether it is colour, as ImageCaptureCore takes them.
    public var bitsPerChannel: Int {
        switch self {
        case .color48, .gray16: return 16
        case .color24, .gray8: return 8
        case .blackAndWhite: return 1
        }
    }

    public var isColor: Bool { self == .color48 || self == .color24 }
}

/// The file the scan is written to.
public enum FileFormat: String, CaseIterable, Codable, Sendable {
    case tiff, jpeg, png

    public var uti: String {
        switch self {
        case .tiff: return "public.tiff"
        case .jpeg: return "public.jpeg"
        case .png: return "public.png"
        }
    }

    public var fileExtension: String {
        switch self {
        case .tiff: return "tif"
        case .jpeg: return "jpg"
        case .png: return "png"
        }
    }

    /// JPEG holds 8 bits per channel only; asking it for 16 would silently lose them.
    public func supports(_ t: ImageType) -> Bool { self != .jpeg || t.bitsPerChannel <= 8 }
}

/// Epson's own image corrections, offered by its ICA driver as "vendor features" (the same ones as in Epson Scan).
public struct Corrections: Codable, Equatable, Sendable {
    /// 0 none, 1 low, 2 medium, 3 high.
    public var unsharpMask = 0
    /// 0 none, 1 general, 2 newspaper (85 lpi), 3 magazine (133 lpi), 4 fine print (175 lpi).
    public var descreening = 0
    /// 0 none, 1 low, 2 medium, 3 high.
    public var backlightCorrection = 0
    /// 0 none, 1 low, 2 medium, 3 high.
    public var dustRemoval = 0
    public var colorRestoration = false

    public init() {}

    /// The driver's internal names (`internalName` of each `ICScannerFeature`) and the value to set.
    public var vendorValues: [String: Int] {
        [
            "VF_UNSHARPMASK": unsharpMask,
            "VF_DESCREEN": descreening,
            "VF_BACKLIGHTCORRECTION": backlightCorrection,
            "VF_DUSTREMOVAL": dustRemoval,
            "VF_COLORRESTORATION": colorRestoration ? 1 : 0,
        ]
    }

    public static let ranges: [String: ClosedRange<Int>] = [
        "VF_UNSHARPMASK": 0...3, "VF_DESCREEN": 0...4, "VF_BACKLIGHTCORRECTION": 0...3, "VF_DUSTREMOVAL": 0...3,
        "VF_COLORRESTORATION": 0...1,
    ]
}

/// Everything a scan needs, as Epson Scan's Professional Mode window shows it.
public struct ScanSettings: Codable, Equatable, Sendable {
    public var source: Source
    public var imageType: ImageType
    public var resolution: Int
    public var corrections = Corrections()
    public var format: FileFormat = .tiff
    /// File names are `prefix` + a 4-digit number, starting at `startNumber`, never overwriting a file.
    public var prefix = "scan"
    public var startNumber = 1
    /// Each file is turned this way after the scan (film lies along the holder, so a landscape frame comes out standing).
    public var rotation: Rotation = .none

    public init(source: Source) {
        self.source = source
        imageType = source.defaultImageType
        resolution = source.defaultResolution
    }

    private enum CodingKeys: String, CodingKey {
        case source, imageType, resolution, corrections, format, prefix, startNumber, rotation
    }

    /// Settings saved by an older version lack the newer keys: those take their defaults instead of failing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(source: try c.decode(Source.self, forKey: .source))
        imageType = try c.decodeIfPresent(ImageType.self, forKey: .imageType) ?? imageType
        resolution = try c.decodeIfPresent(Int.self, forKey: .resolution) ?? resolution
        corrections = try c.decodeIfPresent(Corrections.self, forKey: .corrections) ?? corrections
        format = try c.decodeIfPresent(FileFormat.self, forKey: .format) ?? format
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? prefix
        startNumber = try c.decodeIfPresent(Int.self, forKey: .startNumber) ?? startNumber
        rotation = try c.decodeIfPresent(Rotation.self, forKey: .rotation) ?? rotation
    }

    /// Whether `r` has more pixels than detail: enlarged by CedarScan, or above the model's optical resolution when known
    /// (the V100's driver goes to 4800 ppi on a 3200 ppi sensor).
    public static func isInterpolated(_ r: Int, supported: [Int], optical: Int?) -> Bool {
        if Upsampling.factor(resolution: r, supported: supported, optical: optical) != nil { return true }
        if let o = optical { return r > o }
        return false
    }

    /// Megapixels of a 35 mm frame (36 × 24 mm) at `ppi`.
    public static func megapixels35mm(_ ppi: Int) -> Double {
        let p = Double(ppi) / 25.4
        return (36 * p) * (24 * p) / 1_000_000
    }

    /// The steps worth offering: each doubles the pixels of the one before, or so, up to 3200 ppi (the V100's optical
    /// resolution, and most of the film scanners'), then the steps above it. Film starts at 300 ppi (a contact sheet);
    /// prints and documents at 150 (a screen).
    public static func ladder(film: Bool) -> [Int] {
        (film ? [300, 600, 1200, 2400, 3200] : [150, 300, 600, 1200, 2400, 3200]) + [4800, 6400, 9600, 12800]
    }

    /// What a resolution picker offers for a unit: the steps of `ladder` the driver accepts or CedarScan enlarges to,
    /// not the driver's whole list (the V100's has 19 values, 72, 266 and 350 among them; the user asked for fewer that
    /// make sense, 21-dec). A driver with nothing on the ladder keeps its own list. Before connecting, a short list; a
    /// saved value off the list stays visible (the scan then says why it cannot use it).
    public static func resolutionChoices(supported: [Int], preferred: [Int], current: Int, optical: Int?, film: Bool) -> [Int] {
        let available = supported.isEmpty ? (preferred.isEmpty ? [300, 600, 1200, 2400, 3200] : preferred) : supported
        let enlarged = Upsampling.resolutions.filter { Upsampling.factor(resolution: $0, supported: supported, optical: optical) != nil }
        var r = ladder(film: film).filter { available.contains($0) || enlarged.contains($0) }
        if r.isEmpty { r = available + enlarged }
        if !r.contains(current) { r.append(current) }
        return Array(Set(r)).sorted()
    }

    /// What is wrong with these settings, or nil. The scanner accepts some of these and does something else.
    public func problem(supportedResolutions: [Int], optical: Int?) -> String? {
        if !source.imageTypes.contains(imageType) { return "\(imageType.rawValue) is not offered for \(source.rawValue)" }
        if !format.supports(imageType) { return "JPEG holds 8 bits per channel: choose TIFF or PNG for \(imageType.rawValue)" }
        let enlarged = Upsampling.factor(resolution: resolution, supported: supportedResolutions, optical: optical) != nil
        if !supportedResolutions.isEmpty && !supportedResolutions.contains(resolution) && !enlarged {
            return "the scanner does not offer \(resolution) ppi"
        }
        if enlarged && imageType.bitsPerChannel == 1 {
            return "black & white is not enlarged: choose greyscale, or a resolution the scanner offers"
        }
        for (k, v) in corrections.vendorValues where !(Corrections.ranges[k]!.contains(v)) {
            return "\(k) = \(v) is out of range"
        }
        if prefix.isEmpty || prefix.contains("/") || prefix.contains(":") { return "the file prefix cannot be empty or contain / or :" }
        if startNumber < 0 { return "the start number cannot be negative" }
        return nil
    }
}
