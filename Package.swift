// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Rawmance",
    platforms: [.macOS(.v15)],
    products: [.library(name: "RawmanceCore", targets: ["RawmanceCore"])],
    targets: [
        // Shared scanning + blur-detection logic.
        .target(name: "RawmanceCore"),
        // The SwiftUI Mac app.
        .executableTarget(name: "Rawmance", dependencies: ["RawmanceCore"]),
        // Small command-line tool to print sharpness scores (handy for tuning the threshold).
        .executableTarget(name: "blur-score", dependencies: ["RawmanceCore"]),
        // Command-line auto editor / top-picks finder (for testing and batch use).
        .executableTarget(name: "auto-edit", dependencies: ["RawmanceCore"]),
        // Automated unit tests for RawmanceCore.
        .testTarget(name: "RawmanceCoreTests", dependencies: ["RawmanceCore"]),
    ],
    swiftLanguageModes: [.v5]
)
