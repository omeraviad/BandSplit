// swift-tools-version:5.10
// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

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
