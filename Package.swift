// swift-tools-version: 6.0
// V100Scan: an unofficial Epson Scan–style app for the Epson Perfection V100 Photo on macOS.
// It drives the scanner through Apple's ImageCaptureCore and Epson's own ICA driver (installed separately from Epson).
// Builds with the Command Line Tools alone (no Xcode): `swift build`, `bash scripts/verify.sh`, `bash scripts/package.sh`.
import PackageDescription

let package = Package(
    name: "V100Scan",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "V100Kit", targets: ["V100Kit"]),
        // the scanning window (settings, preview, frames) as a view another app can host, e.g. CedarLabs
        .library(name: "V100ScanUI", targets: ["V100ScanUI"]),
        .executable(name: "V100Scan", targets: ["V100Scan"]),
        .executable(name: "v100scan-cli", targets: ["V100ScanCLI"]),
    ],
    targets: [
        .target(name: "V100Kit"),
        .target(name: "V100ScanUI", dependencies: ["V100Kit"]),
        .executableTarget(name: "V100Scan", dependencies: ["V100Kit", "V100ScanUI"]),
        // macOS disks ignore case: a folder Sources/v100scan would be Sources/V100Scan (the app's)
        .executableTarget(name: "V100ScanCLI", dependencies: ["V100Kit"]),
        .executableTarget(name: "V100Checks", dependencies: ["V100Kit"]),
    ],
    swiftLanguageModes: [.v5]
)
