// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacCleaner",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MacCleaner", targets: ["MacCleanerMenu"])
    ],
    targets: [
        // Settings, schedule and status: no UI, so it can be tested on its own.
        .target(name: "MacCleanerCore"),
        // The menu bar app. It calls the `maccleaner` command for every action.
        .executableTarget(name: "MacCleanerMenu", dependencies: ["MacCleanerCore"]),
        .testTarget(name: "MacCleanerCoreTests", dependencies: ["MacCleanerCore"])
    ]
)
