// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "BandSplit",
    platforms: [.macOS("14.2")],  // Core Audio process taps need macOS 14.2+
    targets: [
        .target(name: "BandSplitDSP"),
        .executableTarget(name: "BandSplit", dependencies: ["BandSplitDSP"]),
        .executableTarget(name: "DSPCheck", dependencies: ["BandSplitDSP"]),
    ]
)
