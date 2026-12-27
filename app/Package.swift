// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BuildBroom",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "BuildBroom", targets: ["BuildBroomMenu"])
    ],
    targets: [
        // Settings, schedule and status: no UI, so it can be tested on its own.
        .target(name: "BuildBroomCore"),
        // The menu bar app. It calls the `buildbroom` command for every action.
        .executableTarget(name: "BuildBroomMenu", dependencies: ["BuildBroomCore"]),
        .testTarget(name: "BuildBroomCoreTests", dependencies: ["BuildBroomCore"])
    ]
)
