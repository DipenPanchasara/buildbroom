// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XcSweep",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "XcSweep", targets: ["XcSweepMenu"])
    ],
    targets: [
        // Settings, schedule and status: no UI, so it can be tested on its own.
        .target(name: "XcSweepCore"),
        // The menu bar app. It calls the `xcsweep` command for every action.
        .executableTarget(name: "XcSweepMenu", dependencies: ["XcSweepCore"]),
        .testTarget(name: "XcSweepCoreTests", dependencies: ["XcSweepCore"])
    ]
)
