// swift-tools-version: 6.0
// CedarScan, by CedarLabs: an Epson Scan–style app for the Epson Perfection V100 Photo on macOS.
// It drives the scanner through Apple's ImageCaptureCore and Epson's own ICA driver (installed separately from Epson).
// Builds with the Command Line Tools alone (no Xcode): `swift build`, `bash scripts/verify.sh`, `bash scripts/package.sh`.
import PackageDescription

let package = Package(
    name: "CedarScan",
    platforms: [.macOS(.v13)],
    products: [
        // the scanner session, frame detection and Epson's settings for the V100
        .library(name: "CedarScanKit", targets: ["CedarScanKit"]),
        // the scanning window (settings, preview, frames) as a view another app can host, e.g. CedarLabs
        .library(name: "CedarScanUI", targets: ["CedarScanUI"]),
        .executable(name: "CedarScan", targets: ["CedarScan"]),
        // macOS disks ignore case: a binary or folder called "cedarscan" would be the app's "CedarScan"
        .executable(name: "cedarscan-cli", targets: ["CedarScanCLI"]),
    ],
    targets: [
        .target(name: "CedarScanKit"),
        .target(name: "CedarScanUI", dependencies: ["CedarScanKit"]),
        .executableTarget(name: "CedarScan", dependencies: ["CedarScanKit", "CedarScanUI"]),
        .executableTarget(name: "CedarScanCLI", dependencies: ["CedarScanKit"]),
        .executableTarget(name: "CedarScanChecks", dependencies: ["CedarScanKit", "CedarScanUI"]),
    ],
    swiftLanguageModes: [.v5]
)
